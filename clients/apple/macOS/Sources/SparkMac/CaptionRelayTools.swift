import CryptoKit
import Foundation

/// The two programs that fetch from YouTube. They come from their publishers once, after a check of the published sums.
/// Later only yt-dlp is replaced, because YouTube changes often.
struct CaptionRelayTools: Sendable {
    typealias Download = @Sendable (URL, URL) async throws -> Void
    let folder: URL
    var download: Download = Self.download

    var program: String { folder.appendingPathComponent("yt-dlp/yt-dlp_macos").path }
    /// yt-dlp looks for deno there.
    var search: String { folder.appendingPathComponent("deno").path + ":/usr/bin:/bin" }
    private var helper: String { folder.appendingPathComponent("deno/deno").path }

    static let ytdlp = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/")!
    static let deno = URL(string: "https://github.com/denoland/deno/releases/latest/download/")!
    #if arch(arm64)
    static let denoFile = "deno-aarch64-apple-darwin.zip"
    #else
    static let denoFile = "deno-x86_64-apple-darwin.zip"
    #endif
    // The program in a folder starts at once. The single file unpacks itself on every start, which took 16 seconds on a busy Mac.
    static let ytdlpFile = "yt-dlp_macos.zip"

    var areInstalled: Bool { [program, helper].allSatisfy(FileManager.default.isExecutableFile) }

    /// Get what is missing. With `update`, also replace an older yt-dlp.
    func prepare(update: Bool) async throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // What an interrupted download left behind.
        for name in try manager.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(Self.fresh) {
            try manager.removeItem(at: folder.appendingPathComponent(name))
        }
        if !manager.isExecutableFile(atPath: helper) {
            try await install("deno", file: Self.denoFile, from: Self.deno, sums: Self.denoFile + ".sha256sum", replacing: nil)
        }
        let known = manager.isExecutableFile(atPath: program) ? try? String(contentsOf: mark, encoding: .utf8) : nil
        if update || known == nil {
            try await install("yt-dlp", file: Self.ytdlpFile, from: Self.ytdlp, sums: "SHA2-256SUMS", replacing: known)
        }
    }

    private static let fresh = ".new-"
    /// The published sum of the installed yt-dlp.
    private var mark: URL { folder.appendingPathComponent("yt-dlp.sha256") }

    private func install(_ name: String, file: String, from source: URL, sums: String, replacing known: String?) async throws {
        let manager = FileManager.default
        let work = folder.appendingPathComponent(Self.fresh + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: work) }
        let list = work.appendingPathComponent("sums")
        try await download(source.appendingPathComponent(sums), list)
        guard let expected = Self.sum(of: file, in: try String(contentsOf: list, encoding: .utf8)) else {
            throw LibraryWriter.Failure("没有找到 \(name) 的校验值，稍后再试。")
        }
        if expected == known { return }
        let archive = work.appendingPathComponent("archive.zip")
        try await download(source.appendingPathComponent(file), archive)
        guard try Self.digest(archive) == expected else { throw LibraryWriter.Failure("\(name) 的校验值不符，没有安装。") }
        let content = work.appendingPathComponent(name, isDirectory: true)
        do {
            try await Transcription.command("/usr/bin/ditto", ["-x", "-k", archive.path, content.path], timeout: 300)
            // macOS checks a new program when it starts for the first time, which can take minutes. A broken one replaces nothing.
            let program = content.appendingPathComponent(name == "deno" ? "deno" : "yt-dlp_macos").path
            try await Transcription.command(program, ["--version"], timeout: 300)
        } catch let problem where !(problem is CancellationError) {
            throw LibraryWriter.Failure("\(name) 下载后无法运行，稍后再试。")
        }
        let place = folder.appendingPathComponent(name, isDirectory: true)
        if name == "yt-dlp" { try? manager.removeItem(at: mark) }
        if manager.fileExists(atPath: place.path) { try manager.removeItem(at: place) }
        try manager.moveItem(at: content, to: place)
        if name == "yt-dlp" { try Data(expected.utf8).write(to: mark, options: .atomic) }
    }

    /// Lines of "sum  name", as sha256sum writes them.
    static func sum(of file: String, in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2, parts[1] == file || parts[1] == "*" + file else { continue }
            let sum = parts[0].lowercased()
            return sum.wholeMatch(of: /[0-9a-f]{64}/) == nil ? nil : sum
        }
        return nil
    }

    static func digest(_ file: URL) throws -> String {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var hash = SHA256()
        while let part = try reader.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func download(_ source: URL, to target: URL) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: source)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
            throw LibraryWriter.Failure("无法从 GitHub 下载取字幕的工具，稍后再试。")
        }
        try FileManager.default.moveItem(at: file, to: target)
    }
}
