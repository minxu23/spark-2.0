import CryptoKit
import Darwin
import Foundation

/// v1 sends an entire attachment list when the field is present. Names are labels.
struct ServiceAttachments: Sendable {
    static let maximumCount = 32
    static let maximumBytes = 10 * 1024 * 1024
    /// The limit of services that do not state one.
    static let formerBytes = 4 * 1024 * 1024
    static let empty = ServiceAttachments(items:[],isLocalSelection:true)

    struct Wire: Decodable, Sendable {
        let name: String
        let data: String
        let sha256: String
    }

    struct Item: Identifiable, Sendable {
        var id: Data { Data(name.utf8) }
        var label: String {
            name.unicodeScalars.map {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? "�" : String($0)
            }.joined()
        }
        let name: String
        let bytes: Data
        let sha256: String
    }

    enum Rejection: LocalizedError {
        case capacity, name, invalidData, checksum, unsafeFile, photo

        var errorDescription: String? {
            switch self {
            case .capacity: "图片和附件最多 32 件，合计不能超过这个服务的上限。请去掉一些。"
            case .name: "附件名称无效或重复。请核对文件名。"
            case .invalidData: "服务返回了无效附件，或所选附件为空。"
            case .checksum: "附件 SHA-256 校验失败。请重新预览。"
            case .unsafeFile: "请选取普通文件。文件可能已被替换，或位于受保护的位置。"
            case .photo: "有照片无法读取，不能转成 JPEG。请换一张，或关闭转换后发送原件。"
            }
        }
    }

    let items: [Item]
    let isLocalSelection: Bool
    var byteCount: Int { items.reduce(0) { $0 + $1.bytes.count } }
    var fingerprint: String {
        LibraryWriter.hash(items.map { "\($0.name.utf8.count):\($0.name)\($0.sha256)" }.joined())
    }
    var payload: [[String:String]] {
        items.map { ["name":$0.name, "data":$0.bytes.base64EncodedString(), "sha256":$0.sha256] }
    }

    private init(items: [Item], isLocalSelection: Bool) {
        self.items = items.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
        self.isLocalSelection = isLocalSelection
    }

    init(received: [Wire]) throws {
        try Self.validateNames(received.map(\.name))
        var remaining = Self.maximumBytes
        var verified = [Item]()
        for wire in received {
            guard wire.data.utf8.count <= ((remaining + 2) / 3) * 4 else { throw Rejection.capacity }
            guard let bytes = Data(base64Encoded:wire.data), !bytes.isEmpty else { throw Rejection.invalidData }
            guard bytes.count <= remaining else { throw Rejection.capacity }
            let checksum = Self.hash(bytes)
            guard checksum == wire.sha256 else { throw Rejection.checksum }
            verified.append(Item(name:wire.name, bytes:bytes, sha256:checksum))
            remaining -= bytes.count
        }
        self.init(items:verified,isLocalSelection:false)
    }

    init(selected urls: [URL]) throws {
        try Self.validateNames(urls.map(\.lastPathComponent))
        var remaining = Self.maximumBytes
        var selected = [Item]()
        for url in urls {
            let bytes = try Self.readSelection(url, limit: remaining)
            selected.append(Item(name:url.lastPathComponent, bytes:bytes, sha256:Self.hash(bytes)))
            remaining -= bytes.count
        }
        self.init(items:selected,isLocalSelection:true)
    }

    init(prepared files: [(name: String, bytes: Data)]) throws {
        try Self.validateNames(files.map(\.name))
        guard files.reduce(0, { $0 + $1.bytes.count }) <= Self.maximumBytes else { throw Rejection.capacity }
        self.init(items:files.map { Item(name:$0.name, bytes:$0.bytes, sha256:Self.hash($0.bytes)) },isLocalSelection:true)
    }

    private static func validateNames(_ names: [String]) throws {
        guard names.count <= maximumCount else { throw Rejection.capacity }
        var seen = Set<Data>()
        for name in names {
            let folded = name.folding(options:.caseInsensitive, locale:Locale(identifier:"en_US_POSIX"))
            guard name.unicodeScalars.count <= 180, !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  name.utf8.first != 46, !name.utf8.contains(where:{ [0, 47, 58, 92].contains($0) }),
                  seen.insert(Data(folded.utf8)).inserted else { throw Rejection.name }
        }
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }

    static func readSelection(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL, !url.pathComponents.contains(where:LocalLibrary.excluded) else {
            throw Rejection.unsafeFile
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let path = try physicalSelectionPath(url.path)
        let flags = O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
        let fd = open(path,flags)
        guard fd >= 0 else { throw Rejection.unsafeFile }
        let input = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? input.close() }
        var before = stat()
        guard fstat(fd,&before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
              !isFinderAlias(fd) else {
            throw Rejection.unsafeFile
        }
        guard before.st_size <= limit else { throw Rejection.capacity }
        guard before.st_size > 0, let bytes = try input.read(upToCount:limit + 1) else {
            throw Rejection.invalidData
        }
        let current = open(path,flags)
        guard current >= 0 else { throw Rejection.unsafeFile }
        defer { close(current) }
        var after = stat()
        guard bytes.count == before.st_size, fstat(current,&after) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Rejection.unsafeFile }
        return bytes
    }

    private static func physicalSelectionPath(_ path: String) throws -> String {
        for alias in ["/var","/tmp","/etc"] where path.hasPrefix(alias + "/") {
            let systemPath = "/private" + alias
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath:alias)
            guard target == systemPath || target == String(systemPath.dropFirst()) else { throw Rejection.unsafeFile }
            return "/private" + path
        }
        return path
    }

    private static func isFinderAlias(_ fd: Int32) -> Bool {
        // FinderInfo stores the alias bit (0x8000) in its two-byte big-endian flags field at offset 8.
        var info = [UInt8](repeating:0,count:32)
        let count = info.withUnsafeMutableBytes {
            fgetxattr(fd,"com.apple.FinderInfo",$0.baseAddress,$0.count,0,0)
        }
        return count == info.count && info[8] & 0x80 != 0
    }

    struct Bundle: Codable, Sendable {
        struct File: Codable, Sendable {
            let name: String
            let size: Int
            let sha256: String
        }
        let folder: String
        let files: [File]

        fileprivate func check(_ fd: Int32) throws {
            for file in files {
                guard (1...ServiceAttachments.maximumBytes).contains(file.size),
                      !file.name.contains("/"), !file.name.hasPrefix("."),
                      let bytes = try? LibraryWriter.read(fd,file.name,limit:file.size),
                      bytes.count == file.size, ServiceAttachments.hash(bytes) == file.sha256 else {
                    throw LibraryWriter.Conflict()
                }
            }
        }

        func check(in root: LibraryLocation, beside path: String) throws {
            let (parent, _) = try LibraryWriter.directory(root,path,create:false)
            defer { try? parent.close() }
            let directory = try openBundle(in:parent.fileDescriptor)
            defer { try? directory.close() }
            try check(directory.fileDescriptor)
            try LibraryWriter.requireCurrentParent(root,path:path,matching:parent.fileDescriptor)
            guard Self.isDirectory(parent.fileDescriptor,folder,matching:directory.fileDescriptor) else {
                throw LibraryWriter.Conflict()
            }
        }

        fileprivate func openBundle(in parent: Int32) throws -> FileHandle {
            guard folder.wholeMatch(of:/附件-[a-f0-9]{64}/) != nil else { throw LibraryWriter.Conflict() }
            let fd = openat(parent,folder,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { throw LibraryWriter.Conflict() }
            return FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        }

        fileprivate static func isDirectory(_ parent: Int32, _ name: String, matching fd: Int32) -> Bool {
            var expected = stat()
            var actual = stat()
            return fstat(fd,&expected) == 0 && fstatat(parent,name,&actual,AT_SYMLINK_NOFOLLOW) == 0 &&
                actual.st_mode & S_IFMT == S_IFDIR && expected.st_dev == actual.st_dev && expected.st_ino == actual.st_ino
        }
    }

    func bundle(beside path: String) -> Bundle? {
        guard !items.isEmpty else { return nil }
        let folder = "附件-" + LibraryWriter.hash(path + ":" + fingerprint)
        let files = items.enumerated().map { index,item in
            let name = item.name as NSString
            let stem = name.deletingPathExtension.unicodeScalars.prefix(40).map {
                CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? String($0) : "-"
            }.joined()
            let ext = name.pathExtension.lowercased()
            // Keep known reader formats and common inert file types. Other labels are listed in the note.
            let suffix = LibraryAsset.types[ext] != nil || ["txt","csv","json","zip","docx","xlsx","pptx"].contains(ext)
                ? ext : "bin"
            return Bundle.File(name:"\(index + 1)-\(stem).\(suffix)", size:item.bytes.count, sha256:item.sha256)
        }
        return Bundle(folder:folder,files:files)
    }

    /// Points the pictures of a downloaded text to the files stored beside it.
    func placing(_ body: String, in bundle: Bundle?) -> String {
        guard let bundle else { return body }
        let files = Dictionary(zip(items.map(\.name),bundle.files.map(\.name)),uniquingKeysWith:{ first,_ in first })
        return ArticlePicture.rewriting(body) { reference in
            AttachmentText.name(reference.link).flatMap { files[$0] }.map { "![\(reference.label)](<\(bundle.folder)/\($0)>)" }
        }
    }

    func markdown(for bundle: Bundle) -> String {
        let rows = zip(items,bundle.files).map { item,file in
            let name = item.label.unicodeScalars.map { "&#\($0.value);" }.joined()
            let target = bundle.folder + "/" + file.name
            return "- [\(name)](<\(target)>) · \(file.size) 字节"
        }
        return "\n\n## 服务同步附件\n\n" + rows.joined(separator:"\n") + "\n"
    }

    /// Publish the entire verified directory in one rename. The Markdown is the commit point.
    /// An unused complete bundle can be reused on retry if writing the Markdown was interrupted.
    func publish(_ bundle: Bundle, in root: LibraryLocation, beside path: String) throws {
        let (directory, _) = try LibraryWriter.directory(root,path,create:true)
        defer { try? directory.close() }
        let parent = directory.fileDescriptor
        var entry = stat()
        if fstatat(parent,bundle.folder,&entry,AT_SYMLINK_NOFOLLOW) == 0 {
            try bundle.check(in:root,beside:path)
            return
        }
        guard errno == ENOENT else { throw LibraryIssue.unavailable }
        let temporary = ".spark2-" + UUID().uuidString + ".part"
        try LibraryWriter.requireCurrentParent(root,path:path,matching:parent)
        guard mkdirat(parent,temporary,0o700) == 0 else { throw LibraryIssue.unavailable }
        let fd = openat(parent,temporary,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw LibraryIssue.changed }
        let stage = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        var stagedFiles = [(String,FileHandle)]()
        defer {
            if Bundle.isDirectory(parent,temporary,matching:fd) {
                for (name,file) in stagedFiles where LibraryWriter.ownsStage(fd,name,file:file.fileDescriptor) {
                    _ = unlinkat(fd,name,0)
                }
                if Bundle.isDirectory(parent,temporary,matching:fd) { _ = unlinkat(parent,temporary,AT_REMOVEDIR) }
            }
            for (_,file) in stagedFiles { try? file.close() }
            try? stage.close()
        }
        for (item,file) in zip(items,bundle.files) {
            try Task.checkCancellation()
            let output = openat(fd,file.name,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC,0o600)
            guard output >= 0 else { throw LibraryIssue.changed }
            let handle = FileHandle(fileDescriptor:output, closeOnDealloc:true)
            stagedFiles.append((file.name,handle))
            try handle.write(contentsOf:item.bytes)
            try handle.synchronize()
        }
        try bundle.check(fd)
        try LibraryWriter.requireCurrentParent(root,path:path,matching:parent)
        guard Bundle.isDirectory(parent,temporary,matching:fd) else { throw LibraryIssue.changed }
        if renameatx_np(parent,temporary,parent,bundle.folder,UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST else { throw LibraryIssue.unavailable }
        }
        try bundle.check(in:root,beside:path)
    }
}
