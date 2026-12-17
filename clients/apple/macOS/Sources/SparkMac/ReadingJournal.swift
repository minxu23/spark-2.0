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
    var preferences:UserDefaults? {defaults}
    private let defaults: UserDefaults?
    fileprivate let key: String
    private var rows: [Row] = []
    private var pages: [String: Int] = [:]
    private var flags: [String: Bool] = [:]
    private var aliases=[String:String]()
    mutating func syncAliases() {
        guard let data=defaults?.data(forKey:key+".bindings"),
              let bindings=try? JSONDecoder().decode([String:DocumentBinding].self,from:data) else {return}
        aliases=bindings.mapValues{String($0.id.dropFirst("local:".count))}
    }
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
        syncAliases()
    }

    private mutating func refreshSnapshot() {
        guard let defaults else {return}
        flags = defaults.dictionary(forKey:key+".flags") as? [String:Bool] ?? [:]
        pages = defaults.dictionary(forKey:key+".pages") as? [String:Int] ?? [:]
        rows = (try? JSONDecoder().decode([Row].self,from:defaults.data(forKey:key) ?? Data())) ?? []
    }
    func saved(_ items: [Article]) -> [(Article, ReadingSpot?)] {
        var index = [String:Article]()
        for item in items { index[Self.digest(item.id)] = item }
        return rows.compactMap { row in index[row.key].map { ($0,row.spot) } }
    }
    func page(_ path: String) -> Int { pages[Self.digest(path)] ?? 0 }
    func marks(_ path: String) -> [LocalMark] {
        let name = key + ".annotations." + Self.digest(aliases[path] ?? path)
        if let cached = memoryMarks[name] { return cached }
        guard let data = defaults?.data(forKey:name) else { return [] }
        return (try? JSONDecoder().decode([LocalMark].self,from:data)) ?? []
    }
    func annotated(_ path: String) -> Bool { flags["marked" + Self.digest(aliases[path] ?? path)] == true }
    mutating func save(_ mark: LocalMark, path: String) throws {
        let name = key + ".annotations." + Self.digest(aliases[path] ?? path)
        var existing = marks(path)
        if existing.isEmpty, defaults?.data(forKey:name) != nil { throw CocoaError(.fileReadCorruptFile) }
        if let i = existing.firstIndex(where: { $0.id == mark.id }) {
            existing[i].comment = mark.comment
        } else { existing.append(mark) }
        let bytes = try JSONEncoder().encode(existing)
        guard bytes.count <= 2 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        if let defaults { defaults.set(bytes,forKey:name) } else { memoryMarks[name] = existing }
        setFlag("marked",aliases[path] ?? path,value:true)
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
    mutating func record(_ id: String, _ spot: ReadingSpot) {
        refreshSnapshot()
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
        var ambiguous = Set<String>()
        for article in library.articles {
            for (n,doc) in article.documents.enumerated() {
                index[doc.path] = (article,n)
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
        func keyFor(_ path: String) -> String {
            library.location.folder.lastPathComponent == "Spark" && path.hasPrefix("Spark/")
                ? String(path.dropFirst(6)) : path
        }
        // Older logs predate the 播客/会议 folders. Keep the entire source-relative path.
        func matches<T>(_ path: String, in table: [String:T]) -> T? {
            let exact = keyFor(path)
            if let hit=table[exact] { return hit }
            let prefix=library.location.folder.lastPathComponent == "Spark" ? "" : "Spark/"
            let rel=path.hasPrefix("Spark/") ? String(path.dropFirst(6)) : path
            let pieces=rel.split(separator:"/",omittingEmptySubsequences:false)
            guard pieces.count>=2, !pieces.contains(where:{$0.isEmpty || $0.hasPrefix(".") || $0=="保险箱"}) else {return nil}
            var alternatives=[String]()
            if rel.hasPrefix("信息跟进/") {
                alternatives.append("信息/"+rel.dropFirst("信息跟进/".count))
            } else if !["播客","会议","信息","剪藏","论文","笔记","报告"].contains(String(pieces[0])) {
                alternatives=["播客/"+rel,"会议/"+rel]
            }
            let hits=([rel]+alternatives).compactMap { table[prefix+$0] }
            return hits.count==1 ? hits.first : nil
        }
        var incoming = [String:Row]()
        let protected = Set(rows.filter { $0.spot != nil }.map(\.key))
        if let positions = try? JSONDecoder().decode(Positions.self, from: data) {
            let counts = positions.docs.reduce(into:[String:Int]()) { values, doc in
                if let (item,part) = matches(doc.path,in:index) {values[item.documents[part].path,default:0] += 1}
            }
            for (n, doc) in positions.docs.enumerated() {
                guard let (item,i) = matches(doc.path,in:index), counts[item.documents[i].path] == 1 else { result.skipped += 1; continue }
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
                incoming[key] = Row(key: key, spot: spot, date: Double(n))
            }
        } else {
            var parsed = false
            for line in data.split(separator: 10) {
                guard let ev = try? JSONDecoder().decode(Event.self, from: Data(line)),
                      (946684800...4102444800).contains(ev.at) else { result.skipped += 1; continue }
                parsed = true
                let found = ev.path.flatMap { matches($0,in:index)?.0 }
                    ?? matches((ev.show ?? "") + "/" + (ev.entry ?? ""),in:episodes)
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

extension ReadingJournal {
    static func exportState(_ location:LibraryLocation,defaults:UserDefaults = .standard)throws ->Data {
        let key=ReadingJournal(location,defaults:nil).key
        let values=defaults.dictionaryRepresentation().filter { $0.key==key || $0.key.hasPrefix(key+".") }
        let data=Dictionary(uniqueKeysWithValues:values.map { (String($0.key.dropFirst(key.count)),$0.value) })
        return try PropertyListSerialization.data(fromPropertyList:data,format:.binary,options:0)
    }
    static func importState(_ data:Data,into location:LibraryLocation,defaults:UserDefaults = .standard)throws {
        let key=ReadingJournal(location,defaults:nil).key
        guard let values=try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else {throw LibraryIssue.changed}
        for (suffix,value) in values {
            guard defaults.object(forKey:key+suffix)==nil else {throw LibraryIssue.changed}
            switch suffix {
            case ".bindings": guard let data=value as? Data else {throw LibraryIssue.changed}; _=try JSONDecoder().decode([String:DocumentBinding].self,from:data)
            case ".flags": guard value is [String:Bool] else {throw LibraryIssue.changed}
            case ".pages": guard value is [String:Int] else {throw LibraryIssue.changed}
            case "":
                guard let bytes=value as? Data else {throw LibraryIssue.changed}
                _=try JSONDecoder().decode([Row].self,from:bytes)
            default:
                guard suffix.hasPrefix(".annotations."),let bytes=value as? Data else {throw LibraryIssue.changed}
                _=try JSONDecoder().decode([LocalMark].self,from:bytes)
            }
        }
        for (suffix,value) in values {defaults.set(value,forKey:key+suffix)}
    }
}

private struct DocumentBinding:Codable {
    let id:String
    let digest:String
    let title:String
    let inode:UInt64
}

extension LocalLibrary {
    // Associate state only after the legacy multi-file assembler has resolved paths.
    func bound(_ defaults:UserDefaults?,editedPath:String?=nil) -> Self {
        guard let defaults else {return self}
        let key=ReadingJournal(location,defaults:nil).key+".bindings"
        let old=(try? JSONDecoder().decode([String:DocumentBinding].self,from:defaults.data(forKey:key) ?? Data())) ?? [:]
        let byDigest=Dictionary(grouping:old.values,by:\.digest).mapValues {Set($0.map(\.id))}
        var updated=old
        var copy=self
        var assigned=Set<String>()
        var digests=[String:String]()
        for item in articles {
            guard let path=item.documents.first?.path,let r=records[path] else {continue}
            digests[path]=Data(r.digest).base64EncodedString()
        }
        let counts=Dictionary(grouping:digests.values,by:{$0})
        let unchanged=Set(old.compactMap { path,value in digests[path]==value.digest ? value.id:nil })
        for i in articles.indices {
            let item=articles[i]
            guard let path=item.documents.first?.path,let r=records[path],let digest=digests[path] else {continue}
            let title=LibraryWriter.hash(item.title)
            var id=old[path]?.id ?? item.id
            if old[path]?.digest != digest && path != editedPath {
                if let matches=byDigest[digest],matches.count==1,let candidate=matches.first,counts[digest]?.count==1 {
                    id=candidate
                } else if let previous=old[path], previous.title != title || previous.inode != r.inode && counts[previous.digest] != nil {
                    id=item.id+"#"+LibraryWriter.hash(digest)
                }
                if unchanged.contains(id) {id=item.id+"#"+LibraryWriter.hash(digest)}
            }
            while !assigned.insert(id).inserted {id += "#"}
            copy.articles[i].id=id
            updated[path]=DocumentBinding(id:id,digest:digest,title:title,inode:r.inode)
        }
        updated=updated.filter{digests[$0.key] != nil || !assigned.contains($0.value.id)}
        if let data=try? JSONEncoder().encode(updated) {defaults.set(data,forKey:key)}
        return copy
    }
}
