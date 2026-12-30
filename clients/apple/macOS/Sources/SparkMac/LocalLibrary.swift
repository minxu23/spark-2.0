import CryptoKit
import Foundation
import Darwin

/// 只记住用户确认的位置和目录身份。资料库身份按目录与卷共同验证。
struct LibraryLocation: Codable, Equatable, Sendable {
    let folder: URL
    let inode: UInt64
    let volume: String?
    private let birthStamp: String?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        folder = try values.decode(URL.self, forKey: .folder)
        inode = try values.decode(UInt64.self, forKey: .inode)
        volume = try values.decodeIfPresent(String.self, forKey: .volume)
        if values.contains(.birthStamp) {
            birthStamp = try values.decodeIfPresent(String.self, forKey: .birthStamp)
        } else if let current = try? Self(folder), current.folder == folder,
                  current.inode == inode, current.volume == volume {
            birthStamp = current.birthStamp
        } else {
            birthStamp = nil
        }
    }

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
        let birth = st.st_birthtimespec
        birthStamp = birth.tv_sec > 0 ? "\(birth.tv_sec)|\(birth.tv_nsec)" : nil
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
        var size = 0
        var changeSeconds: Int = 0
        var changeNanos: Int = 0
    }
    var sparkPrefix: String?
    var files: [Entry] = []
    var attachments = 0
    var assets: [String: UInt64] = [:]
    /// Files of the research projects. They are backed up and exported but never shown as articles.
    var projects: [String: UInt64] = [:]
    var skipped = 0

    /// Changes when an article, a picture or an attachment is added, removed or written.
    var stamp: Int {
        var hasher = Hasher()
        for file in files {
            hasher.combine(file.relative)
            hasher.combine(file.date)
            hasher.combine(file.inode)
            hasher.combine(file.size)
            hasher.combine(file.changeSeconds)
            hasher.combine(file.changeNanos)
        }
        hasher.combine(assets)
        return hasher.finalize()
    }
}

extension LibraryLocation {
    // Reading state follows a directory rename. Other caches and service credentials stay path-scoped.
    var readingStorageID: String {
        guard let volume, !volume.isEmpty, let birthStamp else { return storageID }
        return "directory|\(volume)|\(inode)|\(birthStamp)"
    }

    var storageID:String {"\(volume ?? "")|\(inode)|\(folder.path)"}
}

struct LocalLibrary: Sendable {
    let generation = UUID()
    let location: LibraryLocation
    var articles: [Article]
    let skipped: Int
    var prefix = ""
    var assets: [String: UInt64] = [:]
    var index:TextIndex?
    var reused=0
    var records = [String:LibraryIndex.Record]()
    /// `LibraryPreview.stamp` of the listing this was read from.
    var stamp = 0
    static let perFile = 8 * 1024 * 1024
    static let total = 256 * 1024 * 1024

    func matching(_ query: String) async throws -> [Article] {
        try await Task.sleep(for: .milliseconds(120))
        let ids=index?.candidates(query)
        return try articles.enumerated().compactMap { i, article in
            try Task.checkCancellation()
            return (ids?.contains(i) ?? true) && article.matches(query) ? article:nil
        }
    }

    static func excluded(_ name: String) -> Bool {
        name.hasPrefix(".") || ["保险箱", "废纸篓", "回收站"].contains(name)
    }

    /// 第一阶段只遍历元数据，不读取笔记和附件正文。
    static func scan(_ location: LibraryLocation, includingSiblingNotes: Bool = false) async throws -> LibraryPreview {
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        var result = LibraryPreview(location: location)
        let root = location.folder
        let spark = root.appendingPathComponent("Spark", isDirectory: true)
        var st = stat()
        if lstat(spark.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR {
            result.sparkPrefix = "Spark/"
        } else if root.lastPathComponent == "Spark" || FileManager.default.fileExists(atPath: root.appendingPathComponent(".tags.json").path) ||
                    ["播客","会议","信息","信息跟进","剪藏","论文","笔记","报告"].filter({ name in
                        var info = stat()
                        return lstat(root.appendingPathComponent(name).path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
                    }).count >= 2 {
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
            if !includingSiblingNotes, result.sparkPrefix == "Spark/", let top = relative.first, top != "Spark" && top != "output" {
                if file.hasDirectoryPath { paths.skipDescendants() }
                continue
            }
            if excluded(file.lastPathComponent) {
                if file.hasDirectoryPath { paths.skipDescendants() }
                continue
            }
            guard let info = try? file.resourceValues(forKeys: keys),
                  info.isSymbolicLink != true, info.isAliasFile != true, info.isPackage != true,
                  info.isHidden != true else {
                if file.hasDirectoryPath { paths.skipDescendants() }
                result.skipped += 1
                continue
            }
            guard info.isRegularFile == true else { continue }
            guard ["md", "markdown"].contains(file.pathExtension.lowercased()) else {
                var fileStat = stat()
                let path = relative.joined(separator: "/")
                if InvestmentFiles.owns(path, prefix: result.sparkPrefix ?? "") {
                    if lstat(file.path, &fileStat) == 0, fileStat.st_mode & S_IFMT == S_IFREG {
                        result.projects[path] = UInt64(fileStat.st_ino)
                    } else { result.skipped += 1 }
                    continue
                }
                result.attachments += 1
                if LibraryAsset.types[file.pathExtension.lowercased()] != nil,
                   TranscriptEvidence.permitted(relative.joined(separator: "/")),
                   !relative.contains(where: excluded), lstat(file.path, &fileStat) == 0,
                   fileStat.st_mode & S_IFMT == S_IFREG {
                    result.assets[relative.joined(separator: "/")] = UInt64(fileStat.st_ino)
                }
                continue
            }
            if let prefix = result.sparkPrefix, relative.joined(separator: "/").hasPrefix(prefix), ["剪藏/索引.md","论文/索引.md"].contains(String(relative.joined(separator: "/").dropFirst(prefix.count))) { continue }
            var st = stat()
            guard !relative.contains(where: excluded), (info.fileSize ?? 0) <= perFile,
                  lstat(file.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
                result.skipped += 1
                continue
            }
            result.files.append(.init(relative: relative.joined(separator: "/"),
                                      date: info.contentModificationDate ?? .distantPast, inode: UInt64(st.st_ino), size: Int(st.st_size),
                                      changeSeconds: st.st_ctimespec.tv_sec, changeNanos: st.st_ctimespec.tv_nsec))
        }
        if errors > 0 && result.files.isEmpty { throw LibraryIssue.unavailable }
        result.skipped += errors
        result.files.sort { $0.date == $1.date ? $0.relative < $1.relative : $0.date > $1.date }
        return result
    }

    /// Reads every file again and checks it. Files are read side by side, because one after another took ten seconds and more
    /// with 5400 articles. Without `indexing` the search index is left out and `Workspace` makes it afterwards.
    /// With `zeros`, texts that hold null characters are read without them. Only to copy: an edit needs the text as it lies in the file.
    static func load(_ preview: LibraryPreview, replacing old:LocalLibrary? = nil, indexing: Bool = true, zeros: Bool = false) async throws -> LocalLibrary {
        let location = preview.location
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        let fd = open(location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, UInt64(st.st_ino) == location.inode else { throw LibraryIssue.changed }
        let format = try SparkLibraryFormat(preview: preview, root: fd)
        var articles: [Article] = []
        let prior = old?.location == location ? old : nil
        let previous = prior?.records ?? [:]
        var cache=[String:LibraryIndex.Record]()
        var reused=0
        var available = total
        let files = preview.files, lanes = min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 16)
        var next = 0
        while next < files.count {
            // Few enough bytes at a time that a folder of huge files does not fill the memory before the limit is counted.
            let lower = next
            var bytes = 0
            repeat { bytes += files[next].size; next += 1 } while next < files.count && next - lower < 512 && bytes < 4 * perFile
            let upper = next, limit = min(available, perFile)
            let read = try await withThrowingTaskGroup(of: [(Int, Reading)].self) { group in
                for lane in 0..<lanes {
                    group.addTask {
                        var result = [(Int, Reading)]()
                        for i in stride(from: lower + lane, to: upper, by: lanes) {
                            try Task.checkCancellation()
                            let entry = files[i]
                            if let item = autoreleasepool(invoking: { read(entry, root: fd, limit: limit, zeros: zeros, previous: previous[entry.relative]) }) {
                                result.append((i, item))
                            }
                        }
                        return result
                    }
                }
                return try await group.reduce(into: [Int: Reading]()) { all, part in for (i, item) in part { all[i] = item } }
            }
            // The limit for the whole library counts in the order of the files, newest first.
            for i in lower..<upper {
                guard let item = read[i], item.size <= available else { continue }
                available -= item.size
                if item.reused { reused += 1 }
                cache[files[i].relative] = item.record
                articles.append(item.record.article)
            }
        }
        if !preview.files.isEmpty && articles.isEmpty { throw LibraryIssue.noReadableFiles }
        let items = attachTranscripts(preview.sparkPrefix == nil ? articles : format.assemble(articles),prefix:preview.sparkPrefix ?? "",preview:preview)
        let index = indexing ? try TextIndex(items, previous: prior?.index) : nil
        try Task.checkCancellation()
        return LocalLibrary(location: location, articles: items,
                            skipped: preview.skipped + preview.files.count - articles.count + format.warnings,
                            prefix: preview.sparkPrefix ?? "", assets: preview.assets,index:index,reused:reused,records:cache,
                            stamp: preview.stamp)
    }

    private struct Reading: Sendable {
        let record: LibraryIndex.Record
        let size: Int
        let reused: Bool
    }

    private static func read(_ entry: LibraryPreview.Entry, root: Int32, limit: Int, zeros: Bool = false, previous: LibraryIndex.Record?, researchOnly: Bool = false) -> Reading? {
        // 确认期间可能发生替换。按目录句柄打开，拒绝路径中任何一层的新符号链接。
        let fd = openat(root, entry.relative, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, UInt64(st.st_ino) == entry.inode,
              st.st_size <= limit, let data = try? handle.read(upToCount: limit + 1) ?? Data(), data.count <= limit,
              !researchOnly || data.count == st.st_size else { return nil }
        let hasNull = data.withUnsafeBytes { bytes in bytes.baseAddress.map { memchr($0, 0, bytes.count) != nil } ?? false }
        guard !hasNull || (researchOnly ? ResearchPaper.isPaperPath(entry.relative) : zeros),
              let text = String(data: hasNull && !researchOnly ? data.filter { $0 != 0 } : data, encoding: .utf8) else { return nil }
        let digest=SHA256.hash(data:data)
        if hasNull && researchOnly {
            guard let paper = ResearchPaper.recover(entry, text: text) else { return nil }
            return Reading(record: .init(inode: entry.inode, digest: digest, date: entry.date, article: paper),
                           size: data.count, reused: false)
        }
        let kept = previous.flatMap { $0.date == entry.date && $0.digest == digest ? $0.article : nil }
        return Reading(record: .init(inode: entry.inode, digest: digest, date: entry.date, article: kept ?? Article.local(entry, text: text)),
                       size: data.count, reused: kept != nil)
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
            } else if line.unicodeScalars.allSatisfy(CharacterSet.whitespaces.contains) {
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
        if body.utf8.contains(13) { body = body.replacingOccurrences(of: "\r\n", with: "\n") }
        var meta = [String:String]()
        if body.hasPrefix("---\n"), let end = body.dropFirst(3).range(of: "\n---\n") {
            for line in body[..<end.lowerBound].split(separator: "\n") {
                let pair = line.split(separator: ":", maxSplits: 1)
                if pair.count == 2 {
                    // Legacy migration preserves the original front matter byte for byte.
                    let raw = pair[1].trimmingCharacters(in: .whitespaces)
                    let value: String
                    if pair[0] != "title" {
                        value = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                    } else if raw.count >= 2, raw.first == "'", raw.last == "'" {
                        value = raw.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
                    } else if raw.first == "\"", let decoded = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) {
                        value = decoded
                    } else {
                        value = raw
                    }
                    meta[String(pair[0])] = value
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
        let explicit = [meta["kind"], meta["type"], meta["category"]].compactMap { $0 }
            .first { categories.dropFirst().contains($0) }
        var segments = folder.components(separatedBy: "/")
        if segments.first == "Spark" { segments.removeFirst() }
        let inferred: String
        switch segments.first {
        case "output": inferred = "报告"
        case "信息跟进": inferred = segments.dropFirst().first == "简报" ? "简报" : "信息"
        case "报告": inferred = segments.dropFirst().first == "简报" ? "简报" : "报告"
        case "笔记": inferred = "随手记"
        default: inferred = segments.first { categories.dropFirst().contains($0) } ?? "随手记"
        }
        let category = explicit ?? inferred
        let summary = shelfSummary([meta["tldr"] ?? ""] + sections, title: title)
        let source = meta["source"].flatMap { $0.isEmpty ? nil : $0 } ?? (category == "简报" ? "Spark 简报" : folder.isEmpty ? "本机" : folder)
        var note = Article(id: "local:" + entry.relative, kind: category, source: source,
                       title: title, summary: summary, sections: sections, modified: contentDate(meta, fileTitle) ?? entry.date)
        note.sparkID = MarkdownIdentity(text).id
        note.meta = ShelfMetadata(meta)
        if category == "播客" {
            if note.meta.subject.isEmpty, let raw=meta["话题"], let topics=try? JSONDecoder().decode([String].self,from:Data(raw.utf8)) {
                note.meta.subject=topics.first ?? ""
            }
            for match in body.prefix(100000).matches(of: mediaLink) {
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
            if value.utf8.count > 10, let full = try? Date(value, strategy: .iso8601) { return full }
            guard let (y, m, d) = leadingDay(value) else { continue }
            let components = DateComponents(year:y,month:m,day:d)
            let calendar = Calendar(identifier:.gregorian)
            if components.isValidDate(in:calendar) { return calendar.date(from:components) }
        }
        return nil
    }

    /// Year, month and day at the start, as 2026-01-31, 2026.01.31 or 20260131, with no further digit. Written out, because
    /// this runs tens of thousands of times when a library opens and a pattern took a quarter of the time.
    static func leadingDay(_ value: String) -> (Int, Int, Int)? {
        var bytes = value.utf8.makeIterator()
        var next = bytes.next()
        func isDigit(_ byte: UInt8?) -> Bool { byte.map { (48...57).contains($0) } ?? false }
        func number(_ length: Int) -> Int? {
            var result = 0
            for _ in 0..<length {
                guard let byte = next, isDigit(byte) else { return nil }
                result = result * 10 + Int(byte - 48)
                next = bytes.next()
            }
            return result
        }
        func separator() { if next == 45 || next == 46 { next = bytes.next() } }
        guard let year = number(4) else { return nil }
        separator()
        guard let month = number(2) else { return nil }
        separator()
        guard let day = number(2), !isDigit(next) else { return nil }
        return (year, month, day)
    }

    // A pattern written in place is compiled again on every use. These hold no state, so threads may share them.
    private nonisolated(unsafe) static let mediaLink = /\]\(<?([^()<>\n]+?\.(?:mp3|mpeg|mpga|m4a|wav|aac|flac|aiff?|ogg|opus|amr|webm|mp4|mov|jpg|jpeg|png|webp))>?(?:#[^)]*)?\)/.ignoresCase()
    private nonisolated(unsafe) static let summaryLink = /!?\[[^\]]*\]\((?:<[^>]+>|[^)]*)\)/
    private nonisolated(unsafe) static let summaryMark = /\*\*|__|\x60|https?:\/\/\S+/
    private nonisolated(unsafe) static let summaryNote = /==|\[\^note-\d+\]/
    private nonisolated(unsafe) static let timeLabel = /\d+(:\d+)+/

    static func shelfSummary(_ parts:[String], title:String) -> String {
        for part in parts.prefix(30) {
            // A comment is for programs, also where it runs over several lines or is cut off.
            for line in String(part.prefix(4096)).replacing(/(?s)<!--.*?(-->|$)/, with: "").split(separator:"\n") {
                var text = line.trimmingCharacters(in:.whitespaces)
                if text.hasPrefix("#") || text.hasPrefix("> 来源") || text.hasPrefix("- 发布时间") || text.hasPrefix("- 收录时间") || text.hasPrefix("- 播出时间") || text.hasPrefix("生成时间：") { continue }
                text = text.replacing(summaryLink) { match in
                    let label = String(match.0.dropFirst().prefix { $0 != "]" })
                    if match.0.hasPrefix("!") || ["整理稿","完整文字记录","原链接","小结","文字记录"].contains(label)
                        || label.wholeMatch(of:timeLabel) != nil { return "" }
                    return label
                }.replacing(summaryMark,with:"")
                .trimmingCharacters(in:CharacterSet(charactersIn:" \t>·-*|"))
                text = text.replacing(summaryNote,with:"")
                if text.isEmpty || text == title || ["核心结论","摘要","原文","要点","全文"].contains(text) { continue }
                return String(text.prefix(140))
            }
        }
        return ""
    }
}

extension LocalLibrary {
    // Match local transcripts by an unambiguous attachment, never by episode title.
    static func attachTranscripts(_ input:[Article],prefix:String,preview:LibraryPreview)->[Article] {
        let transcripts=input.filter { !$0.meta.transcriptFor.isEmpty && $0.documents.first?.path.hasPrefix(prefix+"转写/")==true }
        guard !transcripts.isEmpty else {return input}
        let (fingerprinted, legacy) = transcripts.reduce(into: ([Article](), [Article]())) { groups, transcript in
            if transcript.meta.transcriptAudioPath != nil || transcript.meta.transcriptAudioSHA256 != nil || transcript.meta.transcriptAudioRevision != nil {
                groups.0.append(transcript)
            } else {
                groups.1.append(transcript)
            }
        }
        let byAudioPath = Dictionary(grouping: fingerprinted) { $0.meta.transcriptAudioPath ?? "" }
        let byLegacyReference = Dictionary(grouping: legacy) { $0.meta.transcriptFor }
        var ownersByPath = [String:Set<Int>]()
        for (i,item) in input.enumerated() where !item.meta.audio.isEmpty && item.meta.transcriptFor.isEmpty {
            for doc in item.documents {
                guard let path = LibraryAsset.resolve(item.meta.audio,from:doc.path) else { continue }
                ownersByPath[path, default: []].insert(i)
            }
        }

        var ownersByTranscript = [String:Set<Int>]()
        for (path, owners) in ownersByPath {
            let attachment = Transcription.AttachmentPath(path, prefix:prefix, root:preview.location)
            let oldPathOnly = attachment.legacyPaths.flatMap { byLegacyReference[LibraryWriter.hash($0)] ?? [] }
            guard let inode = preview.assets[path] else {
                for transcript in oldPathOnly { ownersByTranscript[transcript.id, default: []].formUnion(owners) }
                continue
            }
            let candidates = attachment.references.flatMap { byAudioPath[$0] ?? [] }
            guard !candidates.isEmpty || !byLegacyReference.isEmpty else { continue }
            let url = preview.location.folder.appendingPathComponent(path)
            guard let mime = LibraryAsset.types[url.pathExtension.lowercased()],
                  mime.hasPrefix("audio/") || mime.hasPrefix("video/") else { continue }
            let asset = LibraryAsset(path:path, mime:mime, location:preview.location, inode:inode)
            guard let source = try? Transcription.AudioSource(url, asset:asset) else { continue }
            defer { try? source.input.close() }

            var matches: [Article] = []
            if !candidates.isEmpty {
                let revision = source.revision
                // A matching revision is an on-disk digest cache. Conflicting values require rehashing.
                let cached = Set(candidates.compactMap { item -> String? in
                    guard item.meta.transcriptAudioRevision == revision,
                          let digest = item.meta.transcriptAudioSHA256,
                          digest.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
                    return digest
                })
                let digest = cached.count == 1 ? cached.first : try? source.digest()
                if let digest {
                    matches = candidates.filter { $0.meta.transcriptAudioSHA256 == digest }
                }
            }

            if matches.isEmpty {
                let oldMetadata = attachment.legacyPaths.flatMap {
                    byLegacyReference[LibraryWriter.hash(source.legacyKey(path:$0))] ?? []
                }
                func isCurrent(_ transcript: Article) -> Bool {
                    guard let notePath = transcript.documents.first?.path else { return false }
                    let name = (notePath as NSString).lastPathComponent
                    return (try? source.legacyTranscriptIsCurrent(preview.location, path:notePath, names:[name])) == true
                }
                matches = oldMetadata.filter(isCurrent)
                if matches.isEmpty {
                    let fallback = oldPathOnly.filter(isCurrent)
                    if fallback.count == 1 { matches = fallback }
                }
            }

            guard !matches.isEmpty, (try? source.requireCurrent()) != nil else { continue }
            for transcript in matches { ownersByTranscript[transcript.id, default: []].formUnion(owners) }
        }

        var result=input
        var consumed=Set<String>()
        for transcript in fingerprinted + legacy {
            guard let candidates=ownersByTranscript[transcript.id],candidates.count==1,
                  let i=candidates.first,var part=transcript.documents.first,
                  !result[i].documents.contains(where:{$0.tab=="transcript"}) else {continue}
            part.tab="transcript"
            part.label="文字记录"
            let index=result[i].documents.count
            if index == 1 && result[i].parts.isEmpty {
                result[i].parts.append(.init(label:"正文",index:0))
            }
            result[i].parts.append(.init(label:"文字记录",index:result[i].sections.count))
            result[i].sections+=transcript.sections
            result[i].documents.append(part)
            result[i].originals.merge(transcript.originals){ old,_ in old }
            for var extract in transcript.excerpts {
                extract.part=index
                result[i].excerpts.append(extract)
            }
            result[i].tags = orderedUnique(result[i].tags + transcript.tags)
            result[i].tagAliases = orderedUnique(result[i].tagAliases + transcript.tagAliases)
            result[i].remark = orderedUnique([result[i].remark, transcript.remark]).joined(separator:"\n\n")
            result[i].wasStarred = result[i].wasStarred || transcript.wasStarred
            result[i].wasLater = result[i].wasLater || transcript.wasLater
            if transcript.hasNotes {result[i].hasNotes=true}
            consumed.insert(transcript.id)
        }
        return result.filter{ !consumed.contains($0.id) }
    }
}

extension LocalLibrary {
    // Re-open only the approved raw notes. Never substitute the assembled
    // workspace article with the same ID, which may include additional parts.
    static func researchNote(_ id:String, at location:LibraryLocation, expectedInode: UInt64? = nil) -> Article? {
        guard id.hasPrefix("local:") else { return nil }
        let path = String(id.dropFirst(6))
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              !path.split(separator:"/").contains(where:{ excluded(String($0)) }),
              ["md","markdown"].contains((path as NSString).pathExtension.lowercased()) else { return nil }
        let root = open(location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { return nil }
        defer { close(root) }
        var info = stat()
        guard fstat(root,&info) == 0, UInt64(info.st_ino) == location.inode,
              fstatat(root,path,&info,AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let entry = LibraryPreview.Entry(relative:path,date:.distantPast,inode:UInt64(info.st_ino))
        guard expectedInode == nil || expectedInode == entry.inode else { return nil }
        return read(entry,root:root,limit:perFile,previous:nil,researchOnly:true)?.record.article
    }
}
