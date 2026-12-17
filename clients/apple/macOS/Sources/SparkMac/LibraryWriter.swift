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
        try write(root,path:copy,text:draft)
        return copy
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason:String) { errorDescription = reason }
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

    static func read(_ dir:Int32,_ name:String,limit:Int=LocalLibrary.perFile) throws -> Data {
        let fd = openat(dir,name,O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw LibraryIssue.changed }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size <= limit else { throw LibraryIssue.changed }
        let data=try handle.read(upToCount:limit+1) ?? Data()
        guard data.count==st.st_size else {throw LibraryIssue.changed}
        return data
    }

    // 同目录原子交换，旧文件完整保留。并发变化时不将新版覆盖到外部修改上。
    @discardableResult static func write(_ root:LibraryLocation, path:String, text:String,
                                         expected:String? = nil, deduplicate:Bool = false) throws -> Bool {
        let bytes = Data(text.utf8)
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, !text.contains("\0"),
              bytes.count <= LocalLibrary.perFile else { throw Failure("正文为空或超过 8 MiB。") }
        let (dir,name) = try directory(root,path,create:expected == nil)
        defer { try? dir.close() }
        let parent = dir.fileDescriptor
        let conflict = Conflict()
        if let expected {
            guard try read(parent,name) == Data(expected.utf8) else { throw conflict }
        } else {
            var st = stat()
            if fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) == 0 {
                if deduplicate && st.st_mode & S_IFMT == S_IFREG { return false }
                throw Failure("已有同名文件，请更换标题。")
            }
        }
        let temp = ".spark2-" + UUID().uuidString + ".bak"
        let fd = openat(parent,temp,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw Failure("文件夹不可写。") }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try file.write(contentsOf:bytes)
        try file.synchronize()
        try file.close()
        guard try LibraryLocation(root.folder) == root else { throw LibraryIssue.changed }
        if let expected {
            let old = Data(expected.utf8)
            guard try read(parent,name) == old else { throw conflict }
            guard renameatx_np(parent,temp,parent,name,UInt32(RENAME_SWAP)) == 0 else {
                throw Failure("无法安全交换文件。请检查磁盘权限和文件系统，草稿仍在编辑器中。")
            }
            guard (try? read(parent,temp)) == old else {
                if (try? read(parent,name)) == bytes { _ = renameatx_np(parent,temp,parent,name,UInt32(RENAME_SWAP)) }
                throw conflict
            }
        } else if renameatx_np(parent,temp,parent,name,UInt32(RENAME_EXCL)) != 0 {
            throw Failure("无法安全创建文件，请检查名称及磁盘权限。")
        }
        return true
    }

    static func path(_ library:LocalLibrary, kind:String, title:String, key:String = UUID().uuidString) -> String {
        let safe = title.components(separatedBy:CharacterSet(charactersIn:"/:\r\n\0")).joined(separator:"-")
        let folder = kind == "报告" && library.prefix == "Spark/" ? "output/复盘/" :
            library.prefix + (kind == "随手记" ? "笔记" : kind) + "/"
        return folder + String(hash(key).prefix(16)) + " " + String(safe.prefix(40)) + ".md"
    }
    static func document(_ title:String, kind:String, source:String, body:String, link:String = "", published:String = "") -> String {
        func quote(_ value:String) -> String {
            String(decoding:(try? JSONEncoder().encode(value)) ?? Data(),as:UTF8.self)
                .replacingOccurrences(of:"\\/",with:"/")
        }
        let date = published.isEmpty ? "" : "published: \(quote(published))\n"
        return "---\n\(date)title: \(quote(title))\nkind: \(quote(kind))\nsource: \(quote(source))\nurl: \(quote(link))\n---\n\n# \(title)\n\n\(body)\n"
    }
}
