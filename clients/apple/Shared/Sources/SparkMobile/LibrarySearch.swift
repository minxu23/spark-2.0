import Foundation
import SparkCore

/// The words that a person looks for. Neither their case nor their width counts.
public struct SearchWords: Sendable, Equatable {
    public let text: String
    /// The longest part whose bytes must stand in every text with the words, in the form of `folded`. Nil when there is none.
    private let bytes: [UInt8]?

    public init(_ text: String) {
        self.text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Chinese characters have no case. Neither they nor ASCII can be written with other bytes than those that `folded` knows. Accents can.
        let plain = self.text.precomposedStringWithCanonicalMapping.unicodeScalars
            .split { !($0.isASCII || (0x3400...0x9FFF).contains($0.value) || (0xFF01...0xFF5E).contains($0.value)) }.max { $0.count < $1.count }
        bytes = plain.map { Array(String(String.UnicodeScalarView($0)).utf8).withUnsafeBytes { Self.folded($0) } }
    }

    public func ranges(in text: String) -> [Range<String.Index>] {
        guard !self.text.isEmpty else { return [] }
        var found = [Range<String.Index>](), start = text.startIndex
        while let range = text.range(of: self.text, options: [.caseInsensitive, .widthInsensitive], range: start..<text.endIndex) {
            found.append(range)
            start = range.upperBound
        }
        return found
    }

    func stand(in text: String) -> Bool { !self.text.isEmpty && text.range(of: self.text, options: [.caseInsensitive, .widthInsensitive]) != nil }

    /// False when the words cannot be in this file, which is quick to tell for most of them.
    func mayStand(in file: Data, isJSON: Bool = false) -> Bool {
        guard let bytes, !bytes.isEmpty else { return true }
        return file.withUnsafeBytes { file in
            func holds(_ text: [UInt8]) -> Bool { text.withUnsafeBytes { memmem($0.baseAddress, $0.count, bytes, bytes.count) != nil } }
            // A link may begin or end inside the words, and then its address stands between them.
            return holds(Self.folded(file, isJSON: isJSON)) || !isJSON && memmem(file.baseAddress, file.count, "](", 2) != nil && holds(Self.folded(file, skipsLinks: true))
        }
    }

    /// Small letters, and the narrow forms of the wide ones. Every space is one space. Marks are left out, because they may stand inside the words.
    private static func folded(_ source: UnsafeRawBufferPointer, isJSON: Bool = false, skipsLinks: Bool = false) -> [UInt8] {
        var isMark = [Bool](repeating: false, count: 256)
        for mark in (skipsLinks ? "*_`~\\#>-|[]" : "*_`~\\#>-|").utf8 { isMark[Int(mark)] = true }
        return [UInt8](unsafeUninitializedCapacity: source.count) { target, count in
            // No address ends before this place, so nobody needs to look for its end again.
            var place = 0, open = 0
            count = 0
            while place < source.count {
                var byte = source[place], length = 1
                if byte == 0xEF, place + 2 < source.count {
                    let value = (UInt32(byte & 0x0F) << 12) | (UInt32(source[place + 1] & 0x3F) << 6) | UInt32(source[place + 2] & 0x3F)
                    if (0xFF01...0xFF5E).contains(value) { (byte, length) = (UInt8(value - 0xFEE0), 3) }
                } else if byte == 0xE3, place + 2 < source.count, source[place + 1] == 0x80, source[place + 2] == 0x80 {
                    // The wide space.
                    (byte, length) = (0x20, 3)
                } else if byte == 0xC2, place + 1 < source.count, source[place + 1] == 0xA0 {
                    // The one that keeps two words on one line.
                    (byte, length) = (0x20, 2)
                } else if byte == 0x3C, place + 3 < source.count, source[place + 1] | 0x20 == 0x62, source[place + 2] | 0x20 == 0x72,
                          let end = (place + 3..<min(place + 6, source.count)).first(where: { source[$0] == 0x3E }) {
                    // A line break of a web page.
                    (byte, length) = (0x20, end + 1 - place)
                } else if isJSON, byte == 0x5C, place + 1 < source.count, "nrt".utf8.contains(source[place + 1]) {
                    (byte, length) = (0x20, 2)
                } else if skipsLinks, byte == 0x5D, place >= open, place + 1 < source.count, source[place + 1] == 0x28 {
                    // To the end of the address, which stays on its line.
                    // Inside of angle brackets it may have round ones of its own.
                    let isAngled = place + 2 < source.count && source[place + 2] == 0x3C
                    var end = place + 2
                    while end < source.count, source[end] != 0x29 || isAngled && source[end - 1] != 0x3E, source[end] != 0x0A { end += 1 }
                    if end < source.count, source[end] == 0x29 { length = end + 1 - place } else { open = end }
                }
                place += length
                if isMark[Int(byte)] { continue }
                if byte == 0x20 || (0x09...0x0D).contains(byte) {
                    if count > 0, target[count - 1] == 0x20 { continue }
                    byte = 0x20
                }
                target[count] = (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
                count += 1
            }
        }
    }

    /// The words with some of what stands around them, as in Spark 1.0. Nil when they are not in the text as it is read.
    func excerpt(of text: String) -> String? {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let range = line.range(of: self.text, options: [.caseInsensitive, .widthInsensitive]) else { return nil }
        let start = line.index(range.lowerBound, offsetBy: -30, limitedBy: line.startIndex) ?? line.startIndex
        let end = line.index(range.upperBound, offsetBy: 50, limitedBy: line.endIndex) ?? line.endIndex
        return (start > line.startIndex ? "…" : "") + line[start..<end] + (end < line.endIndex ? "…" : "")
    }

    /// Nil when the words are not there. Empty when they stand only in what nobody sees, such as an address.
    func excerpt(ofArticle body: String) -> String? {
        var isThere = false
        for part in SparkText.paragraphs(body) where part != LocalLibrary.placeholder && part != LocalLibrary.unread {
            let isHere = stand(in: part)
            isThere = isThere || isHere
            // Marks may stand in the middle of the words.
            guard isHere || part.contains(where: { "*_`~[<\\\n\u{a0}".contains($0) }) else { continue }
            let plain = part.split(separator: "\n").map { ArticleText.plain(String($0)).trimmingCharacters(in: CharacterSet(charactersIn: "#>-*| ")) }.joined(separator: " ")
            if let excerpt = excerpt(of: plain) { return excerpt }
        }
        return isThere ? "" : nil
    }
}

extension LocalLibrary.State {
    /// What the person wrote. The marked words themselves come after the text, where they stand as well.
    func written(_ words: SearchWords, in id: String) -> ShelfHit? {
        if let excerpt = words.excerpt(of: reflection) { return ShelfHit(id: id, place: .reflection, excerpt: excerpt) }
        return marks.lazy.compactMap { mark in words.excerpt(of: mark.note).map { ShelfHit(id: id, place: .note, excerpt: $0, mark: mark.id) } }.first
            ?? tags.first(where: words.stand(in:)).map { ShelfHit(id: id, place: .tag, excerpt: $0) }
    }

    func quote(_ words: SearchWords, in id: String) -> ShelfHit? {
        marks.lazy.compactMap { mark in words.excerpt(of: mark.quote).map { ShelfHit(id: id, place: .quote, excerpt: $0, mark: mark.id) } }.first
    }
}

/// Looks for words in the articles of this phone, in their notes and in what was said in them.
struct LibrarySearch: Sendable {
    struct Candidate: Sendable {
        let entry: LocalLibrary.Entry
        let state: LocalLibrary.State
        /// Nil for an article that lies only on the service.
        let folder: URL?
        /// What the list shows instead of the entry, when that is of the service.
        var row: ShelfItem?
        /// The service found the words in its text.
        var isFoundThere = false
    }

    struct Found: Sendable {
        let candidate: Candidate
        let hit: ShelfHit?

        /// By the name of its row, which may be the one of the service.
        var listed: ShelfHit? {
            guard let hit, let key = candidate.row?.key else { return hit }
            return ShelfHit(id: key.name, place: hit.place, excerpt: hit.excerpt, mark: hit.mark, part: hit.part)
        }
    }

    /// Nobody reads on after that many, and looking on would take long for a common word.
    static let most = 150

    let words: SearchWords
    let candidates: [Candidate]
    /// Whether a text may be passed over that is not there any more.
    var skipsMissing = false

    /// An article got a new text during the search, and its old one is gone.
    struct Moved: Error { let id: String, rev: Int }

    /// Articles with the words in their titles come first. The rest keeps its order.
    func run() async throws -> (found: [Found], isCut: Bool) {
        let named = candidates.filter { words.stand(in: $0.entry.title) }, names = Set(named.map(\.entry.id))
        // Their texts are read only for the excerpts.
        var found = try await look(in: named.prefix(Self.most)).enumerated().map { $1 ?? Found(candidate: named[$0], hit: nil) }
        let rest = candidates.filter { !names.contains($0.entry.id) }
        var place = 0
        while place < rest.count, found.count <= Self.most {
            found += try await look(in: rest[place..<min(place + 256, rest.count)]).compactMap { $0 }
            place += 256
        }
        return (Array(found.prefix(Self.most)), named.count > Self.most || found.count > Self.most)
    }

    private func look(in part: ArraySlice<Candidate>) async throws -> [Found?] {
        let size = max(1, (part.count + 3) / 4)
        return try await withThrowingTaskGroup(of: (Int, [Found?]).self) { group in
            for start in stride(from: part.startIndex, to: part.endIndex, by: size) {
                group.addTask {
                    (start, try part[start..<min(start + size, part.endIndex)].map {
                        try Task.checkCancellation()
                        return try look(in: $0)
                    })
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }

    private func look(in candidate: Candidate) throws -> Found? {
        try search(candidate) ?? (candidate.isFoundThere ? Found(candidate: candidate, hit: nil) : nil)
    }

    private func search(_ candidate: Candidate) throws -> Found? {
        let id = candidate.entry.id
        if let hit = candidate.state.written(words, in: id) { return Found(candidate: candidate, hit: hit) }
        guard let folder = candidate.folder else {
            // Its text is not here, only its beginning.
            let hit = candidate.state.quote(words, in: id) ?? words.excerpt(of: candidate.entry.summary).map { ShelfHit(id: id, place: .body, excerpt: $0) }
            return hit.map { Found(candidate: candidate, hit: $0) }
        }
        // One text that cannot be read must not hide the others.
        let text: Data?
        do { text = try Data(contentsOf: folder.appending(path: LocalLibrary.body(candidate.entry.rev))) }
        catch CocoaError.fileReadNoSuchFile where !skipsMissing { throw Moved(id: candidate.entry.id, rev: candidate.entry.rev) }
        // The phone was locked meanwhile. 「没有找到」 would be wrong.
        catch CocoaError.fileReadNoPermission { throw LocalLibrary.Problem.closed }
        catch { text = nil }
        if let data = text, words.mayStand(in: data),
           let excerpt = words.excerpt(ofArticle: String(decoding: data, as: UTF8.self)) {
            return Found(candidate: candidate, hit: excerpt.isEmpty ? nil : ShelfHit(id: id, place: .body, excerpt: excerpt))
        }
        if let hit = candidate.state.quote(words, in: id) { return Found(candidate: candidate, hit: hit) }
        guard candidate.entry.hasWords == true, let data = try? Data(contentsOf: folder.appending(path: "words.json")),
              words.mayStand(in: data, isJSON: true),
              let parts = try? JSONDecoder().decode(Transcript.self, from: data).parts else { return nil }
        return parts.enumerated().lazy.compactMap { place, part in
            words.excerpt(of: part.text).map { Found(candidate: candidate, hit: ShelfHit(id: id, place: .transcript, excerpt: $0, part: place)) }
        }.first
    }

    /// As a list of the library.
    func answer() async throws -> Data {
        let (found, isCut) = try await run()
        let hits = try JSONSerialization.jsonObject(with: JSONEncoder().encode(found.compactMap(\.listed)))
        return try JSONSerialization.data(withJSONObject: ["items": found.map { LocalLibrary.row($0.candidate.entry, $0.candidate.state, as: $0.candidate.row) }, "hits": hits, "isCut": isCut],
                                          options: .withoutEscapingSlashes)
    }
}

extension ArticleBlock {
    /// Highlights cannot stand in code, but words of a search can.
    func holds(_ words: SearchWords) -> Bool {
        switch kind {
        case .code(let text), .formula(let text): words.excerpt(of: text) != nil
        case .image(let alt, _): words.excerpt(of: alt) != nil
        case .table(let header, _) where header.contains(where: { words.excerpt(of: ArticleText.plain($0)) != nil }): true
        default: Passage.all(in: [self]).contains { words.excerpt(of: ArticleText.plain($0.source)) != nil }
        }
    }
}
