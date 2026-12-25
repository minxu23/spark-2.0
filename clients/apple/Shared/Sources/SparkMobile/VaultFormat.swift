import CommonCrypto
import CryptoKit
import Foundation

/// Why the vault of Spark 1.0, or one of its articles, does not open.
public enum VaultIssue: LocalizedError, Equatable {
    case missing, wrongPassword, damaged, newer, unreadable

    public var errorDescription: String? {
        switch self {
        case .missing: "这里没有保险箱。"
        case .wrongPassword: "密码不对。"
        case .damaged: "保险箱文件已损坏或被改动，打不开。"
        case .newer: "由更新版本的 Spark 写入，当前版本打不开。"
        case .unreadable: "保险箱文件读不出来。请检查磁盘权限，或等 iCloud 下载完成后重试。"
        }
    }
}

/// The files of the vault of Spark 1.0. Mac and phone only read them.
///
/// `保险箱/.vault.json` holds a random data key, wrapped with a key made from the password.
/// Each article is one file `<id>.spark-enc`: "SPKENC1", 12 bytes nonce, ciphertext, 16 bytes tag.
public enum VaultFormat {
    public static let folderName = "保险箱", header = ".vault.json", suffix = ".spark-enc"
    public static let headerLimit = 64 * 1024
    /// 36 MB of package text is the limit in 1.0.
    public static let articleLimit = 40 * 1024 * 1024
    public static let passwordLimit = 1024
    /// Only tests go below it.
    public static let weakest = 100_000
    /// Another copy, which synchronizing in 1.0 left.
    static let conflict = ".conflict" + suffix
    static let magic = Data("SPKENC1".utf8), wrapping = Data("SPKVAULT1".utf8)
    private static let nonceLength = 12, tagLength = 16, keyLength = 32

    private struct Versioned: Decodable { let version: Int }
    private struct Header: Decodable {
        struct Derivation: Decodable { let algorithm: String, iterations: Int, salt: Data }
        struct Wrapped: Decodable { let nonce: Data, ciphertext: Data, tag: Data }
        let version: Int
        let kdf: Derivation
        let wrapped_key: Wrapped
    }

    public static func isID(_ id: String) -> Bool {
        id.utf8.count == 16 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The article that a file holds. Nil for a file of another kind.
    static func id(of name: String) -> String? {
        guard name.hasSuffix(suffix) else { return nil }
        let id = String(name.dropLast((isConflict(name) ? conflict : suffix).count))
        return isID(id) ? id : nil
    }

    static func isConflict(_ name: String) -> Bool { name.hasSuffix(conflict) }

    private static func read(_ header: Data, weakest: Int) throws -> Header {
        if let found = try? JSONDecoder().decode(Versioned.self, from: header), found.version > 1 { throw VaultIssue.newer }
        // A changed file must not keep the device busy for hours.
        guard let header = try? JSONDecoder().decode(Header.self, from: header),
              header.version == 1, header.kdf.algorithm == "pbkdf2-sha256",
              (weakest...10_000_000).contains(header.kdf.iterations), header.kdf.salt.count == 16,
              header.wrapped_key.nonce.count == nonceLength, header.wrapped_key.tag.count == tagLength,
              header.wrapped_key.ciphertext.count == keyLength else { throw VaultIssue.damaged }
        return header
    }

    /// Whether this is a header that a password can be tried against.
    static func check(_ header: Data, weakest: Int) throws { _ = try read(header, weakest: weakest) }

    /// The data key. Slow on purpose: call it away from the main thread.
    public static func unlock(_ header: Data, _ password: String, weakest: Int = weakest) throws -> SymmetricKey {
        let normal = password.precomposedStringWithCanonicalMapping
        guard !password.isEmpty, password.unicodeScalars.count <= passwordLimit,
              normal.unicodeScalars.count <= passwordLimit else { throw VaultIssue.wrongPassword }
        let header = try read(header, weakest: weakest)
        let outer = try derive(normal, salt: header.kdf.salt, iterations: header.kdf.iterations)
        do {
            let box = try AES.GCM.SealedBox(nonce: .init(data: header.wrapped_key.nonce),
                                            ciphertext: header.wrapped_key.ciphertext, tag: header.wrapped_key.tag)
            return SymmetricKey(data: try AES.GCM.open(box, using: outer, authenticating: wrapping))
        } catch { throw VaultIssue.wrongPassword }
    }

    static func derive(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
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
        guard result == kCCSuccess else { throw VaultIssue.damaged }
        return SymmetricKey(data: key)
    }

    public static func decrypt(_ file: Data, id: String, key: SymmetricKey) throws -> Data {
        // The last sign of the mark is the version of the file.
        if file.count >= magic.count, file.starts(with: magic.dropLast()), (50...57).contains(file[file.startIndex + magic.count - 1]) { throw VaultIssue.newer }
        guard isID(id), file.count >= magic.count + nonceLength + tagLength, file.starts(with: magic) else { throw VaultIssue.damaged }
        let rest = file.dropFirst(magic.count)
        do {
            let box = try AES.GCM.SealedBox(nonce: .init(data: rest.prefix(nonceLength)),
                                            ciphertext: rest.dropFirst(nonceLength).dropLast(tagLength), tag: rest.suffix(tagLength))
            return try AES.GCM.open(box, using: key, authenticating: magic + Data(id.utf8))
        } catch { throw VaultIssue.damaged }
    }
}

/// One article with everything 1.0 put away with it.
public struct VaultItem: Sendable, Identifiable {
    public struct File: Sendable {
        public let path: String, bytes: Data
        /// 1.0 names a file in many ways, and only the last part is the same in all of them.
        public var name: String { (path as NSString).lastPathComponent }
    }
    public struct Summary: Sendable, Identifiable, Equatable {
        public let id, title, source, date, added, kind: String
    }

    public let summary: Summary
    public let url: URL?
    public let files: [File]
    public let excerpts: [String]
    public let remark: String?
    public var id: String { summary.id }

    public init(id: String, package: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: package) as? [String: Any],
              object["format"] as? String == "spark-vault-item", let version = object["version"] as? Int else { throw VaultIssue.damaged }
        guard version <= 1 else { throw VaultIssue.newer }
        guard let rows = object["files"] as? [[String: Any]], !rows.isEmpty else { throw VaultIssue.damaged }
        files = try rows.map { row in
            guard let path = row["path"] as? String, let text = row["data"] as? String,
                  let bytes = Data(base64Encoded: text) else { throw VaultIssue.damaged }
            if let expected = row["sha256"] as? String, !expected.isEmpty,
               SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() != expected {
                throw VaultIssue.damaged
            }
            return File(path: path, bytes: bytes)
        }
        func text(_ key: String) -> String { object[key] as? String ?? "" }
        let name = (files[0].name as NSString).deletingPathExtension
        summary = Summary(id: id, title: text("title").isEmpty ? name : text("title"), source: text("source"),
                          date: text("date"), added: String(text("added_at").prefix(10)),
                          kind: ["clip": "剪藏", "paper": "论文", "feed": "信息"][text("kind")] ?? "文章")
        url = ArticleBlock.webAddress(text("url"))
        let records = object["records"] as? [String: Any] ?? [:]
        excerpts = records["excerpts"] as? [String] ?? []
        remark = ((records["remark"] as? [String: Any])?["note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The text without its front matter.
    public var body: String {
        let text = String(decoding: files[0].bytes, as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")).replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n"), let end = text.dropFirst(3).range(of: "\n---\n") else { return text }
        return String(text[end.upperBound...]).trimmingCharacters(in: .newlines)
    }

    /// The attachment a picture in the text means.
    public func attachment(_ link: String) -> File? {
        guard let name = (link.removingPercentEncoding ?? link).split(separator: "/").last.map(String.init) else { return nil }
        if let file = files.dropFirst().first(where: { $0.name == name }) { return file }
        // A link to one page of a PDF.
        guard let end = link.firstIndex(where: { $0 == "#" || $0 == "?" }) else { return nil }
        return attachment(String(link[..<end]))
    }
}
