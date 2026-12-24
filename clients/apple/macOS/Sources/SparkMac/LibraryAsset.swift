import Foundation
import Darwin

/// 引用只在用户确认过的文件集合中解析。绝不按网页传来的路径直接打开文件。
struct LibraryAsset: Sendable {
    static let types = [
        "jpg":"image/jpeg","jpeg":"image/jpeg","png":"image/png","gif":"image/gif",
        "webp":"image/webp","avif":"image/avif","heic":"image/heic","bmp":"image/bmp",
        "pdf":"application/pdf","mp3":"audio/mpeg","wav":"audio/wav","m4a":"audio/mp4",
        "aac":"audio/aac","ogg":"audio/ogg","flac":"audio/flac","mp4":"video/mp4",
        "mpeg":"audio/mpeg","mpga":"audio/mpeg","opus":"audio/ogg","aif":"audio/aiff","aiff":"audio/aiff","amr":"audio/amr",
        "m4v":"video/mp4","mov":"video/quicktime","webm":"video/webm",
        "vtt":"text/vtt","srt":"application/x-subrip","txt":"text/plain"
    ]
    /// Servers have several names for the same kind of audio.
    static func commonType(_ mime: String) -> String {
        ["audio/mp3":"audio/mpeg","audio/x-mp3":"audio/mpeg","audio/mpeg3":"audio/mpeg","audio/x-mpeg":"audio/mpeg",
         "audio/x-m4a":"audio/mp4","audio/m4a":"audio/mp4","audio/x-wav":"audio/wav","audio/wave":"audio/wav","audio/vnd.wave":"audio/wav",
         "audio/x-aac":"audio/aac","audio/aacp":"audio/aac","audio/opus":"audio/ogg","audio/x-flac":"audio/flac",
         "audio/x-aiff":"audio/aiff"][mime.lowercased()] ?? mime.lowercased()
    }
    let path: String
    let mime: String
    let location: LibraryLocation
    let inode: UInt64
    static func resolve(_ link: String, from source: String) -> String? {
        let raw = link.prefix { $0 != "#" && $0 != "?" }
        guard let decoded = String(raw).removingPercentEncoding, !decoded.isEmpty,
              !decoded.contains(":"), !decoded.contains("\\"), !decoded.hasPrefix("/"),
              !decoded.contains("\0") else { return nil }
        var dirs = source.split(separator: "/").dropLast().map(String.init)
        for chunk in decoded.split(separator: "/") {
            if chunk == "." { continue }
            if chunk == ".." {
                guard dirs.popLast() != nil else { return nil }
            } else {
                guard !LocalLibrary.excluded(String(chunk)) else { return nil }
                dirs.append(String(chunk))
            }
        }
        return dirs.joined(separator: "/")
    }

    func openVerified(limit: Int64) throws -> (FileHandle,Int64) {
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        let root = open(location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw LibraryIssue.unavailable }
        defer { close(root) }
        var st = stat()
        guard fstat(root, &st) == 0, UInt64(st.st_ino) == location.inode else { throw LibraryIssue.changed }
        let fd = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, UInt64(st.st_ino) == inode,
              st.st_size > 0, st.st_size <= limit else { throw LibraryIssue.changed }
        return (handle,st.st_size)
    }

    func read() async throws -> Data {
        let limit = 64 * 1024 * 1024
        let (handle,_) = try openVerified(limit: Int64(limit))
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: limit + 1),
              bytes.count <= limit else { throw LibraryIssue.changed }
        return bytes
    }
}

extension LocalLibrary {
    func asset(_ path: String) -> LibraryAsset? {
        guard let mime = LibraryAsset.types[(path as NSString).pathExtension.lowercased()] else { return nil }
        if let inode = assets[path] { return LibraryAsset(path: path, mime: mime, location: location, inode: inode) }
        // The reader may have stored this picture since the library was read.
        var info = stat()
        guard MissingPicture.isName(path), lstat(location.folder.appendingPathComponent(path).path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return nil }
        return LibraryAsset(path: path, mime: mime, location: location, inode: UInt64(info.st_ino))
    }

    func linkedDocument(_ link: String, from source: String) -> (Article, Int)? {
        guard let path = LibraryAsset.resolve(link, from: source) else { return nil }
        let candidates = [path, path + ".md"]
        let base = (path as NSString).lastPathComponent
        var fallback: [(Article, Int)] = []
        for item in articles {
            for (i, doc) in item.documents.enumerated() {
                if candidates.contains(doc.path) { return (item, i) }
                let name = (doc.path as NSString).lastPathComponent
                if name == base || name == base + ".md" { fallback.append((item, i)) }
            }
        }
        return !link.contains("/") && fallback.count == 1 ? fallback.first : nil
    }
}
