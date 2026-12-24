import CryptoKit
import Darwin
import Foundation

/// Finds pictures in `attachments` folders that no text uses, and equal pictures in one folder.
///
/// Reading decides nothing on its own. A person picks from the result, everything is checked again,
/// and files only move to the Trash of macOS.
struct CleanupScan: Sendable {
    struct Picture: Sendable, Identifiable, Equatable {
        let path: String, size: Int64, inode: UInt64, modified: Date
        var digest = ""
        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
    }

    enum Doubt: Sendable, Equatable {
        case mentioned, recent, incomplete

        var label: String {
            switch self {
            case .mentioned: "有文件写到这个文件名，但不是能确认的图片引用"
            case .recent: "一天内新增或改动，可能还有草稿在用"
            case .incomplete: "有文件读不出来，无法确认"
            }
        }
    }

    struct Unsure: Sendable, Identifiable, Equatable {
        let picture: Picture, doubt: Doubt
        /// Files that contain the name.
        let places: [String]
        var id: String { picture.path }
    }

    /// Equal pictures of one folder. The others can be replaced by `kept`.
    struct Copies: Sendable, Identifiable, Equatable {
        let kept: Picture, others: [Picture]
        /// Texts whose picture links would change.
        let texts: [String]
        var id: String { kept.path }
    }

    /// Every picture that was checked.
    var all = [String](), texts = 0
    var unused = [Picture](), unsure = [Unsure](), copies = [Copies]()
    var unreadable = [String]()

    func picture(_ path: String) -> Picture? {
        unused.first { $0.path == path } ?? unsure.first { $0.id == path }?.picture
    }
}

struct CleanupReport: Codable, Sendable, Identifiable, Equatable {
    struct Moved: Codable, Sendable, Equatable { let path: String, bytes: Int64 }
    struct Skipped: Codable, Sendable, Equatable { let path, reason: String }
    var id = UUID()
    let date: Date
    var moved = [Moved](), skipped = [Skipped]()
    var rewritten = 0
    var bytes: Int64 { moved.reduce(0) { $0 + $1.bytes } }
}

enum DataCleanup {
    static let endings = ["jpg", "jpeg", "png", "gif", "webp", "svg", "bmp", "heic", "avif", "tif", "tiff"]
    /// These can only contain a file name by accident.
    private static let opaque: Set<String> = Set(endings.filter { $0 != "svg" }).union([
        "pdf", "mp3", "wav", "m4a", "aac", "ogg", "opus", "flac", "mp4", "m4v", "mov", "webm", "mpeg", "mpga", "aif", "aiff", "amr",
        "spark-enc", "zip", "gz", "ttf", "otf", "woff", "woff2"
    ])
    private static let textual: Set<String> = [
        "md", "markdown", "txt", "html", "htm", "json", "jsonl", "canvas", "base", "css", "js", "csv", "tsv", "xml", "opml",
        "yml", "yaml", "vtt", "srt", "svg", "log", "bak", "tex", "rst", "org", "ics"
    ]
    private static let textLimit: Int64 = 64 * 1024 * 1024

    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    // MARK: - Looking for names

    /// Finds the names of pictures in any text, however they are written.
    struct Names: Sendable {
        private var table = [UInt64: [[UInt8]]]()
        private static let marks = DataCleanup.endings.map { Array(("." + $0).utf8) }

        init(_ names: Set<String>) {
            for name in names {
                let bytes = Array(name.utf8)
                table[Self.hash(bytes), default: []].append(bytes)
            }
        }

        private static func hash(_ bytes: [UInt8]) -> UInt64 {
            bytes.reversed().reduce(7) { $0 &* 1_099_511_628_211 &+ UInt64($1) }
        }

        /// How often each name occurs.
        func count(in text: [UInt8]) -> [String: Int] {
            guard !table.isEmpty else { return [:] }
            var found = [String: Int](), known = [ArraySlice<UInt8>: [String]]()
            for dot in text.indices where text[dot] == 46 {
                for mark in Self.marks where dot + mark.count <= text.count {
                    guard zip(mark, text[dot...]).allSatisfy({ $0 == ($1 | (65...90 ~= $1 ? 32 : 0)) }) else { continue }
                    let end = dot + mark.count
                    // Long enough for a name of 255 bytes that was escaped twice.
                    var start = max(0, end - 2400)
                    if let line = text[start..<end].lastIndex(of: 10) { start = line + 1 }
                    let window = text[start..<end]
                    let names = known[window] ?? matches(window)
                    if known.count < 5000 { known[window] = names }
                    for name in names { found[name, default: 0] += 1 }
                }
            }
            return found
        }

        private func matches(_ window: ArraySlice<UInt8>) -> [String] {
            var forms = Set([String(decoding: window, as: UTF8.self)]), result = Set<String>()
            for _ in 0..<2 {
                for form in forms { forms.formUnion([Escapes.percent(form), Escapes.entities(form), Escapes.backslashes(form)]) }
            }
            for form in Set(forms.map(DataCleanup.key)) {
                let bytes = Array(form.utf8)
                var hash: UInt64 = 7
                for (length, index) in bytes.indices.reversed().enumerated() {
                    if length >= 512 { break }
                    hash = hash &* 1_099_511_628_211 &+ UInt64(bytes[index])
                    for name in table[hash] ?? [] where name.elementsEqual(bytes[index...]) { result.insert(String(decoding: name, as: UTF8.self)) }
                }
            }
            return Array(result)
        }
    }

    enum Escapes {
        static func percent(_ text: String) -> String {
            guard text.contains("%") else { return text }
            let bytes = Array(text.utf8)
            var result = [UInt8](), index = 0
            func digit(_ at: Int) -> UInt8? {
                guard at < bytes.count else { return nil }
                return Character(UnicodeScalar(bytes[at])).hexDigitValue.map(UInt8.init)
            }
            while index < bytes.count {
                if bytes[index] == 37, let high = digit(index + 1), let low = digit(index + 2) {
                    result.append(high * 16 + low)
                    index += 3
                } else {
                    result.append(bytes[index])
                    index += 1
                }
            }
            return String(decoding: result, as: UTF8.self)
        }

        static func entities(_ text: String) -> String {
            guard text.contains("&") else { return text }
            let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}"]
            return text.replacing(/&(?:#(\d{1,7})|#[xX]([0-9a-fA-F]{1,6})|([a-z]{2,4}));/) { match in
                if let name = match.3 { return named[String(name)] ?? String(match.0) }
                let code = match.1.flatMap { UInt32($0) } ?? match.2.flatMap { UInt32($0, radix: 16) }
                return code.flatMap { UnicodeScalar($0) }.map { String(Character($0)) } ?? String(match.0)
            }
        }

        static func backslashes(_ text: String) -> String {
            guard text.contains("\\") else { return text }
            let units = Array(text.utf16)
            var result = [UInt16](), index = 0
            while index < units.count {
                if units[index] == 92, index + 1 < units.count {
                    if units[index + 1] == 117, index + 6 <= units.count,
                       let code = UInt16(String(decoding: units[(index + 2)..<(index + 6)], as: UTF16.self), radix: 16) {
                        result.append(code)
                        index += 6
                        continue
                    }
                    if let next = UnicodeScalar(units[index + 1]), next.isASCII, !next.properties.isAlphabetic, !(48...57).contains(next.value) {
                        result.append(units[index + 1])
                        index += 2
                        continue
                    }
                }
                result.append(units[index])
                index += 1
            }
            return String(decoding: result, as: UTF16.self)
        }
    }

    // MARK: - Links

    struct Link { let target: String, range: Range<String.Index>, markdown: Bool }

    static func links(_ text: String, in path: String) -> [Link] {
        if path.lowercased().hasSuffix(".canvas") {
            return text.matches(of: /"file"\s*:\s*"((?:[^"\\]|\\.)*)"/).map {
                .init(target: "/" + Escapes.backslashes(String($0.1)), range: $0.1.startIndex..<$0.1.endIndex, markdown: false)
            }
        }
        var result = text.matches(of: /\]\(\s*(?:<([^>\n]*)>|([^)\s<]+))/).compactMap { match -> Link? in
            (match.1 ?? match.2).map { .init(target: String($0), range: $0.startIndex..<$0.endIndex, markdown: true) }
        }
        result += text.matches(of: /\[\[([^\[\]|#\n]+)/).map { .init(target: String($0.1), range: $0.1.startIndex..<$0.1.endIndex, markdown: false) }
        result += text.matches(of: /(?i)<img\b[^>]*?\bsrc\s*=\s*["']([^"'\n]+)["']/).map {
            .init(target: String($0.1), range: $0.1.startIndex..<$0.1.endIndex, markdown: false)
        }
        return result
    }

    /// The picture a link means. Nil when that is not certain.
    private static func resolve(_ link: String, from path: String, pictures: [String: String], names: [String: [String]]) -> String? {
        for form in [link, Escapes.percent(link), Escapes.percent(Escapes.entities(link))] {
            let clean = form.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty, clean.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.-]*:/) == nil else { continue }
            let home = path.split(separator: "/").dropLast().map(String.init)
            for base in clean.hasPrefix("/") ? [[]] : [home, []] {
                var parts: [String]? = base
                for part in clean.split(separator: "/") where part != "." {
                    if part != ".." { parts?.append(String(part)) } else if parts?.popLast() == nil { parts = nil }
                }
                if let parts, let found = pictures[key(parts.joined(separator: "/"))] { return found }
            }
            // Obsidian finds a bare name anywhere, which is only clear when there is one.
            if !clean.contains("/"), let same = names[key(clean)], same.count == 1 { return same[0] }
        }
        return nil
    }

    private static func lookup(_ paths: [String]) -> (pictures: [String: String], names: [String: [String]]) {
        (Dictionary(paths.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first }),
         Dictionary(grouping: paths) { key(($0 as NSString).lastPathComponent) })
    }

    // MARK: - Scan

    private struct Files { var pictures = [CleanupScan.Picture](), texts = [(path: String, url: URL, size: Int64)](), unreadable = [String]() }

    private static func collect(_ location: LibraryLocation, also folders: [URL]) throws -> Files {
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        var spark = stat()
        let whole = lstat(location.folder.appendingPathComponent("Spark").path, &spark) == 0 && spark.st_mode & S_IFMT == S_IFDIR
        var result = Files()
        func walk(_ folder: URL, _ parts: [String], pictures: Bool) throws {
            try Task.checkCancellation()
            let place = parts.joined(separator: "/")
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                result.unreadable.append(place)
                return
            }
            for name in names {
                if name == ".git" || name == ".DS_Store" || name.hasPrefix(".spark2-") { continue }
                let url = folder.appendingPathComponent(name), path = (parts + [name]).joined(separator: "/")
                let ending = (name as NSString).pathExtension.lowercased()
                var info = stat()
                guard lstat(url.path, &info) == 0 else { result.unreadable.append(path); continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    let inside = pictures && !LocalLibrary.excluded(name) && !(whole && parts.isEmpty && !["Spark", "output"].contains(name))
                    try walk(url, parts + [name], pictures: inside)
                case S_IFREG:
                    if name.hasPrefix("."), ending == "icloud" {
                        let real = (String(name.dropFirst().dropLast(7)) as NSString).pathExtension.lowercased()
                        if !opaque.contains(real) { result.unreadable.append(path) }
                        continue
                    }
                    if pictures, parts.last == "attachments", endings.contains(ending), !name.hasPrefix("."), info.st_nlink == 1 {
                        let time = info.st_mtimespec, change = info.st_ctimespec
                        let seconds = max(Double(time.tv_sec) + Double(time.tv_nsec) / 1e9, Double(change.tv_sec))
                        result.pictures.append(.init(path: path, size: info.st_size, inode: UInt64(info.st_ino),
                                                     modified: Date(timeIntervalSince1970: seconds)))
                    }
                    if !opaque.contains(ending) { result.texts.append((path, url, info.st_size)) }
                case S_IFLNK:
                    // What it points to may use pictures too, but is not followed.
                    if !opaque.contains(ending) { result.unreadable.append(path) }
                default: break
                }
            }
        }
        try walk(location.folder, [], pictures: true)
        for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
            try walk(folder, ["〔" + folder.lastPathComponent + "〕"], pictures: false)
        }
        return result
    }

    private static func contents(_ url: URL, path: String, size: Int64) -> String? {
        guard size <= textLimit, let data = try? Data(contentsOf: url) else { return nil }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Other kinds of files are searched as they are, a text in an unknown encoding counts as unread.
        return textual.contains((path as NSString).pathExtension.lowercased()) ? nil : String(decoding: data, as: UTF8.self)
    }

    static func digest(_ url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        do {
            while let part = try file.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        } catch { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// `kept` holds pictures a person decided to keep, with their digest.
    static func scan(_ location: LibraryLocation, also folders: [URL] = [], kept: [String: String] = [:],
                     now: Date = Date()) async throws -> CleanupScan {
        var files = try collect(location, also: folders)
        let (pictures, names) = lookup(files.pictures.map(\.path))
        let search = Names(Set(names.keys))
        var used = [String: [String: Int]](), places = [String: Set<String>](), fixed = Set<String>()
        for item in files.texts {
            try Task.checkCancellation()
            autoreleasepool {
                guard let text = contents(item.url, path: item.path, size: item.size) else {
                    files.unreadable.append(item.path)
                    return
                }
                let found = search.count(in: Array(text.utf8))
                guard !found.isEmpty else { return }
                for name in found.keys { for path in names[name] ?? [] { places[path, default: []].insert(item.path) } }
                let editable = ["md", "markdown"].contains((item.path as NSString).pathExtension.lowercased()) &&
                    !item.path.hasPrefix("〔") && !item.path.split(separator: "/").contains { LocalLibrary.excluded(String($0)) }
                var clear = [String: Int]()
                for link in links(text, in: item.path) {
                    guard let path = resolve(link.target, from: item.path, pictures: pictures, names: names) else { continue }
                    used[path, default: [:]][item.path, default: 0] += 1
                    if link.markdown, editable { clear[path, default: 0] += 1 }
                }
                // A name outside a plain picture link would stay behind when the link changes.
                for (name, times) in found {
                    let group = names[name] ?? []
                    if group.reduce(0, { $0 + (clear[$1] ?? 0) }) != times { fixed.formUnion(group) }
                }
            }
        }
        var result = CleanupScan()
        result.all = files.pictures.map(\.path)
        result.texts = files.texts.count
        result.unreadable = files.unreadable.sorted()
        func hashed(_ picture: CleanupScan.Picture) -> CleanupScan.Picture? {
            guard let digest = Self.digest(location.folder.appendingPathComponent(picture.path)) else { return nil }
            var copy = picture
            copy.digest = digest
            return copy
        }
        func recent(_ picture: CleanupScan.Picture) -> Bool { now.timeIntervalSince(picture.modified) < 86_400 }
        for picture in files.pictures.sorted(by: { $0.path < $1.path }) where used[picture.path] == nil {
            try Task.checkCancellation()
            guard let picture = hashed(picture), kept[picture.path] != picture.digest else { continue }
            let mentions = (places[picture.path] ?? []).sorted()
            if !mentions.isEmpty { result.unsure.append(.init(picture: picture, doubt: .mentioned, places: mentions)) }
            else if !files.unreadable.isEmpty { result.unsure.append(.init(picture: picture, doubt: .incomplete, places: [])) }
            else if recent(picture) { result.unsure.append(.init(picture: picture, doubt: .recent, places: [])) }
            else { result.unused.append(picture) }
        }
        guard files.unreadable.isEmpty else { return result }
        let candidates = Dictionary(grouping: files.pictures.filter { used[$0.path] != nil && !recent($0) }) {
            ($0.path as NSString).deletingLastPathComponent + "|\($0.size)"
        }
        for group in candidates.values where group.count > 1 {
            try Task.checkCancellation()
            for same in Dictionary(grouping: group.compactMap(hashed), by: \.digest).values where same.count > 1 {
                func uses(_ picture: CleanupScan.Picture) -> Int { used[picture.path]?.values.reduce(0, +) ?? 0 }
                // One that cannot be replaced has to be the one that stays.
                let ordered = same.sorted {
                    let left = (fixed.contains($0.path) ? 1 : 0, uses($0)), right = (fixed.contains($1.path) ? 1 : 0, uses($1))
                    return left == right ? $0.path < $1.path : left > right
                }
                let others = ordered.dropFirst().filter { !fixed.contains($0.path) }
                guard !others.isEmpty else { continue }
                result.copies.append(.init(kept: ordered[0], others: others,
                                           texts: Set(others.flatMap { used[$0.path]?.keys.map { $0 } ?? [] }).sorted()))
            }
        }
        result.copies.sort { $0.id < $1.id }
        return result
    }

    // MARK: - Clean

    /// Checks again, then moves the chosen pictures to the Trash. `scan` is what the person saw.
    static func clean(_ location: LibraryLocation, seen: CleanupScan, pictures: Set<String>, copies: Set<String>,
                      also folders: [URL] = [], now: Date = Date(), permits: @Sendable () async -> Bool,
                      trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
        async throws -> CleanupReport {
        let root = open(location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw LibraryIssue.unavailable }
        defer { close(root) }
        guard flock(root, LOCK_EX | LOCK_NB) == 0 else { throw LibraryWriter.Failure("资料库正在更新，请稍后重试。") }
        var report = CleanupReport(date: now), targets = [CleanupScan.Picture]()
        var fresh = try await scan(location, also: folders, now: now)
        let groups = seen.copies.filter { copies.contains($0.id) }
        for group in groups {
            guard fresh.copies.contains(group) else {
                report.skipped.append(.init(path: group.kept.path, reason: "扫描后有变化，这组没有合并"))
                continue
            }
            do {
                for path in group.texts {
                    guard await permits() else { throw LibraryIssue.changed }
                    if try replace(group, in: path, location: location, all: fresh) { report.rewritten += 1 }
                }
            } catch {
                report.skipped.append(.init(path: group.kept.path, reason: "合并中断：" + error.localizedDescription))
            }
        }
        if !groups.isEmpty {
            do { fresh = try await scan(location, also: folders, now: now) } catch {
                // Texts may have changed already, so what was done still has to be reported.
                for path in groups.flatMap({ $0.others.map(\.path) }) + pictures.sorted() {
                    report.skipped.append(.init(path: path, reason: "复查没有完成，没有移走"))
                }
                return report
            }
        }
        for group in groups {
            // Only a copy that no text mentions any more may go.
            for other in group.others { if let free = fresh.unused.first(where: { $0 == other }) { targets.append(free) } }
        }
        for path in pictures.sorted() {
            let before = seen.unsure.first { $0.id == path }
            if let free = fresh.unused.first(where: { $0.path == path }), free == seen.picture(path) { targets.append(free) }
            else if let before, let still = fresh.unsure.first(where: { $0.id == path }), still == before { targets.append(still.picture) }
            else { report.skipped.append(.init(path: path, reason: "扫描后有变化，没有移走")) }
        }
        for picture in targets {
            guard !Task.isCancelled, await permits() else {
                report.skipped.append(.init(path: picture.path, reason: "已停止，没有移走"))
                continue
            }
            var info = stat()
            let file = openat(root, picture.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            defer { if file >= 0 { close(file) } }
            guard file >= 0, fstat(file, &info) == 0, UInt64(info.st_ino) == picture.inode, info.st_size == picture.size,
                  (try? LibraryLocation(location.folder)) == location else {
                report.skipped.append(.init(path: picture.path, reason: "文件已变化，没有移走"))
                continue
            }
            do {
                try trash(location.folder.appendingPathComponent(picture.path))
                report.moved.append(.init(path: picture.path, bytes: picture.size))
            } catch {
                report.skipped.append(.init(path: picture.path, reason: "没能移进废纸篓：" + error.localizedDescription))
            }
        }
        return report
    }

    private static func replace(_ group: CleanupScan.Copies, in path: String, location: LibraryLocation, all: CleanupScan) throws -> Bool {
        let text = try LibraryWriter.latest(location, path: path)
        let (pictures, names) = lookup(all.all), others = Set(group.others.map(\.path))
        var result = text
        for link in links(text, in: path).filter(\.markdown).sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            guard let found = resolve(link.target, from: path, pictures: pictures, names: names), others.contains(found) else { continue }
            let folder = link.target.lastIndex(of: "/").map { String(link.target[...$0]) } ?? ""
            // The same way of writing the link may mean another picture with the new name.
            let target = [folder + address(group.kept.name), relative(group.kept.path, from: path)].first {
                resolve($0, from: path, pictures: pictures, names: names) == group.kept.path
            }
            guard let target else { throw LibraryWriter.Failure("新的图片链接不能确定指向哪一张。") }
            result.replaceSubrange(link.range, with: target)
        }
        guard result != text else { return false }
        return try LibraryWriter.write(location, path: path, text: result, expected: text)
    }

    private static func relative(_ path: String, from source: String) -> String {
        var to = path.split(separator: "/").map(String.init), from = source.split(separator: "/").dropLast().map(String.init)
        while let left = to.first, to.count > 1, left == from.first { to.removeFirst(); from.removeFirst() }
        return (from.map { _ in ".." } + to.map(address)).joined(separator: "/")
    }

    /// Safe both in `(…)` and in `(<…>)`.
    private static func address(_ name: String) -> String {
        name.map { character in
            "%<>#?() \"\\".contains(character) ? character.utf8.map { String(format: "%%%02X", $0) }.joined() : String(character)
        }.joined()
    }
}

/// What was cleaned and what a person decided to keep, for one library on this Mac.
struct CleanupHistory {
    private let defaults: UserDefaults, id: String

    init(_ location: LibraryLocation, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        id = LibraryWriter.hash(location.storageID)
    }

    var reports: [CleanupReport] {
        get { defaults.data(forKey: "cleanup.reports." + id).flatMap { try? JSONDecoder().decode([CleanupReport].self, from: $0) } ?? [] }
        nonmutating set { defaults.set(try? JSONEncoder().encode(Array(newValue.prefix(30))), forKey: "cleanup.reports." + id) }
    }

    var kept: [String: String] {
        get { defaults.dictionary(forKey: "cleanup.kept." + id) as? [String: String] ?? [:] }
        nonmutating set { defaults.set(newValue, forKey: "cleanup.kept." + id) }
    }
}
