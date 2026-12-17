import Foundation
import Darwin

/// 旧版清单只关联本次已确认、已读取的文件。绝不按清单中的路径打开文件。
struct SparkLibraryFormat {
    let base: String
    private var aliases: [String: String] = [:]
    private var tags: [String: [String]] = [:]
    private var groups: [Group] = []
    private var remarks: [String:[String:Any]] = [:]
    private var sources: [String:[String:Any]] = [:]
    private(set) var warnings = 0

    private struct Group {
        var kind: String
        var source: String
        var title: String?
        var summary: String?
        var paths: [(String, String)]
        var entry: String?
        var metadata = ShelfMetadata()
    }

    init(preview: LibraryPreview, root: Int32) throws {
        base = preview.sparkPrefix ?? ""
        guard preview.sparkPrefix != nil else { return }
        if let side = json(root,base + ".remarks.json") {
            remarks = side["items"] as? [String:[String:Any]] ?? [:]
            sources = side["sources"] as? [String:[String:Any]] ?? [:]
        }
        if let index = json(root, base + ".tags.json"), index["version"] as? Int == 1 {
            aliases = index["aliases"] as? [String: String] ?? [:]
            tags = index["docs"] as? [String: [String]] ?? [:]
        }
        var directories = Set<String>()
        for file in preview.files where file.relative.hasPrefix(base) {
            let path = file.relative.dropFirst(base.count).split(separator: "/")
            guard let top = path.first, path.count > 1 else { continue }
            if path.count >= 3, ["notes","speech","transcripts"].contains(path[path.count-2]) {
                directories.insert(path.dropLast(2).joined(separator:"/"))
            }
            if top == "信息跟进", path.count > 2 {
                directories.insert("信息跟进/" + path[1])
            } else if !["剪藏","论文","笔记","output"].contains(top) {
                directories.insert(String(top))
            }
        }
        for directory in directories.sorted() {
            try Task.checkCancellation()
            let prefix = base + directory + "/"
            guard let manifest = json(root, prefix + ".manifest.json"),
                  let entries = manifest["entries"] as? [String: Any] else { continue }
            let track = directory.hasPrefix("信息跟进/")
            let kind = track ? "信息" : manifest["content_type"] as? String == "series" ? "播客" : "会议"
            if !track {
                groups.append(Group(kind: kind, source: directory, paths: [(prefix + directory + ".md", "总览")]))
            }
            for key in entries.keys.sorted() {
                guard let row = entries[key] as? [String: Any], row["ok"] as? Bool == true else { continue }
                let title = (row["entry"] as? [String: Any])?["title"] as? String
                let summary = (row["summary"] as? [String: Any])?["tldr"] as? String
                let fields = [("note_relative_path","小结"), ("speech_relative_path","整理稿"),
                              ("relative_path",track ? "原文" : "文字记录")]
                var paths: [(String, String)] = []
                for (field, label) in fields {
                    guard let path = row[field] as? String, !path.isEmpty else { continue }
                    paths.append((prefix + path, label))
                }
                if !paths.isEmpty {
                    let entry = row["entry"] as? [String:Any] ?? [:]
                    var metadata = ShelfMetadata(entry.compactMapValues { $0 as? String })
                    if metadata.feedID.isEmpty {metadata.feedID=entry["id"] as? String ?? ""}
                    metadata.supplement(ShelfMetadata(row.compactMapValues { $0 as? String }))
                    metadata.supplement(ShelfMetadata(manifest.compactMapValues { $0 as? String }))
                    groups.append(Group(kind: kind, source: (directory as NSString).lastPathComponent,
                                        title: title, summary: summary, paths: paths, entry: key,metadata:metadata))
                }
            }
        }
    }

    private mutating func json(_ root: Int32, _ name: String) -> [String: Any]? {
        let fd = openat(root, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno != ENOENT { warnings += 1 }
            return nil
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let limit = 32 * 1024 * 1024
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count <= limit,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            warnings += 1
            return nil
        }
        return object
    }

    func assemble(_ input: [Article]) -> [Article] {
        var byPath = [String: Article]()
        for var note in input {
            let path = String(note.id.dropFirst("local:".count))
            let key = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            let raw = note.tags + (tags[key] ?? [])
            var names = Set<String>()
            var synonyms = Set<String>()
            for tag in raw {
                var name = tag
                var visited = Set<String>()
                while let canonical = aliases[name], visited.insert(name).inserted { name = canonical }
                synonyms.formUnion(visited)
                names.insert(name)
            }
            note.tags = names.sorted()
            note.tagAliases = synonyms.subtracting(names).sorted()
            byPath[path] = note
        }
        var result: [Article] = []
        // 没有清单时只匹配同一来源、同日期或会议场次、同名且角色唯一的文稿。
        let roles = ["notes":"小结","speech":"整理稿","transcripts":"文字记录"]
        let claimed = Set(groups.flatMap { $0.paths.map(\.0) })
        var versions: [String:[(String,String)]] = [:]
        for path in byPath.keys where !claimed.contains(path) {
            let bits = path.components(separatedBy:"/")
            guard bits.count >= 3, let role = roles[bits[bits.count-2]],
                  let file = bits.last, let match = file.firstMatch(of: /^(\d{8}|\d{3})[ _]+(.+)\.md$/),
                  match.1.count == 8 || bits.contains("会议") else { continue }
            let key = (Array(bits.dropLast(2)) + [String(match.1)+"_"+String(match.2)]).joined(separator:"/")
            versions[key,default:[]].append((path,role))
        }
        var fallback: [Group] = []
        for paths in versions.values where paths.count > 1 && Set(paths.map(\.1)).count == paths.count {
            let order = ["小结","整理稿","文字记录"]
            let sorted = paths.sorted { order.firstIndex(of:$0.1)! < order.firstIndex(of:$1.1)! }
            let bits = sorted[0].0.components(separatedBy:"/")
            let kind = bits.contains("会议") ? "会议" : "播客"
            // Require explicit companion references as well as filename agreement.
            guard sorted.contains(where: { origin, _ in
                guard let raw = byPath[origin]?.originals[origin] else {return false}
                return sorted.allSatisfy { path, _ in
                    if path == origin { return true }
                    let parent = (path as NSString).deletingLastPathComponent
                    let folder = (parent as NSString).lastPathComponent
                    let name = (path as NSString).lastPathComponent
                    let short = name.replacing(/^(\d{8}|\d{3})[ _]+/, with:"")
                    let candidates = byPath[parent + "/" + short] == nil ? [name, short] : [name]
                    return candidates.contains {
                        let target = "../" + folder + "/" + $0
                        return raw.contains("](<" + target + ">)") || raw.contains("](" + target + ")")
                    }
                }
            }) else { continue }
            fallback.append(Group(kind:kind,source:bits[bits.count-3],paths:sorted))
        }
        for group in groups + fallback {
            let parts = group.paths.compactMap { path, label in byPath.removeValue(forKey: path).map { (label, $0) } }
            guard let first = parts.first?.1 else { continue }
            let title = group.title.flatMap { $0.isEmpty ? nil : $0 } ?? first.title
            var sections = [String]()
            var jumps = [Article.Part]()
            for (label, part) in parts {
                if parts.count > 1 {
                    jumps.append(.init(label: label, index: sections.count))
                    sections.append("## " + label)
                }
                sections += part.sections
            }
            let docs = parts.map { $0.1 }
            var item = Article(id: first.id, kind: group.kind, source: group.source, title: title,
                               summary: Article.shelfSummary([group.summary ?? ""] + docs.map(\.summary), title: title), sections: sections,
                               modified: first.modified ?? docs.compactMap(\.modified).max())
            for doc in docs { item.meta.supplement(doc.meta) }
            item.meta.supplement(group.metadata)
            if let date = item.meta.published { item.modified = date }
            item.parts = jumps
            item.legacyEntry = group.entry
            item.remark = docs.first { !$0.remark.isEmpty }?.remark ?? ""
            let folder = group.kind == "信息" ? "信息跟进/" + group.source : group.source
            if let key = group.entry, let row = remarks[key],
               (row["folder"] as? String ?? folder) == folder, let text = row["note"] as? String {
                item.remark = text
            } else if group.entry == nil, let text = sources[folder]?["note"] as? String {
                item.remark = text
            }
            item.documents = parts.flatMap { label, part in
                part.documents.map { original in
                    var doc = original
                    doc.label = parts.count > 1 ? label : ""
                    doc.tab = ["小结":"note", "整理稿":"speech", "文字记录":"transcript", "原文":"article"][label] ?? "doc"
                    return doc
                }
            }
            item.hasNotes = docs.contains(where: \.hasNotes)
            for (index,doc) in docs.enumerated() {
                item.originals.merge(doc.originals) { first,_ in first }
                for var entry in doc.excerpts {
                    entry.part = index
                    item.excerpts.append(entry)
                }
            }
            item.tags = Set(docs.flatMap(\.tags)).sorted()
            item.tagAliases = Set(docs.flatMap(\.tagAliases)).sorted()
            item.wasStarred = docs.contains(where: \.wasStarred)
            item.wasLater = docs.contains(where: \.wasLater)
            result.append(item)
        }
        result += byPath.values
        return result.sorted {
            if $0.modified == $1.modified { return $0.id < $1.id }
            return ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast)
        }
    }
}
