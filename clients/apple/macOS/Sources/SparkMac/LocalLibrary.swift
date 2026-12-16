import Foundation
import Darwin

/// 只记住用户确认的位置和目录身份。原文和索引只在本次进程中使用。
struct LibraryLocation: Codable, Equatable, Sendable {
    let folder: URL
    let inode: UInt64
    let volume: String?

    init(_ url: URL) throws {
        guard url.isFileURL else { throw LibraryIssue.unavailable }
        // macOS 的 /var 和 /tmp 指向 /private。保存实际目录，重新打开时按同一路径核实身份。
        guard let canonical = realpath(url.path, nil) else { throw LibraryIssue.unavailable }
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        guard !root.pathComponents.contains(where: LocalLibrary.excluded) else { throw LibraryIssue.protected }
        var st = stat()
        guard lstat(root.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              access(root.path, R_OK | X_OK) == 0 else { throw LibraryIssue.unavailable }
        let info = try root.resourceValues(forKeys: [.volumeUUIDStringKey, .isPackageKey])
        guard info.isPackage != true else { throw LibraryIssue.protected }
        folder = root
        inode = UInt64(st.st_ino)
        volume = info.volumeUUIDString
    }
}

enum LibraryIssue: LocalizedError {
    case unavailable, protected, changed, noReadableFiles
    var errorDescription: String? {
        switch self {
        case .unavailable: "文件夹不可用。请检查磁盘连接和读取权限，或重新选择文件夹。"
        case .protected: "请选择普通资料文件夹。隐藏目录、保险箱和废纸篓不参与索引。"
        case .changed: "这个位置的文件夹已被替换。请重新选择并确认。"
        case .noReadableFiles: "没有可读取的 Markdown。请检查访问权限、文件大小或 UTF-8 编码。"
        }
    }
}

struct LibraryPreview: Sendable {
    let location: LibraryLocation
    struct Entry: Sendable {
        let relative: String
        let date: Date
        let inode: UInt64
    }
    var sparkPrefix: String?
    var files: [Entry] = []
    var attachments = 0
    var assets: [String: UInt64] = [:]
    var skipped = 0
}

struct LocalLibrary: Sendable {
    let generation = UUID()
    let location: LibraryLocation
    let articles: [Article]
    let skipped: Int
    var prefix = ""
    var assets: [String: UInt64] = [:]
    static let perFile = 8 * 1024 * 1024
    static let total = 256 * 1024 * 1024

    func matching(_ query: String) async throws -> [Article] {
        try await Task.sleep(for: .milliseconds(120))
        return try articles.filter {
            try Task.checkCancellation()
            return $0.matches(query)
        }
    }

    static func excluded(_ name: String) -> Bool {
        name.hasPrefix(".") || ["保险箱", "废纸篓", "回收站"].contains(name)
    }

    /// 第一阶段只遍历元数据，不读取笔记和附件正文。
    static func scan(_ location: LibraryLocation) async throws -> LibraryPreview {
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        var result = LibraryPreview(location: location)
        let root = location.folder
        let spark = root.appendingPathComponent("Spark", isDirectory: true)
        var st = stat()
        if lstat(spark.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR {
            result.sparkPrefix = "Spark/"
        } else if root.lastPathComponent == "Spark" || FileManager.default.fileExists(atPath: root.appendingPathComponent(".tags.json").path) {
            result.sparkPrefix = ""
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
            .isAliasFileKey, .isPackageKey, .isHiddenKey, .contentModificationDateKey, .fileSizeKey]
        var errors = 0
        guard let paths = FileManager.default.enumerator(at: location.folder, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, _ in
                errors += 1
                return url.path != location.folder.path
            }) else { throw LibraryIssue.unavailable }
        let rootCount = location.folder.pathComponents.count
        while let file = paths.nextObject() as? URL {
            try Task.checkCancellation()
            let relative = file.pathComponents.dropFirst(rootCount)
            if result.sparkPrefix == "Spark/", let top = relative.first, top != "Spark" && top != "output" {
                if file.hasDirectoryPath { paths.skipDescendants() }
                continue
            }
            guard !excluded(file.lastPathComponent), let info = try? file.resourceValues(forKeys: keys),
                  info.isSymbolicLink != true, info.isAliasFile != true, info.isPackage != true,
                  info.isHidden != true else {
                if file.hasDirectoryPath { paths.skipDescendants() }
                result.skipped += 1
                continue
            }
            guard info.isRegularFile == true else { continue }
            guard ["md", "markdown"].contains(file.pathExtension.lowercased()) else {
                result.attachments += 1
                var fileStat = stat()
                if LibraryAsset.types[file.pathExtension.lowercased()] != nil,
                   !relative.contains(where: excluded), lstat(file.path, &fileStat) == 0,
                   fileStat.st_mode & S_IFMT == S_IFREG {
                    result.assets[relative.joined(separator: "/")] = UInt64(fileStat.st_ino)
                }
                continue
            }
            if let prefix = result.sparkPrefix, ["剪藏/索引.md","论文/索引.md"].contains(String(relative.joined(separator: "/").dropFirst(prefix.count))) { continue }
            var st = stat()
            guard !relative.contains(where: excluded), (info.fileSize ?? 0) <= perFile,
                  lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
                result.skipped += 1
                continue
            }
            result.files.append(.init(relative: relative.joined(separator: "/"),
                                      date: info.contentModificationDate ?? .distantPast, inode: UInt64(st.st_ino)))
        }
        if errors > 0 && result.files.isEmpty { throw LibraryIssue.unavailable }
        result.skipped += errors
        result.files.sort { $0.date == $1.date ? $0.relative < $1.relative : $0.date > $1.date }
        return result
    }

    static func load(_ preview: LibraryPreview) async throws -> LocalLibrary {
        let location = preview.location
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        let fd = open(location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, UInt64(st.st_ino) == location.inode else { throw LibraryIssue.changed }
        let format = try SparkLibraryFormat(preview: preview, root: fd)
        var articles: [Article] = []
        var available = total
        for entry in preview.files {
            try Task.checkCancellation()
            if let article = autoreleasepool(invoking: { read(entry, root: fd, available: &available) }) {
                articles.append(article)
            }
        }
        if !preview.files.isEmpty && articles.isEmpty { throw LibraryIssue.noReadableFiles }
        let items = preview.sparkPrefix == nil ? articles : format.assemble(articles)
        return LocalLibrary(location: location, articles: items,
                            skipped: preview.skipped + preview.files.count - articles.count + format.warnings,
                            prefix: preview.sparkPrefix ?? "", assets: preview.assets)
    }

    private static func read(_ entry: LibraryPreview.Entry, root: Int32, available: inout Int) -> Article? {
        // 确认期间可能发生替换。按目录句柄打开，拒绝路径中任何一层的新符号链接。
        let fd = openat(root, entry.relative, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        let limit = min(available, perFile)
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, UInt64(st.st_ino) == entry.inode,
              st.st_size <= limit else { return nil }
        do {
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit, !data.contains(0), let text = String(data: data, encoding: .utf8) else { return nil }
            available -= data.count
            return Article.local(entry, text: text)
        } catch { return nil }
    }
}

extension Article {
    static func localHeading(_ line: String) -> (level: Int, title: String)? {
        let hashes = line.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count), line.dropFirst(hashes.count).first == " ",
              !line.contains("\n") else { return nil }
        return (hashes.count, String(line.dropFirst(hashes.count + 1)))
    }

    private static func localSections(_ body: String) -> [String] {
        var result = [String]()
        var lines = [String]()
        var fence: String?
        func flush() {
            if !lines.isEmpty {
                result.append(lines.joined(separator: "\n"))
                lines.removeAll(keepingCapacity: true)
            }
        }
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if let marker = fence {
                lines.append(line)
                if line.hasPrefix(marker) { fence = nil; flush() }
            } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                fence = String(line.prefix(3))
                lines.append(line)
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else if localHeading(line) != nil {
                flush()
                result.append(line)
            } else {
                lines.append(line)
            }
        }
        flush()
        return result
    }

    static func local(_ entry: LibraryPreview.Entry, text: String) -> Article {
        let path = entry.relative as NSString
        let folder = path.deletingLastPathComponent
        let fileTitle = (path.lastPathComponent as NSString).deletingPathExtension
        var body = text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            .replacingOccurrences(of: "\r\n", with: "\n")
        var meta = [String:String]()
        if body.hasPrefix("---\n"), let end = body.dropFirst(3).range(of: "\n---\n") {
            for line in body[..<end.lowerBound].split(separator: "\n") {
                let pair = line.split(separator: ":", maxSplits: 1)
                if pair.count == 2 {
                    meta[String(pair[0])] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                }
            }
            body = String(body[end.upperBound...])
        }
        body = body.trimmingCharacters(in: .newlines)
        let first = body.prefix(while: { $0 != "\n" })
        let heading = first.hasPrefix("# ") ? String(first.dropFirst(2)).trimmingCharacters(in: .whitespaces) : ""
        let title = [meta["title"] ?? "", heading, fileTitle].first { !$0.isEmpty } ?? fileTitle
        if !heading.isEmpty && heading == title { body = String(body.dropFirst(first.count)) }
        let sections = localSections(body)
        var category = ([meta["kind"], meta["type"], meta["category"]].compactMap { $0 } + folder.components(separatedBy: "/"))
            .first { categories.dropFirst().contains($0) } ?? "随手记"
        let segments = folder.components(separatedBy: "/")
        if segments.first == "output" { category = "报告" }
        if segments.contains("信息跟进") { category = segments.last == "简报" ? "简报" : "信息" }
        if segments.last == "笔记" { category = "随手记" }
        let summary = shelfSummary([meta["tldr"] ?? ""] + sections, title: title)
        let source = meta["source"].flatMap { $0.isEmpty ? nil : $0 } ?? (folder.isEmpty ? "本机" : folder)
        var note = Article(id: "local:" + entry.relative, kind: category, source: source,
                       title: title, summary: summary, sections: sections, modified: contentDate(meta, fileTitle) ?? entry.date)
        note.meta = ShelfMetadata(meta)
        note.meta.collected = note.meta.collected ?? entry.date
        if category == "播客" {
            for match in body.prefix(100000).matches(of: /\]\(<?([^()<>\n]+?\.(?:mp3|m4a|wav|aac|flac|mp4|mov|jpg|jpeg|png|webp))>?(?:#[^)]*)?\)/.ignoresCase()) {
                let path = String(match.1)
                if path.contains(":") { continue }
                let ext = (path as NSString).pathExtension.lowercased()
                if LibraryAsset.types[ext]?.hasPrefix("image/") == true {
                    if note.meta.cover.isEmpty { note.meta.cover = path }
                } else if note.meta.audio.isEmpty { note.meta.audio = path }
            }
        }
        if let tags = meta["tags"], let values = try? JSONDecoder().decode([String].self, from: Data(tags.utf8)) {
            note.tags = values
        }
        note.wasStarred = meta["starred"] == "true"
        if !body.prefix(2000).contains("- 备注：") { note.remark = meta["note"] ?? "" }
        var pdf = meta["pdf"]
        if let path = pdf, path.hasPrefix("Spark/论文/attachments/"), segments.last == "论文" {
            pdf = String(path.dropFirst("Spark/论文/".count))
        }
        note.documents = [.init(path: entry.relative, markdown: body, pdf: pdf, video: meta["video_file"])]
        note.originals[entry.relative] = text
        note.excerpts = ReviewExtract.parse(body)
        note.hasNotes = !note.excerpts.isEmpty
        note.wasLater = meta["later"].map { !$0.isEmpty && $0 != "false" } ?? false
        return note
    }
}

extension Article {
    static func contentDate(_ meta: [String:String], _ filename: String) -> Date? {
        let values = ["published_at","published","date","clipped_at","created_at"].compactMap { meta[$0] } + [filename]
        for value in values {
            if let full = try? Date(value, strategy: .iso8601) { return full }
            guard let match = value.firstMatch(of: /^(\d{4})[-.]?(\d{2})[-.]?(\d{2})(?!\d)/),
                  let y = Int(match.1), let m = Int(match.2), let d = Int(match.3) else { continue }
            let components = DateComponents(year:y,month:m,day:d)
            let calendar = Calendar(identifier:.gregorian)
            if components.isValidDate(in:calendar) { return calendar.date(from:components) }
        }
        return nil
    }

    static func shelfSummary(_ parts:[String], title:String) -> String {
        for part in parts.prefix(30) {
            for line in part.prefix(4096).split(separator:"\n") {
                var text = line.trimmingCharacters(in:.whitespaces)
                if text.hasPrefix("#") || text.hasPrefix("> 来源") || text.hasPrefix("- 发布时间") || text.hasPrefix("生成时间：") { continue }
                text = text.replacing(/!?\[[^\]]*\]\((?:<[^>]+>|[^)]*)\)/) { match in
                    let label = String(match.0.dropFirst().prefix { $0 != "]" })
                    if match.0.hasPrefix("!") || ["整理稿","完整文字记录","原链接","小结","文字记录"].contains(label)
                        || label.wholeMatch(of:/\d+(:\d+)+/) != nil { return "" }
                    return label
                }.replacing(/\*\*|__|\x60|https?:\/\/\S+/,with:"")
                .trimmingCharacters(in:CharacterSet(charactersIn:" \t>·-*|"))
                if text.isEmpty || text == title || ["核心结论","摘要","原文","要点","全文"].contains(text) { continue }
                return String(text.prefix(140))
            }
        }
        return ""
    }
}
