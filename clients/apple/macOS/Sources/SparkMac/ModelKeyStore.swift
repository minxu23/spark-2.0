import Foundation
import Darwin

enum ModelKeySource: String, CaseIterable {
    case automatic, file, environment, keychain
}

/// Only the provider's source selection belongs in preferences.
struct ModelKeyStore {
    struct ExistingFile: Error {}
    private let provider: ModelService
    private let home: URL
    private let namespace: String
    private let defaults: UserDefaults
    private let environment: (String) -> String?

    init(_ provider: ModelService,
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         defaults: UserDefaults = .standard,
         base: String? = nil,
         environment: @escaping (String) -> String? = { ProcessInfo.processInfo.environment[$0] }) {
        self.provider = provider
        self.home = home
        self.defaults = defaults
        self.environment = environment
        let address = base ?? defaults.string(forKey: CompatibleEndpoint.preference) ?? ""
        let id = (try? CompatibleEndpoint.validate(address)).map(LibraryWriter.hash) ?? ""
        namespace = provider == .compatible ? id : provider.rawValue
    }

    var preferenceKey: String { "model.keySource." + namespace }
    private var name: String { namespace.lowercased() + ".key" }
    var fileLabel: String { "~/.spark/keys/" + name }
    var environmentName: String { provider == .compatible ? "SPARK_COMPATIBLE_" + namespace.uppercased() + "_API_KEY" : provider.rawValue.uppercased() + "_API_KEY" }
    private var unsafe: LibraryWriter.Failure {
        .init("无法安全访问 \(fileLabel)。请检查所有者和权限，keys 目录需为 700，文件需为 600，请勿使用链接或额外访问权限。")
    }
    private func validated(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096,
              value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw LibraryWriter.Failure("密钥为空、过长或包含非法字符，请检查所选来源。")
        }
        return value
    }

    private func resolve(_ source: ModelKeySource) throws -> (ModelKeySource, String) {
        guard !namespace.isEmpty else { throw LibraryWriter.Failure("请先保存有效的接口地址。") }
        guard provider != .local else { throw LibraryWriter.Failure("Ollama 无需密钥。") }
        if source == .automatic || source == .file {
            if let key = try withKeys(create: false, { try readFile($0) }) { return (.file,key) }
            if source == .file { throw LibraryWriter.Failure("未找到 \(fileLabel)。") }
        }
        if source == .automatic || source == .environment {
            if let key = environment(environmentName) { return (.environment,try validated(key)) }
            if source == .environment { throw LibraryWriter.Failure("未设置 \(environmentName)。") }
        }
        if source == .keychain { throw LibraryWriter.Failure("钥匙串已停用，请选择密钥文件或环境变量。") }
        throw LibraryWriter.Failure("未找到密钥，请配置密钥文件或环境变量。")
    }

    func activeSource(_ source: ModelKeySource) throws -> ModelKeySource { try resolve(source).0 }

    var selectedSource: ModelKeySource? {
        let raw = defaults.object(forKey: preferenceKey) ?? ModelKeySource.automatic.rawValue
        guard let raw = raw as? String else { return nil }
        return ModelKeySource(rawValue: raw)
    }

    func secret() throws -> String {
        guard let source = selectedSource else { throw LibraryWriter.Failure("请重新选择密钥来源。") }
        let (_, value) = try resolve(source)
        return value
    }

    func save(_ value: String, to source: ModelKeySource, replace: Bool) throws {
        guard !namespace.isEmpty else { throw LibraryWriter.Failure("请先保存有效的接口地址。") }
        guard provider != .local else { throw LibraryWriter.Failure("Ollama 无需密钥。") }
        let key = try validated(value)
        switch source {
        case .file:
            try withKeys(create: true) { dir in
                try writeFile(key, dir:dir, replace:replace)
                return true
            }
        default: throw LibraryWriter.Failure("请选择密钥文件后保存。")
        }
    }

    func remove(from source: ModelKeySource) throws {
        guard !namespace.isEmpty, provider != .local, selectedSource == source else { throw unsafe }
        switch source {
        case .file:
            let moved = try withKeys(create:false) { dir -> Bool? in
                guard let (fd, _) = try existingFile(dir) else { throw unsafe }
                defer { close(fd) }
                let url = home.appendingPathComponent(".spark/keys").appendingPathComponent(name)
                var disk = stat(), opened = stat()
                guard lstat(url.path,&disk) == 0, fstat(fd,&opened) == 0,
                      disk.st_dev == opened.st_dev, disk.st_ino == opened.st_ino else { throw unsafe }
                try FileManager.default.trashItem(at:url,resultingItemURL:nil)
                return true
            }
            guard moved == true else { throw unsafe }
        default: throw unsafe
        }
    }

    private func requirePrivate(_ fd: Int32, directory: Bool) throws -> stat {
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              info.st_mode & 0o7777 == (directory ? 0o700 : 0o600),
              directory || info.st_nlink == 1 else { throw unsafe }
        try rejectACL(fd)
        return info
    }

    private func rejectACL(_ fd: Int32) throws {
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            throw unsafe
        }
        guard errno == ENOENT else { throw unsafe }
    }

    @discardableResult
    private func withKeys<T>(create: Bool, _ action: (Int32) throws -> T?) throws -> T? {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var dir = open(home.path,flags)
        guard dir >= 0 else { throw unsafe }
        defer { close(dir) }
        for component in [".spark","keys"] {
            if create && mkdirat(dir,component,0o700) != 0 && errno != EEXIST { throw unsafe }
            let child = openat(dir,component,flags)
            if child < 0 {
                if !create && errno == ENOENT { return nil }
                throw unsafe
            }
            close(dir)
            dir = child
            if component == ".spark" { try rejectACL(dir) }
            var info = stat()
            guard fstat(dir,&info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw unsafe }
        }
        _ = try requirePrivate(dir,directory:true)
        return try action(dir)
    }

    private func existingFile(_ dir: Int32) throws -> (fd: Int32, size: off_t)? {
        var info = stat()
        if fstatat(dir,name,&info,AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw unsafe
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw unsafe }
        let fd = openat(dir,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd >= 0 else { throw unsafe }
        do {
            let opened = try requirePrivate(fd,directory:false)
            guard opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else { throw unsafe }
            return (fd, opened.st_size)
        } catch { close(fd); throw error }
    }

    private func readFile(_ dir: Int32) throws -> String? {
        guard let (fd, size) = try existingFile(dir) else { return nil }
        defer { close(fd) }
        guard size > 0, size <= 4098 else { throw LibraryWriter.Failure("密钥文件为空或过大。") }
        var buffer = [UInt8](repeating:0,count:Int(size)+1)
        guard read(fd,&buffer,Int(size)+1) == size,
              let raw = String(bytes:buffer.prefix(Int(size)),encoding:.utf8) else { throw unsafe }
        return try validated(raw)
    }

    private func writeFile(_ key:String, dir:Int32, replace:Bool) throws {
        if !replace, let old = try existingFile(dir) {
            close(old.fd)
            throw ExistingFile()
        }
        let temp = ".pending-" + UUID().uuidString
        let fd = openat(dir,temp,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw unsafe }
        defer { close(fd); unlinkat(dir,temp,0) }
        _ = try requirePrivate(fd,directory:false)
        let bytes = Array((key+"\n").utf8)
        guard bytes.withUnsafeBytes({ write(fd,$0.baseAddress,$0.count) }) == bytes.count,
              fsync(fd) == 0 else { throw unsafe }
        if let old = try existingFile(dir) {
            close(old.fd)
            guard replace else { throw ExistingFile() }
            guard renameat(dir,temp,dir,name) == 0 else { throw unsafe }
        } else {
            guard renameatx_np(dir,temp,dir,name,UInt32(RENAME_EXCL)) == 0 else { throw unsafe }
        }
    }
}
