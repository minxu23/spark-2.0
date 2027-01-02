import Foundation
import Darwin
import CryptoKit

enum LibraryWriter {
    struct Conflict: LocalizedError {
        var errorDescription: String? { "原文件已被修改。可另存本机草稿，保留两个版本。" }
    }
    static func latest(_ root:LibraryLocation,path:String) throws -> String {
        let (dir,name)=try directory(root,path,create:false)
        defer { try? dir.close() }
        guard let text=String(data:try read(dir.fileDescriptor,name),encoding:.utf8) else {throw LibraryIssue.changed}
        return text
    }
    static func saveConflict(_ root:LibraryLocation, path:String, draft:String) throws -> String {
        let parent=(path as NSString).deletingLastPathComponent
        let title=((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let name=String(title.prefix(32))+"-本机草稿-"+UUID().uuidString.prefix(8)+".md"
        let copy=parent.isEmpty ? name : parent+"/"+name
        let header = MarkdownIdentity(draft)
        let copyText = header.id == nil ? draft : header.setting(UUID().uuidString.lowercased())
        try write(root,path:copy,text:copyText)
        return copy
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        enum SourceIssue: String, Sendable {
            case access = "youtube_access"
            case limited = "youtube_limited"
            case pending = "captions_pending"
            case incomplete = "captions_incomplete"
            case unavailable = "unavailable"
        }
        let sourceIssue: SourceIssue?
        let pauseYouTube: Bool
        /// A busy or broken server: the same thing may well work later.
        let isTransient: Bool
        init(_ reason:String, sourceIssue: SourceIssue? = nil, pauseYouTube: Bool = false, isTransient: Bool = false) {
            self.isTransient = isTransient
            self.pauseYouTube = pauseYouTube || sourceIssue == .limited
            errorDescription = reason
            self.sourceIssue = sourceIssue
        }
    }

    struct Exchange {
        let perform: (Int32, String, String) throws -> Int32

        static var disk: Exchange {
            Exchange { dir, staged, destination in
                renameatx_np(dir, staged, dir, destination, UInt32(RENAME_SWAP))
            }
        }

        static var exclusive: Exchange {
            Exchange { dir, staged, destination in
                renameatx_np(dir, staged, dir, destination, UInt32(RENAME_EXCL))
            }
        }
    }

    static func hash(_ string:String) -> String {
        SHA256.hash(data:Data(string.utf8)).map { String(format:"%02x",$0) }.joined()
    }

    static func directory(_ root:LibraryLocation, _ path:String, create:Bool) throws -> (FileHandle,String) {
        let parts = path.components(separatedBy:"/")
        guard let name = parts.last, name.lowercased().hasSuffix(".md") || name.lowercased().hasSuffix(".markdown"),
              !parts.contains(where:{ $0.isEmpty || $0.contains("\0") || LocalLibrary.excluded($0) }),
              try LibraryLocation(root.folder) == root else { throw LibraryIssue.changed }
        let fd = open(root.folder.path,O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        var dir = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var st = stat()
        guard fstat(fd,&st) == 0, UInt64(st.st_ino) == root.inode else { throw LibraryIssue.changed }
        for component in parts.dropLast() {
            let parent = dir.fileDescriptor
            if create && mkdirat(parent,component,0o700) != 0 && errno != EEXIST { throw LibraryIssue.unavailable }
            let sub = openat(parent,component,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard sub >= 0 else { throw LibraryIssue.protected }
            dir = FileHandle(fileDescriptor:sub,closeOnDealloc:true)
        }
        return (dir,name)
    }

    private static func sameIdentity(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    static func requireCurrentParent(_ root: LibraryLocation, path: String, matching parent: Int32) throws {
        // A directory descriptor still works after its directory has been moved out of the library.
        guard let (current, _) = try? directory(root, path, create: false) else { throw LibraryIssue.changed }
        defer { try? current.close() }
        var opened = stat()
        var resolved = stat()
        guard fstat(parent, &opened) == 0, fstat(current.fileDescriptor, &resolved) == 0,
              sameIdentity(opened, resolved) else { throw LibraryIssue.changed }
    }

    static func ownsStage(_ dir: Int32, _ name: String, file: Int32) -> Bool {
        var opened = stat()
        var entry = stat()
        return fstat(file, &opened) == 0 && fstatat(dir, name, &entry, AT_SYMLINK_NOFOLLOW) == 0 &&
            sameIdentity(opened, entry) && entry.st_mode & S_IFMT == S_IFREG
    }

    private static func openInput(_ dir: Int32, _ name: String) throws -> FileHandle {
        let fd = openat(dir,name,O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw LibraryIssue.changed }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Files of a library may have a second name elsewhere: Spark 1.0 links each one into its sync folder.
    /// An edit puts a new file in place, so that other name keeps the old text until 1.0 syncs again.
    static func read(_ dir:Int32,_ name:String,limit:Int=LocalLibrary.perFile) throws -> Data {
        let handle = try openInput(dir, name)
        defer { try? handle.close() }
        return try read(handle, limit: limit)
    }

    private static func read(_ handle: FileHandle, limit: Int = LocalLibrary.perFile) throws -> Data {
        var st = stat()
        guard fstat(handle.fileDescriptor,&st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_size <= limit else { throw LibraryIssue.changed }
        try handle.seek(toOffset: 0)
        let data=try handle.read(upToCount:limit+1) ?? Data()
        guard data.count==st.st_size else {throw LibraryIssue.changed}
        return data
    }

    struct Publication {
        let root: LibraryLocation
        let path: String
        let parent: Int32
        let temp: String
        let name: String
        let file: FileHandle
        let verifyContents: () throws -> Void

        private func verify(_ entry: String) throws {
            guard ownsStage(parent, entry, file: file.fileDescriptor) else { throw LibraryIssue.changed }
            try verifyContents()
            guard ownsStage(parent, entry, file: file.fileDescriptor) else { throw LibraryIssue.changed }
        }

        // Only operate through the pinned directory, never through the replacement at the old path.
        // Darwin cannot condition rename/unlink on an inode. Check again before discarding anything.
        private func rollback(replacing: Bool) {
            if replacing {
                // A concurrent edit may have been displaced instead of the original. Restore that
                // version only while both entries are stable. Never discard the displaced file.
                var displaced = stat()
                var current = stat()
                guard fstatat(parent, temp, &displaced, AT_SYMLINK_NOFOLLOW) == 0,
                      displaced.st_mode & S_IFMT == S_IFREG,
                      (try? verify(name)) != nil,
                      fstatat(parent, temp, &current, AT_SYMLINK_NOFOLLOW) == 0,
                      sameIdentity(displaced, current),
                      ownsStage(parent, name, file: file.fileDescriptor) else { return }
                _ = renameatx_np(parent, temp, parent, name, UInt32(RENAME_SWAP))
                // The deferred cleanup will recheck the returned stage, including its bytes.
            } else {
                // The old staging name may already be occupied. Isolate the candidate under
                // a fresh name and verify it again instead of unlinking a public name.
                let recovery = ".spark2-" + UUID().uuidString + ".part"
                guard (try? verify(name)) != nil,
                      renameatx_np(parent, name, parent, recovery, UInt32(RENAME_EXCL)) == 0 else { return }
                if (try? verify(recovery)) != nil {
                    _ = unlinkat(parent, recovery, 0)
                } else {
                    _ = renameatx_np(parent, recovery, parent, name, UInt32(RENAME_EXCL))
                }
            }
        }

        // False means an exclusive create lost to another writer. Only assets can reuse that file.
        func publish(using operation: Exchange, original: (file: FileHandle, bytes: Data)? = nil,
                     prepare: () throws -> Void) throws -> Bool {
            var attempted = false
            defer {
                // A failed local write may be partial. Once handed to rename, an in-place edit
                // of the same inode must survive cleanup as well.
                if ownsStage(parent, temp, file: file.fileDescriptor),
                   !attempted || (try? verify(temp)) != nil {
                    _ = unlinkat(parent, temp, 0)
                }
            }
            try prepare()
            try verify(temp)
            if let original {
                guard try read(original.file) == original.bytes else { throw Conflict() }
            }
            try requireCurrentParent(root, path: path, matching: parent)
            guard ownsStage(parent, temp, file: file.fileDescriptor) else { throw LibraryIssue.changed }
            if let original, !ownsStage(parent, name, file: original.file.fileDescriptor) {
                throw LibraryIssue.changed
            }

            attempted = true
            do {
                guard try operation.perform(parent, temp, name) == 0 else {
                    let code = errno
                    if original != nil {
                        throw Failure("无法安全交换文件。请检查磁盘权限和文件系统，草稿仍在编辑器中。")
                    }
                    if code == EEXIST { return false }
                    throw LibraryIssue.unavailable
                }
                if let original {
                    guard ownsStage(parent, temp, file: original.file.fileDescriptor),
                          (try? read(original.file)) == original.bytes else { throw Conflict() }
                }
                try verify(name)
                try requireCurrentParent(root, path: path, matching: parent)
                guard ownsStage(parent, name, file: file.fileDescriptor) else { throw LibraryIssue.changed }
                if let original, !ownsStage(parent, temp, file: original.file.fileDescriptor) {
                    throw Conflict()
                }
                return true
            } catch {
                rollback(replacing: original != nil)
                throw error
            }
        }
    }

    /// What an edit leaves in the file. The next edit has to expect exactly this.
    static func stored(_ text: String, replacing expected: String) -> String {
        MarkdownIdentity(text).preserving(MarkdownIdentity(expected))
    }

    @discardableResult static func write(_ root:LibraryLocation, path:String, text:String,
                                         expected:String? = nil, deduplicate:Bool = false,
                                         exchange: Exchange = .disk,
                                         beforePublish: () throws -> Void = {}) throws -> Bool {
        try write(root, path: path, text: text, expected: expected, deduplicate: deduplicate,
                  rename: expected == nil ? .exclusive : exchange, beforePublish: beforePublish)
    }

    @discardableResult static func write(_ root: LibraryLocation, path: String, text: String,
                                         expected: String? = nil, deduplicate: Bool = false,
                                         rename: Exchange, beforePublish: () throws -> Void = {}) throws -> Bool {
        // Keep new raw imports byte-exact. On edits protect the UUID and omitted transcript reference.
        let output = expected.map { stored(text, replacing: $0) } ?? text
        let bytes = Data(output.utf8)
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, !text.contains("\0"),
              bytes.count <= LocalLibrary.perFile else { throw Failure("正文为空或超过 8 MiB。") }
        let (dir,name) = try directory(root,path,create:expected == nil)
        defer { try? dir.close() }
        let parent = dir.fileDescriptor
        let original: (file: FileHandle, bytes: Data)?
        if let expected {
            let input = try openInput(parent, name)
            let old = Data(expected.utf8)
            guard try read(input) == old else { throw Conflict() }
            guard ownsStage(parent, name, file: input.fileDescriptor) else { throw LibraryIssue.changed }
            original = (input, old)
        } else {
            original = nil
            var st = stat()
            if fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) == 0 {
                if deduplicate && st.st_mode & S_IFMT == S_IFREG {
                    try requireCurrentParent(root, path: path, matching: parent)
                    var current = stat()
                    guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                          sameIdentity(st, current) else { throw LibraryIssue.changed }
                    return false
                }
                throw Failure("已有同名文件，请更换标题。")
            }
            guard errno == ENOENT else { throw LibraryIssue.unavailable }
        }
        defer { try? original?.file.close() }
        let temp = ".spark2-" + UUID().uuidString + ".bak"
        try requireCurrentParent(root, path: path, matching: parent)
        let fd = openat(parent,temp,O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw Failure("文件夹不可写。") }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        let publication = Publication(root: root, path: path, parent: parent, temp: temp, name: name, file: file) {
            guard try read(file) == bytes else { throw LibraryIssue.changed }
        }
        defer { try? file.close() }
        let published = try publication.publish(using: rename, original: original) {
            try file.write(contentsOf:bytes)
            try file.synchronize()
            try beforePublish()
        }
        guard published else {
            throw Failure("无法安全创建文件，请检查名称及磁盘权限。")
        }
        return true
    }

    static func document(_ title:String, kind:String, source:String, body:String, link:String = "", published:String = "",
                         transcript: String? = nil) -> String {
        func quote(_ value:String) -> String {
            String(decoding:(try? JSONEncoder().encode(value)) ?? Data(),as:UTF8.self)
                .replacingOccurrences(of:"\\/",with:"/")
        }
        let reference = transcript.map { "spark_transcript: \(quote($0))\n" } ?? ""
        let date = published.isEmpty ? "" : "published: \(quote(published))\n"
        return "---\nspark_id: \(UUID().uuidString.lowercased())\n\(reference)\(date)title: \(quote(title))\nkind: \(quote(kind))\nsource: \(quote(source))\nurl: \(quote(link))\n---\n\n# \(title)\n\n\(body)\n"
    }
}

// Only inspect top-level front matter. Keep the author's line endings, body and other fields intact.
struct MarkdownIdentity {
    private let text: String
    private var insertion: String.Index?
    private var newline = "\n"
    private var fields: [Range<String.Index>] = []
    private var transcript: String?
    private var repeatedTranscript = false
    var transcriptLine: String? { repeatedTranscript ? nil : transcript }

    init(_ text: String) {
        self.text = text
        var rest = text[...]
        if rest.first == "\u{FEFF}" { rest = rest.dropFirst() }
        guard rest.hasPrefix("---"), let separator = rest.dropFirst(3).first,
              separator.isNewline else { return }
        newline = String(separator)
        rest = rest.dropFirst(4)
        let start = rest.startIndex
        while !rest.isEmpty {
            let line = rest.prefix { !$0.isNewline }
            if line == "---" {
                insertion = start
                return
            }
            if let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                if key == "spark_id" { fields.append(line.startIndex..<line.endIndex) }
                if key == "spark_transcript" {
                    repeatedTranscript = transcript != nil
                    transcript = String(line)
                }
            }
            rest = rest[line.endIndex...].dropFirst()
        }
        fields = []
        transcript = nil
    }

    var id: String? {
        guard fields.count == 1, let field = fields.first else { return nil }
        let line = text[field]
        guard let colon = line.firstIndex(of: ":") else { return nil }
        var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if let comment = value.range(of: " #") {
            value = value[..<comment.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        if let quote = value.first, quote == "'" || quote == "\"", value.last == quote {
            value = String(value.dropFirst().dropLast())
        }
        guard value.utf8.count == 36 else { return nil }
        return UUID(uuidString: value)?.uuidString.lowercased()
    }

    func preserving(_ original: Self) -> String {
        setting(original.id, reference: transcript == nil ? original.transcript : nil)
    }

    func setting(_ identity: String?, reference: String? = nil) -> String {
        var extra = reference.map { $0 + newline } ?? ""
        let replace = identity != nil && identity != id
        guard replace || !extra.isEmpty else { return text }
        if replace, let identity { extra += "spark_id: " + identity + newline }
        guard let insertion else {
            let bom = text.first == "\u{FEFF}" ? "\u{FEFF}" : ""
            return bom + "---" + newline + extra + "---" + newline + String(text.dropFirst(bom.count))
        }
        var output = String(text[..<insertion]) + extra
        var cursor = insertion
        if replace {
            for range in fields {
                output += text[cursor..<range.lowerBound]
                cursor = text.index(after: range.upperBound)
            }
        }
        output += text[cursor...]
        return output
    }
}
