import Foundation
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

struct ReadingSpot: Codable, Sendable, Equatable {
    var part: Int
    var block: Int
    var offset = 0.0
    var percent: Int?
    var imported = false
    var tab: String?
}

struct LocalMark: Codable, Sendable, Identifiable {
    var id: String
    let block: Int
    let start: Int
    let quote: String
    var comment: String
    let total: Int
    let before: String
    let after: String
}

struct ReadingJournal {
    struct Row: Codable {
        var key: String
        var spot: ReadingSpot?
        var date: Double
    }
    private let defaults: UserDefaults?
    private let key: String
    private var rows: [Row] = []
    private var pages: [String: Int] = [:]
    private var flags: [String: Bool] = [:]
    private var memoryMarks: [String:[LocalMark]] = [:]
    private static func digest(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }

    init(_ location: LibraryLocation, defaults: UserDefaults?) {
        self.defaults = defaults
        key = "spark2.reading." + Self.digest("\(location.volume ?? "")|\(location.inode)|\(location.folder.path)")
        if let data = defaults?.data(forKey: key) {
            rows = (try? JSONDecoder().decode([Row].self, from: data)) ?? []
        }
        pages = defaults?.dictionary(forKey: key + ".pages") as? [String:Int] ?? [:]
        flags = defaults?.dictionary(forKey: key + ".flags") as? [String:Bool] ?? [:]
    }

    func saved(_ items: [Article]) -> [(Article, ReadingSpot?)] {
        var index = [String:Article]()
        for item in items { index[Self.digest(item.id)] = item }
        return rows.compactMap { row in index[row.key].map { ($0,row.spot) } }
    }
    func page(_ path: String) -> Int { pages[Self.digest(path)] ?? 0 }
    func marks(_ path: String) -> [LocalMark] {
        let name = key + ".annotations." + Self.digest(path)
        if let cached = memoryMarks[name] { return cached }
        guard let data = defaults?.data(forKey:name) else { return [] }
        return (try? JSONDecoder().decode([LocalMark].self,from:data)) ?? []
    }
    func annotated(_ path: String) -> Bool { flags["marked" + Self.digest(path)] == true }
    mutating func save(_ mark: LocalMark, path: String) throws {
        let name = key + ".annotations." + Self.digest(path)
        var existing = marks(path)
        if existing.isEmpty, defaults?.data(forKey:name) != nil { throw CocoaError(.fileReadCorruptFile) }
        if let i = existing.firstIndex(where: { $0.id == mark.id }) {
            existing[i].comment = mark.comment
        } else { existing.append(mark) }
        let bytes = try JSONEncoder().encode(existing)
        guard bytes.count <= 2 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        if let defaults { defaults.set(bytes,forKey:name) } else { memoryMarks[name] = existing }
        setFlag("marked",path,value:true)
    }
    func flag(_ name: String, _ id: String) -> Bool? { flags[name + Self.digest(id)] }
    mutating func setFlag(_ name: String, _ id: String, value: Bool) {
        flags[name + Self.digest(id)] = value
        defaults?.set(flags, forKey: key + ".flags")
    }
    mutating func savePage(_ path: String, _ page: Int) {
        pages[Self.digest(path)] = page
        defaults?.set(pages, forKey: key + ".pages")
    }
    mutating func record(_ id: String, _ spot: ReadingSpot) {
        let hashed = Self.digest(id)
        rows.removeAll { $0.key == hashed }
        rows.append(.init(key: hashed, spot: spot, date: Date().timeIntervalSince1970))
        flush()
    }
    private mutating func flush() {
        rows = Array(rows.suffix(300))
        if let data = try? JSONEncoder().encode(rows) { defaults?.set(data, forKey: key) }
    }

    struct ImportResult {
        var matched = 0, skipped = 0, pages = 0
        var summary: String { "已导入 \(matched) 条阅读记录、\(pages) 个 PDF 页码。跳过 \(skipped) 条未匹配或已有的记录。" }
    }

    // 老手机按稿件页签保存块号。老电脑的 JSONL 只有阅读时间，不推算百分比。
    mutating func restore(_ data: Data, in library: LocalLibrary) throws -> ImportResult {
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
        for article in library.articles {
            for (n,doc) in article.documents.enumerated() {
                index[doc.path] = (article,n)
                if let entry = article.legacyEntry {
                    let parent = (doc.path as NSString).deletingLastPathComponent
                    let folder = ["notes","speech","transcripts"].contains((parent as NSString).lastPathComponent)
                        ? (parent as NSString).deletingLastPathComponent : parent
                    episodes[folder + "/" + entry] = article
                }
            }
        }
        func keyFor(_ path: String) -> String {
            library.location.folder.lastPathComponent == "Spark" && path.hasPrefix("Spark/")
                ? String(path.dropFirst(6)) : path
        }
        var incoming = [String:Row]()
        let protected = Set(rows.filter { $0.spot != nil }.map(\.key))
        if let positions = try? JSONDecoder().decode(Positions.self, from: data) {
            for (n, doc) in positions.docs.enumerated() {
                guard let (item,i) = index[keyFor(doc.path)] else { result.skipped += 1; continue }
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
                incoming[key] = Row(key: key, spot: spot, date: Double(n))
            }
        } else {
            var parsed = false
            for line in data.split(separator: 10) {
                guard let ev = try? JSONDecoder().decode(Event.self, from: Data(line)),
                      (946684800...4102444800).contains(ev.at) else { result.skipped += 1; continue }
                parsed = true
                let found = ev.path.flatMap { index[keyFor($0)]?.0 }
                    ?? episodes[keyFor(ev.show ?? "") + "/" + (ev.entry ?? "")]
                guard let found else { result.skipped += 1; continue }
                let key = Self.digest(found.id)
                if protected.contains(key) { result.skipped += 1; continue }
                if (incoming[key]?.date ?? 0) < ev.at { incoming[key] = Row(key: key, spot: nil, date: ev.at) }
            }
            guard parsed else { throw CocoaError(.fileReadCorruptFile) }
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
