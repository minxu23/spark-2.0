import Foundation
import SparkCore

/// The words that a person looks for. Neither their case nor their width counts.
public struct SearchWords: Sendable, Equatable {
    public let text: String
    /// The longest part whose bytes must stand in every text with the words, in the form of `folded`. Nil when there is none.
    private let bytes: [UInt8]?

    public init(_ text: String) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Chinese characters have no case. Neither they nor ASCII can be written with other bytes than those that `folded` knows. Accents can.
        let plain = self.text.precomposedStringWithCanonicalMapping.unicodeScalars
            .split { !($0.isASCII || (0x3400...0x9FFF).contains($0.value) || (0xFF01...0xFF5E).contains($0.value)) }.max { $0.count < $1.count }
        bytes = plain.map { Array(String(String.UnicodeScalarView($0)).utf8).withUnsafeBytes(Self.folded) }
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
    func mayStand(in file: Data) -> Bool {
        guard let bytes, !bytes.isEmpty else { return true }
        return file.withUnsafeBytes { Self.folded($0) }.withUnsafeBytes { memmem($0.baseAddress, $0.count, bytes, bytes.count) != nil }
    }

    /// Small letters, and the narrow forms of the wide ones. Marks of a text and of JSON are left out, because they may stand inside the words.
    private static func folded(_ source: UnsafeRawBufferPointer) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: source.count) { target, count in
            var place = 0
            count = 0
            while place < source.count {
                var byte = source[place], length = 1
                if byte == 0xEF, place + 2 < source.count {
                    let value = (UInt32(byte & 0x0F) << 12) | (UInt32(source[place + 1] & 0x3F) << 6) | UInt32(source[place + 2] & 0x3F)
                    if (0xFF01...0xFF5E).contains(value) { (byte, length) = (UInt8(value - 0xFEE0), 3) }
                } else if byte == 0xE3, place + 2 < source.count, source[place + 1] == 0x80, source[place + 2] == 0x80 {
                    // The wide space.
                    (byte, length) = (0x20, 3)
                }
                place += length
                if "*_`~\\".utf8.contains(byte) { continue }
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
        for part in SparkText.paragraphs(body) where part != LocalLibrary.placeholder {
            let isHere = stand(in: part)
            isThere = isThere || isHere
            // Marks may stand in the middle of the words.
            guard isHere || part.contains(where: { "*_`~[\\".contains($0) }) else { continue }
            let plain = part.split(separator: "\n").map { ArticleText.plain(String($0)).trimmingCharacters(in: CharacterSet(charactersIn: "#>-*| ")) }.joined(separator: " ")
            if let excerpt = excerpt(of: plain) { return excerpt }
        }
        return isThere ? "" : nil
    }
}

extension LocalLibrary.State {
    /// What the person wrote. The marked words themselves come after the text, where they stand as well.
    func hit(_ words: SearchWords, in id: String) -> ShelfHit? {
        if let excerpt = words.excerpt(of: reflection) { return ShelfHit(id: id, place: .reflection, excerpt: excerpt) }
        return marks.lazy.compactMap { mark in words.excerpt(of: mark.note).map { ShelfHit(id: id, place: .note, excerpt: $0, mark: mark.id) } }.first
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
        let folder: URL
    }

    struct Found: Sendable {
        let candidate: Candidate
        let hit: ShelfHit?
    }

    /// Nobody reads on after that many, and looking on would take long for a common word.
    static let most = 150

    let words: SearchWords
    let candidates: [Candidate]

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
                        return look(in: $0)
                    })
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }

    private func look(in candidate: Candidate) -> Found? {
        let id = candidate.entry.id
        if let hit = candidate.state.hit(words, in: id) { return Found(candidate: candidate, hit: hit) }
        // One text that cannot be read must not hide the others.
        if let data = try? Data(contentsOf: candidate.folder.appending(path: LocalLibrary.body(candidate.entry.rev))), words.mayStand(in: data),
           let excerpt = words.excerpt(ofArticle: String(decoding: data, as: UTF8.self)) {
            return Found(candidate: candidate, hit: excerpt.isEmpty ? nil : ShelfHit(id: id, place: .body, excerpt: excerpt))
        }
        if let hit = candidate.state.quote(words, in: id) { return Found(candidate: candidate, hit: hit) }
        guard candidate.entry.hasWords == true, let data = try? Data(contentsOf: candidate.folder.appending(path: "words.json")),
              words.mayStand(in: data),
              let parts = try? JSONDecoder().decode(Transcript.self, from: data).parts else { return nil }
        return parts.enumerated().lazy.compactMap { place, part in
            words.excerpt(of: part.text).map { Found(candidate: candidate, hit: ShelfHit(id: id, place: .transcript, excerpt: $0, part: place)) }
        }.first
    }

    /// As a list of the library.
    func answer() async throws -> Data {
        let (found, isCut) = try await run()
        let hits = try JSONSerialization.jsonObject(with: JSONEncoder().encode(found.compactMap(\.hit)))
        return try JSONSerialization.data(withJSONObject: ["items": found.map { LocalLibrary.row($0.candidate.entry, $0.candidate.state) }, "hits": hits, "isCut": isCut],
                                          options: .withoutEscapingSlashes)
    }
}
