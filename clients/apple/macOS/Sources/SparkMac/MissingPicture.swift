import Darwin
import Foundation
import SparkMobile

/// A picture that a text shows but that Spark 1.0 had not stored yet. 1.0 writes the final name into the text, keeps the
/// address in `.image-sources.json` beside it, and loads the picture when the article is opened. This does the same.
struct MissingPicture: Sendable {
    typealias Load = @Sendable (URL) async throws -> Data
    static let limit = 20 * 1024 * 1024
    private static let table = ".image-sources.json"

    let path: String, address: URL
    private let library: LocalLibrary

    /// The names that 1.0 gives to pictures of web pages.
    static func isName(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return parts.count >= 3 && parts[parts.count - 2] == "attachments" && parts.last?.wholeMatch(of: /[0-9a-f]{16}\.(?:jpg|png|gif|webp)/) != nil
    }

    /// Nil when 1.0 knows no address for it. Reads a file, so call it away from the main thread.
    init?(_ path: String, library: LocalLibrary) {
        let parts = path.split(separator: "/").map(String.init)
        guard Self.isName(path), let name = parts.last else { return nil }
        struct Table: Decodable { let images: [String: String] }
        let folder = parts.dropLast(2).joined(separator: "/")
        guard let (directory, _) = try? LibraryWriter.directory(library.location, folder + "/table.md", create: false) else { return nil }
        defer { try? directory.close() }
        guard let data = try? LibraryWriter.read(directory.fileDescriptor, Self.table, limit: 32 * 1024 * 1024),
              let text = (try? JSONDecoder().decode(Table.self, from: data))?.images[name], text.utf8.count <= 2000,
              let url = Self.allowed(text) else { return nil }
        self.path = path
        self.library = library
        address = Self.corrected(url)
    }

    /// Spark 1.0 put the number of an arXiv paper before the folder of its version in the addresses of figures:
    /// `/html/2512.00001/2512.00001v1/x.png` is `/html/2512.00001v1/x.png`.
    static func corrected(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased(),
              host == "arxiv.org" || host.hasSuffix(".arxiv.org") else { return url }
        var path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard path.count > 4, path[1] == "html", !path[2].isEmpty, path[3].hasPrefix(path[2]),
              path[3].dropFirst(path[2].count).wholeMatch(of: /v[0-9]+/) != nil else { return url }
        path.remove(at: 2)
        parts.percentEncodedPath = path.joined(separator: "/")
        return parts.url ?? url
    }

    /// Smaller covers of the same video. The largest one does not exist for every video.
    /// The address can also sit inside the picture service of a web page (`/_next/image?url=…`).
    static func fallbacks(_ url: URL) -> [URL] {
        if let thumbnail = PagePictureSource.weChatThumbnail(url) { return [thumbnail] }
        var url = url
        if url.path == "/_next/image", let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "url" })?.value.flatMap(allowed) { url = inner }
        guard ["i.ytimg.com", "img.youtube.com"].contains(url.host?.lowercased() ?? ""),
              ["maxresdefault", "sddefault"].contains(url.deletingPathExtension().lastPathComponent) else { return [] }
        return ["hqdefault", "mqdefault"].map { url.deletingLastPathComponent().appendingPathComponent($0 + "." + url.pathExtension) }
    }

    /// Always encrypted, and never a machine in the own network.
    static func allowed(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https" || parts.scheme?.lowercased() == "http" else { return nil }
        if parts.scheme?.lowercased() == "http" {
            guard parts.port == nil || parts.port == 80 else { return nil }
            parts.scheme = "https"
            parts.port = nil
        }
        guard let url = parts.url, LocalTasks.valid(url), var host = url.host?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        var number = in_addr()
        // Numbers count as addresses in many spellings, and `inet_aton` knows them all.
        guard host.contains("."), !host.contains(":"), inet_aton(host, &number) == 0,
              !["local", "localhost", "internal", "lan", "home", "arpa", "test"].contains(host.split(separator: ".").last.map(String.init)) else { return nil }
        return url
    }

    /// Whether a public name leads into the own network. A name that cannot be looked up here is left to the proxy.
    private static func isInside(_ host: String) async -> Bool {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
                hints.ai_socktype = SOCK_STREAM
                guard getaddrinfo(host, "443", &hints, &list) == 0 else { return done.resume(returning: false) }
                defer { freeaddrinfo(list) }
                var found = [Bool](), next = list
                while let entry = next?.pointee {
                    next = entry.ai_next
                    if entry.ai_family == AF_INET {
                        entry.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                            found.append(isPrivate(v4: UInt32(bigEndian: $0.pointee.sin_addr.s_addr)))
                        }
                    } else if entry.ai_family == AF_INET6 {
                        entry.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                            found.append(isPrivate(v6: withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }))
                        }
                    }
                }
                done.resume(returning: found.contains(true))
            }
        }
    }

    /// 198.18.0.0/15 is not here, because proxies on this Mac answer with it for public names.
    static func isPrivate(v4 address: UInt32) -> Bool {
        let blocks: [(UInt32, UInt32)] = [(0, 8), (0x0A00_0000, 8), (0x6440_0000, 10), (0x7F00_0000, 8), (0xA9FE_0000, 16),
                                          (0xAC10_0000, 12), (0xC0A8_0000, 16), (0xE000_0000, 3)]
        return blocks.contains { address >> (32 - $0.1) == $0.0 >> (32 - $0.1) }
    }

    static func isPrivate(v6 bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return true }
        let last = bytes[12...].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        if bytes[..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF { return isPrivate(v4: last) }
        return bytes[..<12].allSatisfy { $0 == 0 } || bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0x80 == 0x80) || bytes[0] == 0xFF
    }

    /// The stored picture, or the one from the web, which is stored first. `permits` is asked right before writing.
    func bytes(load: Load = Self.load, permits: @MainActor () -> Bool) async throws -> Data {
        if let stored = try? stored() { return stored }
        let data = try await fetch(load)
        guard data.count <= Self.limit, LibraryAsset.pictureKind(data) != nil else { throw LibraryIssue.unavailable }
        guard await permits(), !Task.isCancelled else { throw CancellationError() }
        // The reader may have stored the same picture meanwhile.
        do { try store(data) } catch { if (try? stored()) == nil { throw error } }
        return try stored()
    }

    /// Keep the legacy path even when a provider replaces the original address.
    private func fetch(_ load: Load) async throws -> Data {
        func checked(_ url: URL) async throws -> Data {
            try Task.checkCancellation()
            let data = try await load(url)
            guard data.count <= Self.limit else { throw URLError(.dataLengthExceedsMaximum) }
            guard LibraryAsset.pictureKind(data) != nil else { throw LibraryIssue.unavailable }
            return data
        }
        do { return try await checked(address) }
        catch {
            let first = error
            try Task.checkCancellation()
            let code = (first as? URLError)?.code
            if code == .cancelled || first is CancellationError { throw first }
            let weChat = PagePictureSource.weChatThumbnail(address) != nil
            if code == .badServerResponse || weChat && (code == .dataLengthExceedsMaximum || first is LibraryIssue) {
                for other in Self.fallbacks(address) {
                    try Task.checkCancellation()
                    if let data = try? await checked(other) { return data }
                }
            }
            if let id = PagePictureSource.fileID(address), let page = originalRedNote() {
                try Task.checkCancellation()
                if let html = try? await load(page),
                   let url = PagePictureSource.redNotePictures(html, at: page)["xhs/" + id],
                   url != address, let fresh = Self.allowed(url.absoluteString) {
                    return try await checked(fresh)
                }
            }
            throw first
        }
    }

    private func originalRedNote() -> URL? {
        var pages = Set<URL>()
        for article in library.articles {
            guard let page = article.meta.episodeURL ?? URL(string: article.meta.feedSource),
                  PagePictureSource.isRedNote(page), let page = Self.allowed(page.absoluteString) else { continue }
            if article.documents.contains(where: { document in
                ArticlePicture.references(in: document.markdown).contains {
                    LibraryAsset.resolve($0.link, from: document.path) == path
                }
            }) { pages.insert(page) }
            if pages.count > 1 { return nil }
        }
        return pages.first
    }

    private var note: String { (path as NSString).deletingLastPathComponent + "/picture.md" }
    private var name: String { (path as NSString).lastPathComponent }

    private func stored() throws -> Data {
        let (directory, _) = try LibraryWriter.directory(library.location, note, create: false)
        defer { try? directory.close() }
        return try LibraryWriter.read(directory.fileDescriptor, name, limit: 64 * 1024 * 1024)
    }

    /// Only ever adds a file. One that appeared meanwhile stays.
    private func store(_ data: Data) throws {
        let (directory, _) = try LibraryWriter.directory(library.location, note, create: true)
        defer { try? directory.close() }
        let temporary = ".spark2-" + UUID().uuidString + ".part"
        let fd = openat(directory.fileDescriptor, temporary, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let publication = LibraryWriter.Publication(root: library.location, path: note, parent: directory.fileDescriptor,
                                                    temp: temporary, name: name, file: file) {
            try file.seek(toOffset: 0)
            guard try file.read(upToCount: data.count + 1) == data else { throw LibraryIssue.changed }
        }
        _ = try publication.publish(using: .exclusive) {
            try file.write(contentsOf: data)
            try file.synchronize()
        }
    }

    /// Without cookies and without saying where the picture was seen.
    static let load: Load = { try await download($0, redirects: true) }
    static let loadBrandAsset: Load = { try await download($0, redirects: false) }

    private static func download(_ address: URL, redirects: Bool) async throws -> Data {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForRequest = 15
        settings.timeoutIntervalForResource = 90
        let session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var place = address
        for _ in 0..<4 {
            guard let host = place.host, await !isInside(host) else { throw URLError(.badURL) }
            var request = URLRequest(url: place)
            request.setValue(PagePictureSource.isRedNote(place) ? PagePictureSource.mobileAgent : "Spark/1.0",
                             forHTTPHeaderField: "User-Agent")
            let (stream, response) = try await session.bytes(for: request)
            guard let reply = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if redirects && [301, 302, 303, 307, 308].contains(reply.statusCode) {
                guard let next = reply.value(forHTTPHeaderField: "Location").flatMap({ URL(string: $0, relativeTo: place)?.absoluteString })
                    .flatMap(allowed) else { throw URLError(.badURL) }
                place = next
                continue
            }
            guard reply.statusCode == 200 else { throw URLError(.badServerResponse) }
            guard reply.expectedContentLength <= Int64(limit) else { throw URLError(.dataLengthExceedsMaximum) }
            var data = Data()
            for try await byte in stream {
                guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            return data
        }
        throw URLError(.httpTooManyRedirects)
    }
}

extension LibraryAsset {
    /// What the bytes are. 1.0 named some drawings `.jpg`.
    static func pictureKind(_ bytes: Data) -> String? {
        let start = Data(bytes.prefix(16))
        if start.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if start.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if start.starts(with: Data("GIF8".utf8)) { return "image/gif" }
        if start.starts(with: Data("BM".utf8)) { return "image/bmp" }
        if start.starts(with: Data("RIFF".utf8)), start.dropFirst(8).starts(with: Data("WEBP".utf8)) { return "image/webp" }
        if start.dropFirst(4).starts(with: Data("ftyp".utf8)) {
            let brand = String(decoding: start.dropFirst(8).prefix(4), as: UTF8.self)
            if brand.hasPrefix("avi") { return "image/avif" }
            return ["heic", "heix", "mif1", "msf1", "hevc"].contains(brand) ? "image/heic" : nil
        }
        let text = String(decoding: bytes.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\u{FEFF}")))
        // A page of HTML can hold a drawing as well, but does not begin with one.
        return text.firstMatch(of: /(?is)^(?:<\?xml.*?\?>|<!--.*?-->|<!DOCTYPE\s+svg.*?>|\s)*<svg[\s>]/) != nil ? "image/svg+xml" : nil
    }
}
