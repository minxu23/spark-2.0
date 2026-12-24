import AppKit
import CryptoKit
import Foundation
import PDFKit
import SparkCore

/// One file somebody chose, read on this Mac. The original is only opened for reading.
struct InvestmentIntakeFile: Identifiable, Sendable {
    enum Content: Sendable {
        case material(InvestmentText, kind: String, digest: String?)
        case figures(InvestmentTable)
        case refused(String)
    }

    /// The place below the chosen folder, with the name of that folder.
    let path: String
    /// Folders above the file, the chosen one first.
    let folders: [String]
    var content: Content
    var origin = ""
    /// The date the text calls its date of publication.
    var published = ""
    /// Two chosen folders can have the same name, so the path doesn't tell files apart.
    let id = UUID().uuidString

    /// Decomposed names, as some disks store them, would not match typed words.
    var name: String { String(path.split(separator: "/").last ?? "").precomposedStringWithCanonicalMapping }
    var title: String {
        let bare = (name as NSString).deletingPathExtension
        return String((SparkText.hasVisibleText(bare) ? bare : name).prefix(300))
    }
    /// The beginning of the text, which says what it is about.
    var head: String { if case .material(let text, _, _) = content { String(text.body.prefix(InvestmentSorting.head)) } else { "" } }
    var bytes: Int { if case .material(let text, _, _) = content { text.frozen.utf8.count } else { 0 } }
}

struct InvestmentIntakeScan: Sendable {
    var files: [InvestmentIntakeFile] = []
    /// What was passed over without looking inside.
    var notes: [String] = []
}

enum InvestmentIntakeReader {
    static let most = 2000
    private static let largest = 200 * 1024 * 1024
    private static let largestText = 20 * 1024 * 1024
    private struct Refusal: Error { let text: String }

    /// Reads the chosen files and folders. Links, hidden files and packages are passed over, so nothing outside is reached.
    static func scan(_ chosen: [URL], today: String, step: @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> InvestmentIntakeScan {
        var result = InvestmentIntakeScan(), found: [(url: URL, path: String)] = [], links = 0, packages = 0, cut = false, seen = Set<String>()
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey]
        func add(_ url: URL, _ path: String) {
            guard seen.insert(url.path).inserted else { return }
            if found.count >= most { cut = true } else { found.append((url, path)) }
        }
        for original in chosen {
            guard (try? original.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { links += 1; continue }
            guard let real = realpath(original.path, nil) else {
                result.files.append(.init(path: original.lastPathComponent, folders: [], content: .refused("文件不存在，或没有读取权限。")))
                continue
            }
            defer { free(real) }
            let root = URL(fileURLWithPath: String(cString: real)), values = try? root.resourceValues(forKeys: keys)
            guard values?.isDirectory == true, values?.isPackage != true else {
                if values?.isPackage == true { packages += 1 } else { add(root, root.lastPathComponent) }
                continue
            }
            var closed: [String] = []
            let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) { url, _ in
                closed.append(url.lastPathComponent)
                return true
            }
            while !cut, let url = walk?.nextObject() as? URL {
                try Task.checkCancellation()
                let values = try? url.resourceValues(forKeys: keys)
                if values?.isSymbolicLink == true { links += 1; continue }
                if values?.isPackage == true { packages += 1; continue }
                guard values?.isDirectory != true, url.path.hasPrefix(root.path + "/") else { continue }
                add(url, root.lastPathComponent + url.path.dropFirst(root.path.count))
            }
            if !closed.isEmpty { result.notes.append("有 \(closed.count) 个文件夹打不开：" + closed.prefix(5).joined(separator: "、") + "。") }
        }
        found.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        var room = InvestmentLimits.totalTextBytes
        for (index, item) in found.enumerated() {
            try Task.checkCancellation()
            await step(index + 1, found.count)
            var file = autoreleasepool { read(item.url, path: item.path, today: today) }
            // Everything stays in memory until it is stored, and no project takes more than this.
            if file.bytes > room { file.content = .refused("这次读取的文字合计超过 64 MB。请分几次导入。") }
            room -= file.bytes
            result.files.append(file)
        }
        if links > 0 { result.notes.append("跳过了 \(links) 个链接，没有打开它们指向的文件。") }
        if packages > 0 { result.notes.append("跳过了 \(packages) 个应用或文件包。") }
        if cut { result.notes.append("一次最多读取 \(most) 个文件，其余的没有读取。请分几次导入。") }
        return result
    }

    private static func read(_ url: URL, path: String, today: String) -> InvestmentIntakeFile {
        let folders = path.split(separator: "/").dropLast().map { String($0).precomposedStringWithCanonicalMapping }
        var file = InvestmentIntakeFile(path: path, folders: folders, content: .refused(""))
        do {
            let type = url.pathExtension.lowercased()
            switch type {
            case "pdf", "md", "markdown", "txt", "html", "htm", "docx", "rtf", "csv": break
            case "xlsx", "xls", "numbers", "ods": throw Refusal(text: "暂时不能读取这种表格。请在表格软件里另存为 CSV。")
            case "doc", "pages", "odt", "wps": throw Refusal(text: "不能读取这种文稿。请另存为 DOCX 或 PDF。")
            default: throw Refusal(text: "不支持这种格式。可以另存为 PDF、DOCX 或 TXT。")
            }
            let state = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            if state?.isUbiquitousItem == true, state?.ubiquitousItemDownloadingStatus == .notDownloaded { throw Refusal(text: "文件还在 iCloud 里。请先在访达里下载到这台 Mac。") }
            let data = try bytes(url.path, limit: type == "pdf" ? largest : largestText)
            guard !data.isEmpty else { throw Refusal(text: "文件是空的。") }
            if type == "csv" {
                guard let table = InvestmentTable.read(try decode(data), today: today) else {
                    throw Refusal(text: "第一行没有写明「指标、单位、期间、数值」这几列。可以下载模板对照。")
                }
                guard !table.rows.isEmpty || !table.problems.isEmpty else { throw Refusal(text: "表里没有数值。") }
                file.content = .figures(table)
                return file
            }
            let (body, digest) = try text(data, type, &file)
            let text = InvestmentText(body: body)
            guard SparkText.hasVisibleText(text.body) else {
                throw Refusal(text: type == "pdf" ? "这份 PDF 没有文字层，无法按页引用。可以先做文字识别，或手工录入需要的部分。" : "文件里没有文字。")
            }
            guard text.frozen.utf8.count <= InvestmentLimits.textBytes else { throw Refusal(text: "正文超过 2 MB。可以只摘录需要的部分。") }
            if file.published.isEmpty { file.published = InvestmentSorting.published(in: text.body) ?? "" }
            // A download remembers where it came from. Only a site whose terms forbid models matters, and nothing private in the address is kept.
            if let closed = sources(url.path).first(where: InvestmentSources.isClosed), var parts = URLComponents(string: closed) {
                (parts.query, parts.fragment, parts.user, parts.password) = (nil, nil, nil, nil)
                file.origin = parts.string ?? closed
            }
            file.content = .material(text, kind: type == "pdf" ? "pdf" : "document", digest: digest)
        } catch { file.content = .refused((error as? Refusal)?.text ?? "无法读取这个文件。") }
        return file
    }

    private static func text(_ data: Data, _ type: String, _ file: inout InvestmentIntakeFile) throws -> (String, String?) {
        switch type {
        case "pdf":
            guard let document = PDFDocument(data: data) else { throw Refusal(text: "无法读取这份 PDF，文件可能已损坏。") }
            guard !document.isLocked else { throw Refusal(text: "这份 PDF 有密码。请先另存一份没有密码的。") }
            return (InvestmentSource.pages(document), SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        case "html", "htm": return (InvestmentFilings.text(html: Data(try decode(data, html: true).utf8)), nil)
        case "docx", "rtf":
            let format: NSAttributedString.DocumentType = type == "docx" ? .officeOpenXML : .rtf
            guard let rich = try? NSAttributedString(data: data, options: [.documentType: format], documentAttributes: nil) else {
                throw Refusal(text: "无法读取这份文稿，文件可能已损坏或有密码。")
            }
            // Paragraphs end with one line break here. Quoting needs an empty line between them.
            let lines = rich.string.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{2028}", with: "\n").split(whereSeparator: \.isNewline)
            return (lines.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n\n"), nil)
        case "md", "markdown":
            let text = SparkText.normalizeLineEndings(try decode(data))
            guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) else { return (text, nil) }
            // A line of dashes can also stand above ordinary text.
            let fields = text[..<end.lowerBound].dropFirst(4).split(separator: "\n")
            guard fields.first?.prefixMatch(of: /[^\s:]+:(?:\s|$)/) != nil, fields.allSatisfy({ $0.prefixMatch(of: /\s|-|#|[^\s:]+:(?:\s|$)/) != nil }) else { return (text, nil) }
            // What stands above the text may be private. Only the date and the link are taken from it.
            for line in text[..<end.lowerBound].split(separator: "\n") {
                guard let field = line.wholeMatch(of: /([A-Za-z_]+):\s*["']?(.*?)["']?\s*/) else { continue }
                if field.output.1 == "published", InvestmentSchema.isDate(String(field.output.2.prefix(10))) { file.published = String(field.output.2.prefix(10)) }
                if field.output.1 == "url", field.output.2.count <= 2000, field.output.2.prefixMatch(of: /https?:\/\/[^\/\s]+/) != nil { file.origin = String(field.output.2) }
            }
            return (String(text[end.upperBound...]), nil)
        default: return (try decode(data), nil)
        }
    }

    /// UTF-8, UTF-16 with its mark, or the Chinese encoding older spreadsheets write.
    static func decode(_ data: Data, html: Bool = false) throws -> String {
        let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let wide = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        var named: [String.Encoding] = []
        if html, let match = String(decoding: data.prefix(2048), as: UTF8.self).firstMatch(of: /(?i)charset\s*=\s*["']?([a-z0-9_\-]+)/) {
            let code = CFStringConvertIANACharSetNameToEncoding(String(match.output.1) as CFString)
            if code != kCFStringEncodingInvalidId { named = [.init(rawValue: CFStringConvertEncodingToNSStringEncoding(code))] }
        }
        for encoding in wide ? [.utf16] : [.utf8] + named + [chinese] {
            guard var text = String(data: data, encoding: encoding), !text.contains("\0") else { continue }
            if text.first == "\u{FEFF}" { text.removeFirst() }
            return text
        }
        throw Refusal(text: "无法识别文字编码。请另存为 UTF-8。")
    }

    private static func bytes(_ path: String, limit: Int) throws -> Data {
        // The path was resolved before, so a link anywhere in it was put there since.
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Refusal(text: "没有读取权限，或文件刚刚被移动。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Refusal(text: "这不是普通文件。") }
        guard info.st_size <= limit else { throw Refusal(text: "文件超过 \(limit / 1024 / 1024) MB。") }
        return try handle.read(upToCount: limit) ?? Data()
    }

    private static func sources(_ path: String) -> [String] {
        let name = "com.apple.metadata:kMDItemWhereFroms", size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size < 65_536 else { return [] }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }) == size else { return [] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String] ?? []
    }
}
