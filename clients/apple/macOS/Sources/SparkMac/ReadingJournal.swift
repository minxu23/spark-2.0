import Foundation
import CryptoKit
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

struct ReadingSpot: Codable, Sendable, Equatable {
    var part: Int
    var block: Int
    var offset = 0.0
    var percent: Int?
    var imported = false
    var tab: String?
    var edition: String?
    var remoteFraction: Double?
}

struct LocalMark: Codable, Sendable, Identifiable {
    var id: String
    var block: Int
    let start: Int
    let quote: String
    var comment: String
    let total: Int
    let before: String
    let after: String
    var documentDigest: String?
}

extension UserDefaults {
    /// A value that cannot be read, such as one of a newer Spark, is replaced by the next save. The first one is kept aside.
    func readable<Value: Decodable>(_ type: Value.Type, _ key: String) -> Value? {
        guard let bytes = data(forKey: key) else { return nil }
        if let value = try? JSONDecoder().decode(type, from: bytes) { return value }
        if data(forKey: key + ".unreadable") == nil { set(bytes, forKey: key + ".unreadable") }
        return nil
    }
}

struct ReadingJournal {
    struct Row: Codable {
        var key: String
        var spot: ReadingSpot?
        var date: Double
        var documentID: String?
    }
    var preferences:UserDefaults? {defaults}
    private let defaults: UserDefaults?
    fileprivate let key: String
    private var rows: [Row] = []
    private var pages: [String: Int] = [:]
    private var flags: [String: Bool] = [:]
    private var bindings: [String:DocumentBinding] = [:]
    private var partsByArticle: [String:[String]] = [:]
    private var groupedArticleIDs = Set<String>()
    private var displacedAnchors = Set<String>()
    mutating func syncAliases() {
        let snapshot = Self.loadBindings(key, defaults: defaults)
        bindings = snapshot.filter { $0.value.active != false }
        // Never expose a moved document's annotations through its abandoned path.
        displacedAnchors = Set(snapshot.values.compactMap { binding -> String? in
            guard binding.id.hasPrefix("local:") else { return nil }
            return String(binding.id.dropFirst("local:".count))
        }).subtracting(bindings.keys)
        partsByArticle = Dictionary(bindings.values.compactMap { binding in
            binding.articleParts.map { (binding.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        groupedArticleIDs = Set(bindings.values.lazy.filter(\.hasOwnedMultipleDrafts).map(\.id))
    }
    fileprivate static func loadBindings(_ key: String, defaults: UserDefaults?) -> [String:DocumentBinding] {
        guard let defaults, let bytes = try? BindingFiles(defaults).read(key) else { return [:] }
        return (try? JSONDecoder().decode([String:DocumentBinding].self, from: bytes)) ?? [:]
    }
    private var memoryMarks: [String:[LocalMark]] = [:]
    fileprivate static func digest(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    init(_ location: LibraryLocation, defaults: UserDefaults?) {
        self.defaults = defaults
        key = "spark2.reading." + Self.digest(location.readingStorageID)
        rows = defaults?.readable([Row].self, key) ?? []
        pages = defaults?.dictionary(forKey: key + ".pages") as? [String:Int] ?? [:]
        flags = defaults?.dictionary(forKey: key + ".flags") as? [String:Bool] ?? [:]
        syncAliases()
    }

    /// Takes in what was written beside this copy, as a phone does while a window is open.
    mutating func reread() { refreshSnapshot() }

    private mutating func refreshSnapshot() {
        guard let defaults else {return}
        flags = defaults.dictionary(forKey:key+".flags") as? [String:Bool] ?? [:]
        pages = defaults.dictionary(forKey:key+".pages") as? [String:Int] ?? [:]
        rows = (try? JSONDecoder().decode([Row].self,from:defaults.data(forKey:key) ?? Data())) ?? []
    }
    // Use the journal only to order current, already enumerated files. Never bind a partial library.
    struct OpeningOrder: Sendable {
      let recent: Set<String>
      let bindings: [String: String]
      let flags: [String: Bool]

      func ordered(_ preview: LibraryPreview) async -> LibraryPreview {
        var page = preview
        var resume = [LibraryPreview.Entry](), pinned = [LibraryPreview.Entry]()
        for file in preview.files {
            let id = bindings[file.relative] ?? "local:" + file.relative
            let digest = ReadingJournal.digest(id)
            if recent.contains(digest) { resume.append(file) }
            else if pinned.count < 10 && (flags["star" + digest] == true || flags["later" + digest] == true) {
                pinned.append(file)
            }
        }
        var seen = Set<String>()
        page.files = []
        for entry in resume.prefix(10) + pinned + preview.files {
            if seen.insert(entry.relative).inserted { page.files.append(entry) }
        }
        return page
      }
    }

    var openingOrder: OpeningOrder {
        OpeningOrder(recent: Set(rows.suffix(5).map(\.key)), bindings: bindings.mapValues(\.id), flags: flags)
    }

    func saved(_ items: [Article]) -> [(Article, ReadingSpot?)] {
        var index = [String:Article]()
        for item in items { index[Self.digest(item.id)] = item }
        return rows.compactMap { row in
            guard let item = index[row.key] else { return nil }
            guard var spot = row.spot else { return (item, nil) }
            if let documentID = row.documentID {
                guard let part = item.documents.firstIndex(where: {
                    (bindings[$0.path]?.id ?? "local:" + $0.path) == documentID
                })
                else { return (item, nil) }
                spot.part = part
            } else if defaults != nil, item.documents.count > 1 || groupedArticleIDs.contains(item.id) {
                // An article ID can survive tab reordering and splitting a group. Index zero may still be ambiguous.
                return (item, nil)
            } else if !item.documents.isEmpty, !item.documents.indices.contains(spot.part) {
                return (item, nil)
            }
            return (item, spot)
        }
    }
    func lastReadingDates(for ids: [String]) -> [String: Date] {
        let index = Dictionary(ids.map { (Self.digest($0), $0) }, uniquingKeysWith: { first, _ in first })
        return rows.reduce(into: [:]) { dates, row in
            // Legacy reading positions store order in the date field. Only timestamped records count.
            guard (946684800...4102444800).contains(row.date), let id = index[row.key] else { return }
            let date = Date(timeIntervalSince1970: row.date)
            dates[id] = max(dates[id] ?? date, date)
        }
    }
    func page(_ path: String) -> Int { pages[Self.digest(path)] ?? 0 }
    private func markKey(_ path: String) -> String {
        guard let id = bindings[path]?.id, id.hasPrefix("local:") else { return path }
        return String(id.dropFirst("local:".count))
    }
    private func storedMarks(_ name: String) -> [LocalMark] {
        if let cached = memoryMarks[name] { return cached }
        guard let data = defaults?.data(forKey:name) else { return [] }
        return (try? JSONDecoder().decode([LocalMark].self,from:data)) ?? []
    }
    func marks(_ path: String) -> [LocalMark] {
        guard !displacedAnchors.contains(path) else { return [] }
        let stored = storedMarks(key + ".annotations." + Self.digest(markKey(path)))
        guard let binding = bindings[path] else { return stored }
        return stored.map { mark in
            // One from a phone is looked for by its words every time.
            guard mark.block != Self.anywhere, (mark.documentDigest ?? binding.initialDigest ?? binding.digest) != binding.digest else { return mark }
            // The reader looks for its words, and retains the note with its quote when they stand nowhere or more than once.
            var unresolved = mark
            unresolved.block = Self.anywhere
            return unresolved
        }
    }
    /// Instead of the number of a block, for a mark that was made on a phone.
    static let anywhere = -2
    mutating func remove(_ id: String, path: String) throws {
        guard !displacedAnchors.contains(path) else { throw LibraryIssue.changed }
        let name = key + ".annotations." + Self.digest(markKey(path)), existing = storedMarks(name)
        guard existing.contains(where: { $0.id == id }) else { return }
        let kept = existing.filter { $0.id != id }
        if let defaults { defaults.set(try JSONEncoder().encode(kept), forKey: name) } else { memoryMarks[name] = kept }
    }
    func annotated(_ path: String) -> Bool {
        !displacedAnchors.contains(path) && flag("marked", markKey(path)) == true
    }
    mutating func save(_ mark: LocalMark, path: String) throws {
        guard !displacedAnchors.contains(path) else { throw LibraryIssue.changed }
        let binding = bindings[path]
        if let defaults {
            let snapshot = Self.loadBindings(key, defaults: defaults)
            let latest = snapshot[path]
            guard latest?.id == binding?.id, latest?.digest == binding?.digest,
                  latest?.active != false else { throw LibraryIssue.changed }
            if binding == nil, snapshot.values.contains(where: { $0.id == "local:" + path }) {
                throw LibraryIssue.changed
            }
        }
        let anchor = markKey(path)
        let name = key + ".annotations." + Self.digest(anchor)
        var existing = storedMarks(name)
        if existing.isEmpty, defaults?.data(forKey:name) != nil { throw CocoaError(.fileReadCorruptFile) }
        if let i = existing.firstIndex(where: { $0.id == mark.id }) {
            existing[i].comment = mark.comment
        } else {
            var entry = mark
            entry.documentDigest = binding?.digest
            existing.append(entry)
        }
        let bytes = try JSONEncoder().encode(existing)
        guard bytes.count <= 2 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        if let defaults { defaults.set(bytes,forKey:name) } else { memoryMarks[name] = existing }
        setFlag("marked",anchor,value:true)
    }
    /// The name that the reading state of an article has. Nil for a file that the open library has not read yet,
    /// whose state may still lie under its earlier path.
    func identity(of article: Article) -> String? {
        guard !bindings.isEmpty, !article.documents.isEmpty else { return article.id }
        let ids = article.documents.map { bindings[$0.path]?.id }
        guard !ids.contains(nil) else { return nil }
        return ids.compactMap { $0 }.first { partsByArticle[$0] != nil } ?? ids[0]
    }
    func flag(_ name: String, _ id: String) -> Bool? { flags[name + Self.digest(id)] }
    mutating func setFlag(_ name: String, _ id: String, value: Bool) {
        refreshSnapshot()
        flags[name + Self.digest(id)] = value
        defaults?.set(flags, forKey: key + ".flags")
    }
    mutating func savePage(_ path: String, _ page: Int) {
        refreshSnapshot()
        pages[Self.digest(path)] = page
        defaults?.set(pages, forKey: key + ".pages")
    }
    private static func progress(_ row: Row) -> MacShare.Reading? {
        guard let spot = row.spot, let percent = spot.percent, (0...100).contains(percent),
              row.date > 0, row.date < 1e12 else { return nil }
        return .init(fraction: spot.remoteFraction ?? Double(percent) / 100,
                     updated: Int64((row.date * 1000).rounded()))
    }

    // Only look up overflow for articles present in the authorized catalog.
    private func overflow(_ hash: String) -> MacShare.Reading? {
        guard let data = defaults?.data(forKey: key + ".progress." + hash) else { return nil }
        return try? JSONDecoder().decode(MacShare.Reading.self, from: data)
    }

    func personalReadings() -> [String: MacShare.Reading] {
        var result = [String: MacShare.Reading]()
        for row in rows { result[row.key] = Self.progress(row) }
        return result
    }

    func personalReading(_ id: String, recent: [String: MacShare.Reading]) -> MacShare.Reading? {
        let hash = Self.digest(id)
        guard let value = recent[hash] ?? overflow(hash), value.isValid else { return nil }
        return value
    }

    static func personalKey(_ id: String) -> String { digest(id) }

    mutating func accept(_ reading: MacShare.Reading, for id: String) throws -> Bool {
        guard reading.isValid, let defaults else { throw PersonalCatalog.Problem.unknown }
        if let data = defaults.data(forKey: key) { rows = try JSONDecoder().decode([Row].self, from: data) }
        let hashed = Self.digest(id)
        if let previous = personalReadings()[hashed] ?? overflow(hashed), previous.updated >= reading.updated {
            return previous == reading
        }
        let spot = ReadingSpot(part: 0, block: 0, percent: Int((reading.fraction * 100).rounded()),
                               remoteFraction: reading.fraction)
        rows.removeAll { $0.key == hashed }
        rows.append(Row(key: hashed, spot: spot, date: Double(reading.updated) / 1000,
                        documentID: partsByArticle[id]?.first))
        flush()
        return true
    }

    mutating func record(_ id: String, _ spot: ReadingSpot) {
        refreshSnapshot()
        let hashed = Self.digest(id)
        // A locally observed scroll follows any accepted device clock skew.
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let previous = rows.last { $0.key == hashed }.flatMap(Self.progress) ?? overflow(hashed)
        let date = Double(max(now, (previous?.updated ?? 0) + 1)) / 1000
        rows.removeAll { $0.key == hashed }
        let documents = partsByArticle[id] ?? []
        let documentID = documents.indices.contains(spot.part) ? documents[spot.part] : nil
        rows.append(.init(key: hashed, spot: spot, date: date, documentID: documentID))
        flush()
    }
    private mutating func flush() {
        // Keep one compact value per evicted article, never a log of scroll events.
        for row in rows.dropLast(300) {
            if let reading = Self.progress(row), let data = try? JSONEncoder().encode(reading) {
                defaults?.set(data, forKey: key + ".progress." + row.key)
            }
        }
        rows = Array(rows.suffix(300))
        if let data = try? JSONEncoder().encode(rows) { defaults?.set(data, forKey: key) }
    }

    struct ImportResult {
        var matched = 0, skipped = 0, pages = 0
        var summary: String { "已导入 \(matched) 条阅读记录、\(pages) 个 PDF 页码。跳过 \(skipped) 条未匹配或已有的记录。" }
    }

    // 老手机按稿件页签保存块号。老电脑的 JSONL 只有阅读时间，不推算百分比。
    mutating func restore(_ data: Data, in library: LocalLibrary) throws -> ImportResult {
        guard key == ReadingJournal(library.location, defaults: nil).key else { throw LibraryIssue.changed }
        refreshSnapshot()
        struct Positions: Decodable {
            struct Doc: Decodable { let path: String; let spots: [String:Int] }
            let docs: [Doc]
        }
        struct Event: Decodable {
            let path: String?
            let show: String?
            let entry: String?
            let at: Double
        }
        var result = ImportResult()
        var index: [String:(Article,Int)] = [:]
        var episodes: [String:Article] = [:]
        var duplicatePaths = Set<String>()
        var ambiguous = Set<String>()
        for article in library.articles {
            for (n,doc) in article.documents.enumerated() {
                if index.updateValue((article,n), forKey: doc.path) != nil { duplicatePaths.insert(doc.path) }
                if let entry = article.legacyEntry {
                    let parent = (doc.path as NSString).deletingLastPathComponent
                    let folder = ["notes","speech","transcripts"].contains((parent as NSString).lastPathComponent)
                        ? (parent as NSString).deletingLastPathComponent : parent
                    let key = folder + "/" + entry
                    if let prior = episodes[key], prior.id != article.id { ambiguous.insert(key) }
                    episodes[key] = article
                }
            }
        }
        for key in ambiguous { episodes.removeValue(forKey:key) }
        for path in duplicatePaths { index.removeValue(forKey: path) }
        func keyFor(_ path: String) -> String {
            library.location.folder.lastPathComponent == "Spark" && path.hasPrefix("Spark/")
                ? String(path.dropFirst(6)) : path
        }
        // Older logs predate the 播客/会议 folders. Keep the entire source-relative path.
        func match<T>(_ path: String, in table: [String:T], conflicts: Set<String>) -> (value: T?, unsafe: Bool) {
            let exact = keyFor(path)
            let prefix=library.location.folder.lastPathComponent == "Spark" ? "" : "Spark/"
            let rel=path.hasPrefix("Spark/") ? String(path.dropFirst(6)) : path
            let pieces=rel.components(separatedBy: "/")
            guard !pieces.contains(where: { $0.isEmpty || LocalLibrary.excluded($0) }),
                  !conflicts.contains(exact) else { return (nil, true) }
            if let hit = table[exact] { return (hit, false) }
            var alternatives=[String]()
            if rel.hasPrefix("信息跟进/") {
                alternatives.append("信息/"+rel.dropFirst("信息跟进/".count))
            } else if pieces.count >= 2, !["播客","会议","信息","剪藏","论文","笔记","报告"].contains(pieces[0]) {
                alternatives=["播客/"+rel,"会议/"+rel]
            }
            let candidates = ([rel] + alternatives).map { prefix + $0 }
            let hits = candidates.compactMap { table[$0] }
            if hits.count > 1 || candidates.contains(where: conflicts.contains) { return (nil, true) }
            return (hits.first, false)
        }
        var incoming = [String:Row]()
        let protected = Set(rows.filter { $0.spot != nil }.map(\.key))
        let positions = try? JSONDecoder().decode(Positions.self, from: data)
        if let positions {
            let counts = positions.docs.reduce(into:[String:Int]()) { values, doc in
                if let (item, part) = match(doc.path, in: index, conflicts: duplicatePaths).value {
                    values[item.documents[part].path, default: 0] += 1
                }
            }
            for (n, doc) in positions.docs.enumerated() {
                guard let (item, i) = match(doc.path, in: index, conflicts: duplicatePaths).value,
                      counts[item.documents[i].path] == 1 else { result.skipped += 1; continue }
                let part = item.documents[i]
                if let page = doc.spots["pdf"], page > 0, page < 1_000_000,
                   let pdf = part.pdf, let path = LibraryAsset.resolve(pdf, from: part.path),
                   library.asset(path)?.mime == "application/pdf", pages[Self.digest(path)] == nil {
                    savePage(path, page)
                    result.pages += 1
                }
                let key = Self.digest(item.id)
                let tabs = part.tab == "article" && item.documents.count == 1 ? ["doc"] : [part.tab,"doc","paperBody","guide"]
                guard !protected.contains(key), let tab = tabs.first(where:{ doc.spots[$0] != nil }), let block = doc.spots[tab],
                      block > 0, block < 1_000_000 else {
                    if doc.spots["pdf"] == nil { result.skipped += 1 }
                    continue
                }
                let spot = ReadingSpot(part: i, block: block, imported: true, tab: tab)
                // Spark 1.0 ReadingPositions appends the most recently read document last.
                let documentID = bindings[part.path]?.id ?? "local:" + part.path
                incoming[key] = Row(key: key, spot: spot, date: Double(n), documentID: documentID)
            }
        } else {
            var parsed = false
            for line in data.split(separator: 10) {
                guard let ev = try? JSONDecoder().decode(Event.self, from: Data(line)),
                      (946684800...4102444800).contains(ev.at) else { result.skipped += 1; continue }
                parsed = true
                let pathMatch = ev.path.map { match($0, in: index, conflicts: duplicatePaths) }
                guard pathMatch?.unsafe != true else { result.skipped += 1; continue }
                let fromPath = pathMatch?.value?.0
                let fromEntry = match((ev.show ?? "") + "/" + (ev.entry ?? ""), in: episodes, conflicts: ambiguous).value
                if let fromPath, let fromEntry, fromPath.id != fromEntry.id { result.skipped += 1; continue }
                guard let found = fromPath ?? fromEntry else { result.skipped += 1; continue }
                let key = Self.digest(found.id)
                if protected.contains(key) { result.skipped += 1; continue }
                if (incoming[key]?.date ?? 0) < ev.at { incoming[key] = Row(key: key, spot: nil, date: ev.at) }
            }
            guard parsed else { throw CocoaError(.fileReadCorruptFile) }
        }
        if positions == nil {
            for row in rows where (incoming[row.key]?.date ?? .infinity) <= row.date {
                incoming.removeValue(forKey: row.key)
                result.skipped += 1
            }
        }
        rows.removeAll { incoming[$0.key] != nil }
        let keep = max(0,300 - rows.count)
        let added = incoming.values.sorted { $0.date < $1.date }.suffix(keep)
        result.matched = added.count
        result.skipped += incoming.count - added.count
        rows = added + rows
        flush()
        return result
    }
}

struct ReadingImport: View {
    let workspace: Workspace
    @State private var status = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("导入旧版阅读记录…") {
                let panel = NSOpenPanel()
                panel.title = "选择旧版阅读位置或阅读日志副本"
                panel.allowedContentTypes = [.json, UTType(filenameExtension: "jsonl") ?? .data]
                panel.allowsMultipleSelection = false
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                    status = try workspace.importReading(Data(contentsOf: url))
                } catch { status = "无法读取。请选择不超过 32 MB 的旧版阅读位置或日志副本。" }
            }
            Text(status.isEmpty ? "手机 reading-positions.json 可按段落恢复。电脑 reading-log.jsonl 仅导入读过的文章。保留已有位置。" : status)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension ReadingJournal {
    // Adopt a pre-rename namespace only at its original location and with a verified source file.
    fileprivate static func migrateLegacyState(_ library: LocalLibrary, to key: String, defaults: UserDefaults) {
        let files = BindingFiles(defaults)
        guard !files.exist(key) else { return }
        let legacy = "spark2.reading." + digest(library.location.storageID)
        guard legacy != key else { return }
        let old = loadBindings(legacy, defaults: defaults)
        guard old.contains(where: { path, binding in
            guard binding.active != false, let record = library.records[path] else { return false }
            return binding.inode == record.inode && binding.digest == Data(record.digest).base64EncodedString()
        }) else { return }
        let values = defaults.dictionaryRepresentation()
        guard !values.keys.contains(where: { $0 == key || $0.hasPrefix(key + ".") }) else { return }
        if let bytes = try? files.read(legacy) { files.write(bytes, key) }
        for (name, value) in values where (name == legacy || name.hasPrefix(legacy + ".")) && name != legacy + ".bindings" {
            defaults.set(value, forKey: key + String(name.dropFirst(legacy.count)))
        }
    }

    /// Whether anything was read, marked or chosen in a library.
    static func isUsed(_ location: LibraryLocation, defaults: UserDefaults) -> Bool {
        let journal = ReadingJournal(location, defaults: defaults)
        return !journal.rows.isEmpty || !journal.flags.isEmpty || !journal.pages.isEmpty
    }

    /// The path of the document that goes on as the article with each number, and the files of the old library that have no number.
    struct Moved { var primary = [String: String](), left = [String]() }

    /// Takes everything that was read and marked along to the library that the migration tool made of this one.
    /// The articles keep their names, so flags, marks and lists of them stay valid. Several drafts that became one file are joined.
    /// `numbers` and `files` go by the paths in the old library. Nothing is written with `isTrial`, and nothing of the old library ever changes.
    static func carry(_ old: LibraryLocation, to new: LibraryLocation, numbers: [String: String], files: [String: [String]],
                      defaults: UserDefaults, isTrial: Bool) throws -> Moved {
        let from = ReadingJournal(old, defaults: nil).key, to = ReadingJournal(new, defaults: nil).key, store = BindingFiles(defaults)
        func decoded<Value: Decodable>(_ type: Value.Type, _ suffix: String) throws -> Value? {
            try defaults.data(forKey: from + suffix).map { try JSONDecoder().decode(type, from: $0) }
        }
        var bindings = try store.read(from).map { try JSONDecoder().decode([String: DocumentBinding].self, from: $0) } ?? [:]
        var rows = try decoded([Row].self, "") ?? []
        var flags = defaults.dictionary(forKey: from + ".flags") as? [String: Bool] ?? [:]
        var pages = defaults.dictionary(forKey: from + ".pages") as? [String: Int] ?? [:]
        var marks = [String: Data](), progress = [String: Data]()
        for (name, value) in defaults.dictionaryRepresentation() {
            guard let bytes = value as? Data else { continue }
            if name.hasPrefix(from + ".annotations.") { marks[String(name.dropFirst(from.count))] = bytes }
            if name.hasPrefix(from + ".progress.") { progress[String(name.dropFirst(from.count))] = bytes }
        }
        func anchor(_ id: String) -> String { id.hasPrefix("local:") ? String(id.dropFirst("local:".count)) : id }
        func drawer(_ id: String) -> String { ".annotations." + digest(anchor(id)) }

        var moved = Moved()
        let active = bindings.filter { $0.value.active != false }
        moved.left = active.keys.filter { numbers[$0] == nil }.sorted()
        let groups = Dictionary(grouping: active.keys.filter { numbers[$0] != nil }) { numbers[$0]! }
        let used = Set(groups.keys)
        for path in bindings.keys {
            // Only the one that goes on may have the number, or it would not be found by it.
            if let id = bindings[path]?.sparkID, used.contains(id) { bindings[path]?.sparkID = nil }
            bindings[path]?.inode = nil
        }
        func date(_ id: String) -> Double { let key = digest(id); return rows.last { $0.key == key }?.date ?? 0 }
        var spots = [String: String]()
        for (number, paths) in groups {
            // The first draft of an article bears its name. Of two articles the one that was read last goes on.
            let order = paths.map { (path: $0, isArticle: bindings[$0]?.articleParts != nil, date: date(bindings[$0]?.id ?? "")) }
                .sorted { ($0.isArticle ? 0 : 1, -$0.date, $0.path) < ($1.isArticle ? 0 : 1, -$1.date, $1.path) }
            guard let first = order.first?.path, let main = bindings[first]?.id else { continue }
            moved.primary[number] = first
            spots[digest(main)] = main
            var joined = try marks[drawer(main)].map { try JSONDecoder().decode([LocalMark].self, from: $0) } ?? []
            let count = joined.count
            for path in order.dropFirst().map(\.path) {
                guard let other = bindings[path] else { continue }
                let (key, mainKey) = (digest(other.id), digest(main))
                if let bytes = marks[drawer(other.id)] {
                    for var mark in try JSONDecoder().decode([LocalMark].self, from: bytes) where !joined.contains(where: { $0.id == mark.id }) {
                        // From another text, so the reader looks for its words.
                        mark.documentDigest = mark.documentDigest ?? other.initialDigest ?? other.digest
                        joined.append(mark)
                    }
                }
                // A star, 「稍后读」 and the like of either one count.
                for name in Set(flags.keys.filter { $0.hasSuffix(key) }.map { String($0.dropLast(key.count)) }) {
                    let (own, its) = (flags[name + mainKey], flags[name + key])
                    flags[name + mainKey] = own == true || its == true
                }
                if let row = rows.last(where: { $0.key == key }), !rows.contains(where: { $0.key == mainKey }) {
                    rows.append(Row(key: mainKey, spot: row.spot, date: row.date, documentID: nil))
                }
                if progress[".progress." + mainKey] == nil { progress[".progress." + mainKey] = progress[".progress." + key] }
                bindings[path]?.active = false
            }
            if joined.count > count {
                marks[drawer(main)] = try JSONEncoder().encode(joined)
                flags["marked" + digest(anchor(main))] = true
            }
            bindings[first]?.sparkID = number
            bindings[first]?.articleParts = [main]
            bindings[first]?.wasGrouped = nil
        }
        // The blocks of the new files are others. How far somebody had read stays true.
        rows = rows.sorted { $0.date < $1.date }.map { row in
            guard let id = spots[row.key] else { return row }
            let spot = row.spot.flatMap { spot in
                spot.percent.map { ReadingSpot(part: 0, block: 0, percent: $0, remoteFraction: spot.remoteFraction ?? Double($0) / 100) }
            }
            return Row(key: row.key, spot: spot, date: row.date, documentID: spot == nil ? nil : id)
        }
        for (path, places) in files {
            guard let page = pages[digest(path)] else { continue }
            for place in places where pages[digest(place)] == nil { pages[digest(place)] = page }
        }
        guard !isTrial else { return moved }
        defaults.set(try JSONEncoder().encode(rows), forKey: to)
        defaults.set(flags, forKey: to + ".flags")
        defaults.set(pages, forKey: to + ".pages")
        for (suffix, bytes) in marks.merging(progress, uniquingKeysWith: { one, _ in one }) { defaults.set(bytes, forKey: to + suffix) }
        store.write(try JSONEncoder().encode(bindings), to)
        return moved
    }

    static func exportState(_ location:LibraryLocation,defaults:UserDefaults = .standard)throws ->Data {
        let key=ReadingJournal(location,defaults:nil).key
        let values=defaults.dictionaryRepresentation().filter { $0.key==key || $0.key.hasPrefix(key+".") }
        var data=Dictionary(uniqueKeysWithValues:values.map { (String($0.key.dropFirst(key.count)),$0.value) })
        data[".bindings"]=try BindingFiles(defaults).read(key)
        return try PropertyListSerialization.data(fromPropertyList:data,format:.binary,options:0)
    }
    static func validateBackupState(_ data: Data) throws {
        _ = try decodedBackupState(data)
    }

    static func validateBackupBindings(_ data: Data, files: [String: UInt64]) throws {
        _ = try decodedBackupState(data, files: files)
    }

    static func validateBackupContents(_ data: Data, hashes: [String: String]) throws {
        _ = try decodedBackupState(data, hashes: hashes)
    }

    private static func decodedBackupState(
        _ data: Data, files: [String: UInt64]? = nil, hashes: [String: String]? = nil,
        clearInodes: Bool = false
    ) throws -> [String: Any] {
        guard var values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw LibraryIssue.changed }
        let decoder = JSONDecoder()
        for (suffix, value) in values {
            switch suffix {
            case ".bindings":
                guard let bytes = value as? Data else { throw LibraryIssue.changed }
                let bindings = try decoder.decode([String: DocumentBinding].self, from: bytes)
                if let files {
                    for (path, binding) in bindings where binding.active != false {
                        guard let inode = binding.inode, files[path] == inode else {
                            throw LibraryWriter.Failure("阅读状态与当前稿件不匹配。请刷新资料库后重试备份。")
                        }
                    }
                }
                if let hashes {
                    for (path, binding) in bindings where binding.active != false {
                        guard hashes[path] == binding.digest else {
                            throw LibraryWriter.Failure("阅读状态与稿件内容不匹配。请刷新原资料库后重新备份。")
                        }
                    }
                }
                if clearInodes {
                    values[suffix] = try JSONEncoder().encode(bindings.mapValues { binding in
                        var restored = binding
                        // The destination has its own inodes.
                        restored.inode = nil
                        return restored
                    })
                }
            case ".flags":
                guard value is [String: Bool] else { throw LibraryIssue.changed }
            case ".pages":
                guard value is [String: Int] else { throw LibraryIssue.changed }
            case "":
                guard let bytes = value as? Data else { throw LibraryIssue.changed }
                _ = try decoder.decode([Row].self, from: bytes)
            default:
                guard let bytes = value as? Data else { throw LibraryIssue.changed }
                // What could not be read was set aside as it is.
                if suffix.hasSuffix(".unreadable") { continue }
                // How far an article was read that is no longer among the latest 300.
                if suffix.hasPrefix(".progress.") { _ = try decoder.decode(MacShare.Reading.self, from: bytes); continue }
                guard suffix.hasPrefix(".annotations.") else { throw LibraryIssue.changed }
                _ = try decoder.decode([LocalMark].self, from: bytes)
            }
        }
        return values
    }

    static func importState(_ data: Data, into location: LibraryLocation, defaults: UserDefaults = .standard) throws {
        let key = ReadingJournal(location, defaults: nil).key
        let values = try decodedBackupState(data, clearInodes: true)
        let files = BindingFiles(defaults)
        guard values.keys.allSatisfy({ defaults.object(forKey: key + $0) == nil }),
              values[".bindings"] == nil || !files.exist(key) else { throw LibraryIssue.changed }
        for (suffix, value) in values {
            if suffix == ".bindings", let bytes = value as? Data { files.write(bytes, key) }
            else { defaults.set(value, forKey: key + suffix) }
        }
    }
}

fileprivate struct DocumentBinding: Codable, Equatable {
    var id: String
    let digest: String
    let title: String
    var inode: UInt64?
    var initialDigest: String?
    var articleParts: [String]?
    var active: Bool?
    var wasGrouped: Bool?
    var sparkID: String?
    var originalSize: Int?
    var bodySamples: [String]?

    // Bounded fingerprints of substantial non-heading lines. No source text is stored.
    static func samples(_ body: String) -> [String] {
        var samples = [String]()
        for line in body.prefix(16384).split(separator: "\n") where !line.hasPrefix("#") {
            let bytes = Data(line.utf8.prefix(24))
            guard bytes.count >= 16 else { continue }
            let hash = Data(SHA256.hash(data: bytes).prefix(16)).base64EncodedString()
            if !samples.contains(hash) { samples.append(hash) }
            if samples.count == 8 { break }
        }
        return samples
    }

    func continuesLegacyDraft(_ file: Self, original: String, key: String, defaults: UserDefaults) -> Bool {
        guard sparkID == nil, file.sparkID == nil, title == file.title, active != false else { return false }
        // Append-only edits must retain the entire previous file, including a nonempty body.
        if let size = originalSize, size > 0, size < original.utf8.count,
           let next = original.utf8.dropFirst(size).first, next == 10 || next == 13,
           Data(SHA256.hash(data: Data(original.utf8.prefix(size)))).base64EncodedString() == digest {
            return true
        }
        guard let old = bodySamples, let new = file.bodySamples else { return false }
        let shared = Set(old).intersection(new).count
        // A shared template alone cannot authorize transferring a private annotation.
        guard shared >= 3, shared * 3 >= max(old.count, new.count) * 2, id.hasPrefix("local:") else { return false }
        let anchor = String(id.dropFirst("local:".count))
        let name = key + ".annotations." + ReadingJournal.digest(anchor)
        guard let data = defaults.data(forKey: name),
              let marks = try? JSONDecoder().decode([LocalMark].self, from: data),
              !marks.isEmpty, marks.count <= 64 else { return false }
        return marks.allSatisfy { mark in
            let context = mark.before + mark.quote + mark.after
            return mark.documentDigest == digest && !mark.quote.isEmpty && context.utf8.count >= 24 &&
                original.range(of: context, options: .literal) != nil
        }
    }

    static func merging(_ file: Data, _ newer: Data) -> Data? {
        let decoder = JSONDecoder()
        guard let file = try? decoder.decode([String: Self].self, from: file) else { return nil }
        guard let newer = try? decoder.decode([String: Self].self, from: newer) else { return try? JSONEncoder().encode(file) }
        return try? JSONEncoder().encode(merged(file, newer))
    }

    /// An older Spark knows nothing of the file and has started again: it knows the present contents, the file knows
    /// which document each one was before it was renamed.
    private static func merged(_ file: [String: Self], _ newer: [String: Self]) -> [String: Self] {
        var result = file
        let present = newer.filter { $0.value.active != false }
        func source(_ path: String, _ entry: Self) -> String? {
            if let prior = file[path], prior.active != false || prior.id == entry.id { return path }
            // Renamed since. Only one that has left its place comes into question.
            let left = file.filter { $0.value.active != false && present[$0.key] == nil }
            for isSame in [{ entry.id != "local:" + path && $0.id == entry.id }, { entry.sparkID != nil && $0.sparkID == entry.sparkID },
                           { entry.inode != nil && $0.inode == entry.inode && $0.title == entry.title }, { $0.digest == entry.digest }] as [(Self) -> Bool] {
                let hits = left.filter { isSame($0.value) }
                if hits.count == 1 { return hits.first?.key }
            }
            return nil
        }
        var taken = Set<String>()
        for path in present.keys.sorted() {
            guard var entry = present[path] else { continue }
            if let place = source(path, entry), let prior = file[place], taken.insert(prior.id).inserted {
                entry.id = prior.id
                entry.initialDigest = prior.initialDigest ?? prior.digest
                entry.articleParts = prior.articleParts ?? entry.articleParts
                if prior.hasOwnedMultipleDrafts { entry.wasGrouped = true }
                if place != path { result[place] = nil }
            } else if taken.contains(entry.id) || file.values.contains(where: { $0.id == entry.id }) {
                entry.id = "local:" + path + "#" + UUID().uuidString
            }
            taken.insert(entry.id)
            if let away = result[path], away.id != entry.id, away.active == false { result["\0" + away.id] = away }
            result[path] = entry
        }
        return result
    }

    var hasOwnedMultipleDrafts: Bool { wasGrouped == true || (articleParts?.count ?? 0) > 1 }
}

extension LocalLibrary {
    func bound(_ defaults: UserDefaults?, editedPath: String? = nil) -> Self {
        var copy = self
        for i in copy.articles.indices { copy.articles[i].recountExcerptOccurrences() }
        guard let defaults else { return copy }
        let key = ReadingJournal(location, defaults: nil).key
        let files = BindingFiles(defaults)
        files.moveOut(merging: DocumentBinding.merging)
        ReadingJournal.migrateLegacyState(self, to: key, defaults: defaults)
        var stored: Data?, isReadable = true, isAway = false
        do { stored = try files.read(key) } catch { isAway = !BindingFiles.isMissing(error) }
        let decoded = stored.flatMap { try? JSONDecoder().decode([String:DocumentBinding].self, from: $0) }
        if stored != nil, decoded == nil { isReadable = false }
        let old = decoded ?? [:]
        var current: [String:DocumentBinding] = [:]
        for item in articles {
            for doc in item.documents {
                guard let record = records[doc.path] else { continue }
                let body = record.article.documents.first?.markdown ?? ""
                let legacy = record.article.sparkID == nil
                let digest = Data(record.digest).base64EncodedString()
                let unchanged = old[doc.path].flatMap { $0.digest == digest ? $0 : nil }
                current[doc.path] = DocumentBinding(id: "local:" + doc.path,
                    digest: digest,
                    title: LibraryWriter.hash(record.article.title), inode: record.inode,
                    sparkID: record.article.sparkID,
                    originalSize: legacy && body.contains(where: { !$0.isWhitespace })
                        ? record.article.originals[doc.path]?.utf8.count : nil,
                    bodySamples: legacy ? (unchanged?.bodySamples ?? DocumentBinding.samples(body)) : nil)
            }
        }
        // Count source files before grouping. Inactive owners also veto ambiguous recovery.
        let byUUID = Dictionary(grouping: old.values, by: \.sparkID)
        let uuidCounts = records.values.reduce(into: [String:Int]()) { counts, record in
            if let id = record.article.sparkID { counts[id, default: 0] += 1 }
        }
        let byDigest = Dictionary(grouping: old.values, by: \.digest)
        let byInode = Dictionary(grouping: old.values, by: \.inode)
        let digestCounts = Dictionary(grouping: current.values, by: \.digest)
        let inodeCounts = Dictionary(grouping: current.values, by: \.inode)
        var updated: [String:DocumentBinding] = [:]
        var used = Set<String>()
        let reserved = Set(old.values.map(\.id))
        let paths = current.keys.sorted()

        // Atomic saves can change the inode. Neither side may be a moved sibling.
        func unchangedAtPath(_ prior: DocumentBinding, _ file: DocumentBinding) -> Bool {
            guard prior.digest == file.digest else { return false }
            if prior.inode == file.inode || prior.inode == nil { return true }
            return prior.sparkID != nil && prior.sparkID == file.sparkID &&
                inodeCounts[prior.inode] == nil && byInode[file.inode] == nil
        }

        func bind(_ path: String, _ previous: DocumentBinding? = nil) {
            guard let file = current[path], updated[path] == nil else { return }
            if let previous {
                guard !used.contains(previous.id) else { return }
                if let id = previous.sparkID {
                    guard id == file.sparkID else { return }
                    // Duplicate UUIDs may retain a proven path binding, never borrow another path's state.
                    if uuidCounts[id] != 1 || byUUID[id]?.count != 1 {
                        guard old[path]?.id == previous.id, previous.active != false,
                              (path == editedPath || unchangedAtPath(previous, file))
                        else { return }
                    }
                } else if file.sparkID != nil, previous.digest != file.digest, path != editedPath {
                    return
                }
            }
            let id = previous?.id ?? (reserved.contains(file.id) ? file.id + "#" + UUID().uuidString : file.id)
            used.insert(id)
            updated[path] = DocumentBinding(id: id, digest: file.digest, title: file.title, inode: file.inode,
                initialDigest: previous?.initialDigest ?? previous?.digest ?? file.digest,
                wasGrouped: previous?.hasOwnedMultipleDrafts == true ? true : nil, sparkID: file.sparkID,
                originalSize: file.originalSize, bodySamples: file.bodySamples)
        }

        // Reuse the journal key even across atomic saves, renames and intervening scans.
        for path in paths {
            guard let id = current[path]?.sparkID, uuidCounts[id] == 1,
                  let owners = byUUID[id], owners.count == 1 else { continue }
            bind(path, owners.first)
        }
        // Retain unchanged files at their paths and edits confirmed by the writer.
        for path in paths {
            guard let prior = old[path], prior.active != false, let file = current[path] else { continue }
            if unchangedAtPath(prior, file) || path == editedPath {
                bind(path, prior)
            }
        }
        for path in paths where updated[path] == nil {
            guard let file = current[path], inodeCounts[file.inode]?.count == 1,
                  let candidates = byInode[file.inode] else { continue }
            let unchanged = candidates.filter { $0.digest == file.digest }
            if unchanged.count == 1 {
                bind(path, unchanged.first)
            } else if let prior = candidates.first, candidates.count == 1,
                      let original = records[path]?.article.originals[path],
                      prior.continuesLegacyDraft(file, original: original, key: key, defaults: defaults) {
                bind(path, prior)
            }
        }
        // Imported bindings have no source inode. Restore them by path and contents first.
        for path in paths where updated[path] == nil {
            guard let prior = old[path], prior.active != false, prior.inode == nil,
                  prior.digest == current[path]?.digest else { continue }
            bind(path, prior)
        }
        for path in paths where updated[path] == nil {
            guard let file = current[path] else { continue }
            if digestCounts[file.digest]?.count == 1, let matches = byDigest[file.digest], matches.count == 1,
               let prior = matches.first, prior.inode == nil {
                bind(path, prior)
            }
            bind(path)
        }

        // Keep a grouped article's identity when its original primary document is still in the group.
        let oldArticles = Set(old.values.filter { ($0.articleParts?.count ?? 0) > 1 }.map(\.id))
        for i in articles.indices {
            let documents = articles[i].documents
            let ids = documents.map { updated[$0.path]?.id ?? "local:" + $0.path }
            guard let first = documents.first else { continue }
            let surviving = documents.filter { doc in updated[doc.path].map { oldArticles.contains($0.id) } == true }
            let primary = surviving.count == 1 ? surviving[0] : first
            guard let id = updated[primary.path]?.id else { continue }
            copy.articles[i].id = id
            updated[primary.path]?.articleParts = ids
        }
        // Keep displaced identities available for unambiguous restoration without reusing their IDs.
        for (path, prior) in old where !used.contains(prior.id) {
            var archived = prior
            archived.active = false
            let slot = updated[path] == nil ? path : "\0" + prior.id
            updated[slot] = archived
        }
        // A file that cannot be read now may be readable at the next scan. Writing would cut it off for good.
        if !isAway, updated != old || decoded == nil, let data = try? JSONEncoder().encode(updated) { files.write(data, key, replacing: isReadable) }
        return copy
    }
}

extension Article {
    // WebKit compares the literal quote in the Markdown token, including its Unicode representation.
    mutating func recountExcerptOccurrences() {
        var counts: [Int:[Data:Int]] = [:]
        for i in excerpts.indices where excerpts[i].target == nil {
            let part = excerpts[i].part
            let quote = Data(excerpts[i].text.utf8)
            excerpts[i].occurrence = counts[part, default: [:]][quote, default: 0]
            counts[part, default: [:]][quote, default: 0] += 1
        }
        for i in excerpts.indices where excerpts[i].target == nil {
            excerpts[i].count = counts[excerpts[i].part]?[Data(excerpts[i].text.utf8)] ?? 1
        }
    }
}
