import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import SparkMobile

/// The vault of Spark 1.0, read only. Nothing here writes to its folder.
///
/// `保险箱/.vault.json` holds a random data key, wrapped with a key made from the password.
/// Each article is one file `<id>.spark-enc`: "SPKENC1", 12 bytes nonce, ciphertext, 16 bytes tag.
struct VaultBox: Equatable, Sendable {
    enum Issue: LocalizedError, Equatable {
        case missing, wrongPassword, damaged, newer, unreadable

        var errorDescription: String? {
            switch self {
            case .missing: "这里没有保险箱。"
            case .wrongPassword: "密码不对。"
            case .damaged: "保险箱文件已损坏或被改动，打不开。"
            case .newer: "这篇由更新版本的 Spark 放入，当前版本打不开。"
            case .unreadable: "保险箱文件读不出来。请检查磁盘权限，或等 iCloud 下载完成后重试。"
            }
        }
    }

    static let folderName = "保险箱"
    static let header = ".vault.json"
    static let suffix = ".spark-enc"
    static let passwordLimit = 1024
    private static let magic = Data("SPKENC1".utf8)
    private static let nonceLength = 12, tagLength = 16, keyLength = 32
    /// 36 MB of package text is the limit in 1.0.
    private static let articleLimit = 40 * 1024 * 1024

    let folder: URL

    /// Finds the vault in the folder a person means: the library, its `Spark` folder, or the vault itself.
    init?(near url: URL) {
        guard url.isFileURL, let canonical = realpath(url.path, nil) else { return nil }
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let places = [root.appendingPathComponent("Spark/" + Self.folderName, isDirectory: true),
                      root.appendingPathComponent(Self.folderName, isDirectory: true), root]
        guard let found = places.first(where: { place in
            var info = stat()
            return lstat(place.appendingPathComponent(Self.header).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        }) else { return nil }
        folder = found
    }

    /// Where plain copies must not go: the vault, and the library around it that 1.0 indexes and syncs.
    var surroundings: [URL] {
        guard folder.lastPathComponent == Self.folderName else { return [folder] }
        let parent = folder.deletingLastPathComponent()
        guard parent.lastPathComponent == "Spark" else { return [parent] }
        let root = parent.deletingLastPathComponent()
        // A library placed right in the home folder would otherwise rule out every place.
        return root.path == NSHomeDirectory() ? [parent, root.appendingPathComponent("output", isDirectory: true)] : [root]
    }

    private struct Header: Decodable {
        struct Derivation: Decodable { let algorithm: String, iterations: Int, salt: Data }
        struct Wrapped: Decodable { let nonce: Data, ciphertext: Data, tag: Data }
        let version: Int
        let kdf: Derivation
        let wrapped_key: Wrapped
    }

    private func read(_ name: String, limit: Int) throws -> Data {
        let fd = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.unreadable }
        defer { close(fd) }
        do { return try LibraryWriter.read(fd, name, limit: limit) } catch { throw Issue.unreadable }
    }

    /// Slow on purpose: call it away from the main thread. `weakest` is only lowered by tests.
    func unlock(_ password: String, weakest: Int = 100_000) throws -> SymmetricKey {
        let normal = password.precomposedStringWithCanonicalMapping
        guard !password.isEmpty, password.unicodeScalars.count <= Self.passwordLimit,
              normal.unicodeScalars.count <= Self.passwordLimit else { throw Issue.wrongPassword }
        let bytes = try read(Self.header, limit: 64 * 1024)
        guard let header = try? JSONDecoder().decode(Header.self, from: bytes),
              header.version == 1, header.kdf.algorithm == "pbkdf2-sha256",
              (weakest...10_000_000).contains(header.kdf.iterations), header.kdf.salt.count == 16,
              header.wrapped_key.nonce.count == Self.nonceLength, header.wrapped_key.tag.count == Self.tagLength,
              header.wrapped_key.ciphertext.count == Self.keyLength else { throw Issue.damaged }
        let wrapping = try Self.derive(normal, salt: header.kdf.salt, iterations: header.kdf.iterations)
        do {
            let box = try AES.GCM.SealedBox(nonce: .init(data: header.wrapped_key.nonce),
                                            ciphertext: header.wrapped_key.ciphertext, tag: header.wrapped_key.tag)
            return SymmetricKey(data: try AES.GCM.open(box, using: wrapping, authenticating: Data("SPKVAULT1".utf8)))
        } catch { throw Issue.wrongPassword }
    }

    private static func derive(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        var secret = Array(password.utf8CString), key = [UInt8](repeating: 0, count: keyLength)
        defer {
            memset_s(&secret, secret.count, 0, secret.count)
            memset_s(&key, key.count, 0, key.count)
        }
        let result = salt.withUnsafeBytes { salt in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.count - 1,
                                 salt.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &key, key.count)
        }
        guard result == kCCSuccess else { throw Issue.damaged }
        return SymmetricKey(data: key)
    }

    /// The articles by file name, and how many are still only in iCloud.
    func list() throws -> (ids: [String], waiting: Int) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { throw Issue.unreadable }
        let waiting = names.count { $0.hasPrefix(".") && $0.hasSuffix(Self.suffix + ".icloud") }
        return (names.compactMap { name in
            guard name.hasSuffix(Self.suffix) else { return nil }
            let id = String(name.dropLast(Self.suffix.count))
            return Self.valid(id) ? id : nil
        }.sorted(), waiting)
    }

    private static func valid(_ id: String) -> Bool {
        id.utf8.count == 16 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func open(_ id: String, key: SymmetricKey) throws -> VaultItem {
        try VaultItem(id: id, package: decrypt(id, key: key))
    }

    func decrypt(_ id: String, key: SymmetricKey) throws -> Data {
        guard Self.valid(id) else { throw Issue.damaged }
        let blob = try read(id + Self.suffix, limit: Self.articleLimit)
        let start = Self.magic.count + Self.nonceLength
        guard blob.count >= start + Self.tagLength, blob.starts(with: Self.magic) else { throw Issue.damaged }
        do {
            let box = try AES.GCM.SealedBox(nonce: .init(data: blob[Self.magic.count..<start]),
                                            ciphertext: blob[start..<(blob.count - Self.tagLength)],
                                            tag: blob.suffix(Self.tagLength))
            return try AES.GCM.open(box, using: key, authenticating: Self.magic + Data(id.utf8))
        } catch { throw Issue.damaged }
    }
}

/// One article with everything 1.0 put away with it.
struct VaultItem: Sendable, Identifiable {
    struct File: Sendable { let path: String, bytes: Data }
    struct Summary: Sendable, Identifiable, Equatable {
        let id, title, source, date, added, kind: String
    }

    let summary: Summary
    let url: URL?
    let files: [File]
    let excerpts: [String]
    let remark: String?
    var id: String { summary.id }

    init(id: String, package: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: package) as? [String: Any],
              object["format"] as? String == "spark-vault-item", let version = object["version"] as? Int,
              let rows = object["files"] as? [[String: Any]], !rows.isEmpty else { throw VaultBox.Issue.damaged }
        guard version <= 1 else { throw VaultBox.Issue.newer }
        files = try rows.map { row in
            guard let path = row["path"] as? String, let text = row["data"] as? String,
                  let bytes = Data(base64Encoded: text) else { throw VaultBox.Issue.damaged }
            if let expected = row["sha256"] as? String, !expected.isEmpty,
               SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() != expected {
                throw VaultBox.Issue.damaged
            }
            return File(path: path, bytes: bytes)
        }
        func text(_ key: String) -> String { object[key] as? String ?? "" }
        let name = ((files[0].path as NSString).lastPathComponent as NSString).deletingPathExtension
        summary = Summary(id: id, title: text("title").isEmpty ? name : text("title"), source: text("source"),
                          date: text("date"), added: String(text("added_at").prefix(10)),
                          kind: ["clip": "剪藏", "paper": "论文", "feed": "信息"][text("kind")] ?? "文章")
        url = ArticleBlock.webAddress(text("url"))
        let records = object["records"] as? [String: Any] ?? [:]
        excerpts = records["excerpts"] as? [String] ?? []
        remark = ((records["remark"] as? [String: Any])?["note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The text without its front matter.
    var body: String {
        let text = String(decoding: files[0].bytes, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")).replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n"), let end = text.dropFirst(3).range(of: "\n---\n") else { return text }
        return String(text[end.upperBound...]).trimmingCharacters(in: .newlines)
    }

    /// The attachment a picture in the text means.
    func attachment(_ link: String) -> File? {
        guard let name = link.removingPercentEncoding?.split(separator: "/").last.map(String.init) else { return nil }
        if let file = files.dropFirst().first(where: { ($0.path as NSString).lastPathComponent == name }) { return file }
        // A link to one page of a PDF.
        guard let end = link.firstIndex(where: { $0 == "#" || $0 == "?" }) else { return nil }
        return attachment(String(link[..<end]))
    }

    /// Writes the original files into a new folder. An existing file is never replaced.
    func export(to parent: URL, outside libraries: [URL]) throws -> URL {
        guard let canonical = realpath(parent.path, nil) else { throw LibraryIssue.unavailable }
        defer { free(canonical) }
        let place = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        for library in libraries {
            guard let root = realpath(library.path, nil) else { continue }
            defer { free(root) }
            let inside = URL(fileURLWithPath: String(cString: root), isDirectory: true).pathComponents
            guard !place.pathComponents.starts(with: inside) else {
                throw LibraryWriter.Failure("请选资料库以外的文件夹。放进资料库的文件会被索引、备份和导出。")
            }
        }
        let clean = summary.title.replacing(/[\\\/:*?"<>|\p{Cc}]+/, with: " ").trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ".")))
        var title = clean.isEmpty ? "保险箱文章" : clean
        while title.utf8.count > 180 { title.removeLast() }
        let base = Array((files[0].path as NSString).deletingLastPathComponent.split(separator: "/").map(String.init))
        let targets = try files.map { file -> [String] in
            var parts = file.path.split(separator: "/").map(String.init)
            if parts.starts(with: base) { parts.removeFirst(base.count) } else { parts = Array(parts.suffix(1)) }
            guard !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") || $0.contains("\0") }) else { throw VaultBox.Issue.damaged }
            return parts
        }
        let manager = FileManager.default
        var folder: URL?
        for number in 1...200 where folder == nil {
            let candidate = place.appendingPathComponent(number == 1 ? title : "\(title) \(number)", isDirectory: true)
            if mkdir(candidate.path, 0o700) == 0 { folder = candidate } else if errno != EEXIST { throw LibraryIssue.unavailable }
        }
        guard let folder else { throw LibraryIssue.unavailable }
        do {
            for (file, parts) in zip(files, targets) {
                let target = parts.reduce(folder) { $0.appendingPathComponent($1) }
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.bytes.write(to: target, options: .withoutOverwriting)
            }
            let notes = (remark.map { ["## 备注\n\n" + $0] } ?? []) + excerpts
            if !notes.isEmpty {
                try Data(("# 备注与摘录\n\n" + notes.joined(separator: "\n\n") + "\n").utf8)
                    .write(to: folder.appendingPathComponent("备注与摘录 \(id.prefix(4)).md"), options: .withoutOverwriting)
            }
        } catch {
            // This call made the folder, so nothing of anyone else is in it.
            try? manager.removeItem(at: folder)
            throw error
        }
        return folder
    }
}
