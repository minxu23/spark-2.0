import Darwin
import Foundation

extension ReadingJournal {
    func privateExtracts(_ item: Article) -> [ReviewExtract] {
        item.documents.enumerated().flatMap { part, document in
            marks(document.path).map { mark in
                ReviewExtract(part: part, text: mark.quote, comment: mark.comment,
                              label: mark.comment.isEmpty ? "本机划线" : "本机批注", target: mark.id)
            }
        }
    }
}

/// One immutable snapshot per confirmation. Only the selected article's manuscripts and marks are included.
struct ReviewMarkdownExport: Sendable {
    private let article: Article
    private let notes: [ReviewExtract]
    private let source: LibraryLocation?
    private let destination: LibraryLocation
    private let filename: String

    var url: URL { destination.folder.appendingPathComponent(filename) }

    var confirmation: String {
        "将导出 \(article.documents.count) 份稿件的完整 Markdown，保留原稿中的划线和脚注，另附 \(notes.count) 条本机私人划线与批注。任何能打开文件的人都能看到这些内容。\n\n不含附件。原文中的图片、音视频和 PDF 链接可能无法打开。\n\n" + url.path
    }

    init(article: Article, journal: ReadingJournal?, source: LibraryLocation?, folder: URL) throws {
        guard !article.documents.isEmpty else { throw LibraryIssue.noReadableFiles }
        self.article = article
        notes = journal?.privateExtracts(article) ?? []
        self.source = source
        destination = try LibraryLocation(folder)
        let title = article.title.components(separatedBy: CharacterSet.controlCharacters.union(
            CharacterSet(charactersIn: "/\\:*?\"<>|"))).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let stem = String((title.isEmpty ? "阅读摘录" : title).unicodeScalars.prefix(48)) + "（含私人批注）"
        var candidate = stem + ".md"
        var number = 1
        while LibraryWriter.occupied(destination, candidate) {
            number += 1
            candidate = stem + "_\(number).md"
        }
        filename = candidate
        try checkDestination()
    }

    private func partTitle(_ index: Int) -> String {
        let document = article.documents[index]
        let name = document.label.isEmpty ? (document.path as NSString).lastPathComponent : document.label
        return name.isEmpty ? "稿件 \(index + 1)" : name
    }

    var markdown: String {
        var blocks = [String]()
        let multiple = article.documents.count > 1
        if multiple { blocks.append("# " + article.title) }
        for (index, document) in article.documents.enumerated() {
            if multiple { blocks.append("## " + partTitle(index)) }
            if let original = article.originals[document.path] {
                blocks.append(original)
            } else {
                if !multiple { blocks.append("# " + article.title) }
                blocks.append(document.markdown)
            }
        }
        if !notes.isEmpty {
            blocks.append("---\n\n## 私人划线与批注")
            let grouped = Dictionary(grouping: notes, by: \.part)
            for index in article.documents.indices {
                guard let entries = grouped[index] else { continue }
                if multiple { blocks.append("### " + partTitle(index)) }
                for entry in entries {
                    blocks.append(Self.quote(entry.text))
                    if !entry.comment.isEmpty { blocks.append("**批注**\n\n" + Self.quote(entry.comment)) }
                }
            }
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    private static func quote(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
    }

    // Walk the resolved directory by identity so aliases and case variants cannot hide the source.
    private func checkDestination() throws {
        guard try LibraryLocation(destination.folder) == destination else { throw LibraryIssue.changed }
        guard let source else { return }
        let (root, _) = try LibraryWriter.directory(source, filename, create: false)
        let (parent, _) = try LibraryWriter.directory(destination, filename, create: false)
        defer { try? root.close(); try? parent.close() }
        var library = stat()
        guard fstat(root.fileDescriptor, &library) == 0 else { throw LibraryIssue.changed }
        var cursor = parent
        while true {
            var current = stat()
            guard fstat(cursor.fileDescriptor, &current) == 0 else { throw LibraryIssue.changed }
            if current.st_dev == library.st_dev && current.st_ino == library.st_ino {
                throw LibraryWriter.Failure("请选择资料库之外的文件夹。")
            }
            let fd = openat(cursor.fileDescriptor, "..", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw LibraryIssue.unavailable }
            let ancestor = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var next = stat()
            guard fstat(ancestor.fileDescriptor, &next) == 0 else { throw LibraryIssue.changed }
            if next.st_dev == current.st_dev && next.st_ino == current.st_ino { return }
            cursor = ancestor
        }
    }

    func write() throws {
        let bytes = Data(markdown.utf8)
        try checkDestination()
        let (directory, name) = try LibraryWriter.directory(destination, filename, create: false)
        defer { try? directory.close() }
        let parent = directory.fileDescriptor
        let stage = ".spark2-" + UUID().uuidString + ".part"
        let fd = openat(parent, stage, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        // Several full manuscripts can exceed the per-document library import limit.
        let publication = LibraryWriter.Publication(root: destination, path: filename, parent: parent,
            temp: stage, name: name, file: file) {
            try file.seek(toOffset: 0)
            guard try file.read(upToCount: bytes.count + 1) == bytes else { throw LibraryIssue.changed }
        }
        let exclusive = LibraryWriter.Exchange { directory, staged, final in
            try checkDestination()
            return try LibraryWriter.Exchange.exclusive.perform(directory, staged, final)
        }
        let published = try publication.publish(using: exclusive) {
            try Task.checkCancellation()
            try checkDestination()
            try file.write(contentsOf: bytes)
            try file.synchronize()
        }
        guard published else { throw LibraryWriter.Failure("目标文件已存在，请重新导出以选择新文件名。") }
    }
}
