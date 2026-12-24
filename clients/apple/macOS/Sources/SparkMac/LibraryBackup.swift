import CryptoKit
import Darwin
import SwiftUI

enum LibraryBackup {
  struct Catalog: Codable {
    let version: Int
    let checksums: [String: String]
    let state: Data
    var stateHash: String?
    var standalone: Bool?
  }

  static let catalogLimit = 64 * 1024 * 1024
  static let manifest = "SparkBackup.json"
  private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
  private static let sidecars = [".tags.json", ".remarks.json", ".manifest.json", ".image-sources.json"]
  private static let sourceChanged = LibraryWriter.Failure("资料库在复制过程中发生变化，未发布副本。请重试。")
  private static let stagingChanged = LibraryWriter.Failure("暂存副本内容或清单校验失败，未发布副本。")
  private typealias CreatedEntries = [String: [String: stat]]

  private static func fileInfo(_ file: FileHandle) throws -> stat {
    var info = stat()
    guard fstat(file.fileDescriptor, &info) == 0 else { throw LibraryIssue.changed }
    return info
  }

  private static func sameIdentity(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino
  }

  private static func sameStagedIdentity(_ a: stat, _ b: stat) -> Bool {
    sameIdentity(a, b) && a.st_mode & S_IFMT == b.st_mode & S_IFMT &&
      a.st_birthtimespec.tv_sec == b.st_birthtimespec.tv_sec && a.st_birthtimespec.tv_nsec == b.st_birthtimespec.tv_nsec
  }

  private static func sameVersion(_ a: stat, _ b: stat) -> Bool {
    sameIdentity(a, b) && a.st_size == b.st_size && a.st_nlink == b.st_nlink &&
      a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
      a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
  }

  private static func openDirectory(_ name: String, in parent: FileHandle) throws -> FileHandle {
    let fd = openat(parent.fileDescriptor, name, directoryFlags)
    guard fd >= 0 else { throw LibraryIssue.changed }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private static func entryInfo(_ name: String, in parent: FileHandle) throws -> stat {
    var info = stat()
    guard fstatat(parent.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
      throw stagingChanged
    }
    return info
  }

  private static func directoryEntries(_ directory: FileHandle) throws -> [String] {
    let fd = openat(directory.fileDescriptor, ".", directoryFlags)
    guard fd >= 0 else { throw stagingChanged }
    guard let stream = fdopendir(fd) else {
      close(fd)
      throw stagingChanged
    }
    defer { closedir(stream) }
    var names: [String] = []
    while true {
      try Task.checkCancellation()
      errno = 0
      guard let entry = readdir(stream) else {
        guard errno == 0 else { throw stagingChanged }
        return names
      }
      let length = Int(entry.pointee.d_namlen)
      guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
        String(bytes: $0.prefix(length), encoding: .utf8)
      }) else { throw stagingChanged }
      if name != "." && name != ".." { names.append(name) }
    }
  }

  private static func createStagedDirectory(
    _ name: String, in parent: FileHandle, prefix: String, created: inout CreatedEntries
  ) throws -> FileHandle {
    if mkdirat(parent.fileDescriptor, name, 0o700) == 0 {
      let info = try entryInfo(name, in: parent)
      guard info.st_mode & S_IFMT == S_IFDIR else { throw stagingChanged }
      created[prefix, default: [:]][name] = info
    } else if errno != EEXIST {
      throw LibraryIssue.unavailable
    }
    guard let original = created[prefix]?[name] else { throw stagingChanged }
    let directory = try openDirectory(name, in: parent)
    guard sameStagedIdentity(original, try fileInfo(directory)) else { throw stagingChanged }
    return directory
  }

  // An unknown entry keeps its directory nonempty. Only entries created here are candidates for removal.
  private static func discardStaging(
    _ name: String, in parent: FileHandle, original: stat, prefix: String, created: CreatedEntries
  ) {
    guard let info = try? entryInfo(name, in: parent), sameStagedIdentity(info, original) else { return }
    if info.st_mode & S_IFMT == S_IFDIR {
      guard let directory = try? openDirectory(name, in: parent),
            let opened = try? fileInfo(directory), sameStagedIdentity(info, opened) else { return }
      for (child, childInfo) in created[prefix] ?? [:] {
        discardStaging(child, in: directory, original: childInfo, prefix: prefix + child + "/", created: created)
      }
    }
    guard let current = try? entryInfo(name, in: parent), sameStagedIdentity(current, original) else { return }
    let flags = info.st_mode & S_IFMT == S_IFDIR ? AT_REMOVEDIR : 0
    _ = unlinkat(parent.fileDescriptor, name, flags)
  }

  private static func checkDestination(
    _ destination: LibraryLocation, directory: FileHandle, source: stat, active: LibraryLocation?
  ) throws {
    guard try LibraryLocation(destination.folder) == destination else { throw LibraryIssue.changed }
    var cursor = directory
    var info = try fileInfo(cursor)
    // Compare directory identities so alternate spellings cannot bypass the library boundary.
    while true {
      if sameIdentity(info, source) {
        throw LibraryWriter.Failure("请选择源文件夹以外的位置。")
      }
      if let active, try isActiveDirectory(active, directory: cursor, info: info) {
        throw LibraryWriter.Failure("请在当前资料库之外恢复副本。")
      }
      let parent = try openDirectory("..", in: cursor)
      let parentInfo = try fileInfo(parent)
      if sameIdentity(parentInfo, info) { return }
      cursor = parent
      info = parentInfo
    }
  }

  private static func isActiveDirectory(_ active: LibraryLocation, directory: FileHandle, info: stat) throws -> Bool {
    guard info.st_ino == active.inode else { return false }
    guard let volume = active.volume else { return true }
    // Resolve the volume of this open ancestor even if the active library's original path has changed.
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    let url = try path.withUnsafeMutableBufferPointer { buffer in
      guard let address = buffer.baseAddress, fcntl(directory.fileDescriptor, F_GETPATH, address) == 0 else {
        throw LibraryIssue.changed
      }
      return URL(fileURLWithFileSystemRepresentation: address, isDirectory: true, relativeTo: nil)
    }
    let candidateVolume = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    var resolved = stat()
    guard let candidateVolume, lstat(url.path, &resolved) == 0, sameIdentity(resolved, info) else {
      throw LibraryIssue.changed
    }
    return candidateVolume == volume
  }

  private static func libraryFiles(_ scan: LibraryPreview, root: FileHandle) throws -> [String: UInt64] {
    var files = scan.assets.merging(scan.projects) { file, _ in file }
    let base = scan.sparkPrefix ?? ""
    var candidates = Set([base + ".tags.json", base + ".remarks.json"])
    for file in scan.files {
      try Task.checkCancellation()
      files[file.relative] = file.inode
      guard file.relative.hasPrefix(base) else { continue }
      candidates.insert(base + ".manifest.json")
      var parts = file.relative.split(separator: "/").dropLast()
      while !parts.isEmpty {
        let prefix = parts.joined(separator: "/") + "/"
        if prefix.hasPrefix(base) { candidates.formUnion([prefix + ".manifest.json", prefix + ".image-sources.json"]) }
        parts = parts.dropLast()
      }
    }
    if scan.sparkPrefix != nil {
      // These legacy pages are intentionally omitted from the reader's document scan.
      candidates.insert(base + "剪藏/索引.md")
      candidates.insert(base + "论文/索引.md")
    }
    for path in candidates {
      try Task.checkCancellation()
      guard files[path] == nil else { continue }
      let fd = openat(root.fileDescriptor, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
      if fd < 0 && errno == ENOENT { continue }
      guard fd >= 0 else { throw LibraryIssue.changed }
      defer { close(fd) }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
        throw LibraryIssue.changed
      }
      files[path] = info.st_ino
    }
    return files
  }

  private static func newFile(_ name: String, in directory: FileHandle) throws -> FileHandle {
    let fd = openat(directory.fileDescriptor, name,
                    O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw LibraryIssue.changed }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private static func openFile(
    _ path: String, inode: UInt64, in root: FileHandle, failure: LibraryWriter.Failure = sourceChanged
  ) throws -> (FileHandle, stat) {
    try Task.checkCancellation()
    let fd = openat(root.fileDescriptor, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw failure }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_ino == inode,
          (0...8_589_934_592).contains(info.st_size) else { throw failure }
    return (input, info)
  }

  private static func readDigest(
    _ input: FileHandle, version: stat, writingTo output: FileHandle? = nil,
    failure: LibraryWriter.Failure = sourceChanged
  ) throws -> String {
    var hash = SHA256()
    var remaining = version.st_size
    while remaining > 0 {
      try Task.checkCancellation()
      guard let bytes = try input.read(upToCount: Int(min(remaining, 1_048_576))), !bytes.isEmpty else {
        throw failure
      }
      remaining -= Int64(bytes.count)
      hash.update(data: bytes)
      try output?.write(contentsOf: bytes)
    }
    var after = stat()
    guard fstat(input.fileDescriptor, &after) == 0, sameVersion(version, after) else { throw failure }
    return Data(hash.finalize()).base64EncodedString()
  }

  private static func copy(
    _ path: String, version: stat, from root: FileHandle, to target: FileHandle, expected: String?,
    targetPrefix: String, created: inout CreatedEntries
  ) throws -> String {
    let parts = path.components(separatedBy: "/")
    let leaf = parts[parts.count - 1]
    let directories = parts.dropLast()
    let ext = (leaf as NSString).pathExtension.lowercased()
    guard !parts.contains(where: { $0.isEmpty || $0.contains("\0") }),
          !directories.contains(where: LocalLibrary.excluded),
          sidecars.contains(leaf) || !LocalLibrary.excluded(leaf) &&
            (LibraryAsset.types[ext] != nil || ["md", "markdown"].contains(ext) ||
             ["", "Spark/"].contains(where: { InvestmentFiles.owns(path, prefix: $0) })) else {
      throw LibraryIssue.protected
    }
    let (input, before) = try openFile(path, inode: version.st_ino, in: root)
    defer { try? input.close() }
    guard sameVersion(version, before) else { throw sourceChanged }
    var directory = target
    var prefix = targetPrefix
    for component in directories {
      directory = try createStagedDirectory(component, in: directory, prefix: prefix, created: &created)
      prefix += component + "/"
    }
    let out = try newFile(leaf, in: directory)
    defer { try? out.close() }
    created[prefix, default: [:]][leaf] = try fileInfo(out)
    let digest = try readDigest(input, version: before, writingTo: out)
    if let expected, expected != digest {
      throw LibraryWriter.Failure("文件校验失败，未载入恢复副本。")
    }
    var stamps = [before.st_atimespec, before.st_mtimespec]
    guard futimens(out.fileDescriptor, &stamps) == 0 else { throw LibraryIssue.changed }
    // Preserving the original mtime can also change the creation time on macOS.
    created[prefix, default: [:]][leaf] = try fileInfo(out)
    try out.synchronize()
    return digest
  }

  private static func verifySource(
    _ initial: LibraryPreview, root: FileHandle, versions: [String: stat], hashes: [String: String],
    catalogBytes: Data?
  ) async throws {
    for (path, version) in versions {
      let (input, current) = try openFile(path, inode: version.st_ino, in: root)
      defer { try? input.close() }
      guard sameVersion(version, current), try readDigest(input, version: current) == hashes[path] else {
        throw sourceChanged
      }
    }
    let current = try await LocalLibrary.scan(initial.location)
    guard current.skipped == 0, current.sparkPrefix == initial.sparkPrefix,
          try libraryFiles(current, root: root) == versions.mapValues(\.st_ino) else { throw sourceChanged }
    if let catalogBytes {
      guard try LibraryWriter.read(root.fileDescriptor, manifest, limit: catalogLimit) == catalogBytes else {
        throw sourceChanged
      }
    }
    // Catch changes made to an earlier file while later files were being verified.
    for (path, version) in versions {
      let (input, current) = try openFile(path, inode: version.st_ino, in: root)
      try input.close()
      guard sameVersion(version, current) else { throw sourceChanged }
    }
  }

  private static func stagedVersions(_ stage: FileHandle, created: CreatedEntries) throws -> [String: stat] {
    var versions = ["": try fileInfo(stage)]
    func collect(_ directory: FileHandle, prefix: String) throws {
      let expected = created[prefix] ?? [:]
      let names = try directoryEntries(directory)
      guard names.count == expected.count else { throw stagingChanged }
      for name in names {
        try Task.checkCancellation()
        let info = try entryInfo(name, in: directory)
        guard let original = expected[name], sameStagedIdentity(info, original) else { throw stagingChanged }
        let path = prefix + name
        if info.st_mode & S_IFMT == S_IFDIR {
          let child = try openDirectory(name, in: directory)
          guard sameVersion(info, try fileInfo(child)) else { throw stagingChanged }
          try collect(child, prefix: path + "/")
        } else {
          guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw stagingChanged }
        }
        versions[path] = info
      }
    }
    try collect(stage, prefix: "")
    return versions
  }

  static func transfer(
    from source: LibraryLocation, to parent: URL, state: Data? = nil, active: LibraryLocation? = nil,
    copyID: UUID = UUID(), afterCopy: @Sendable () throws -> Void = {},
    beforePublish: (@Sendable () throws -> Void)? = nil
  ) async throws -> (LibraryLocation, Data) {
    try Task.checkCancellation()
    guard state == nil || active == nil || active == source else { throw LibraryIssue.changed }
    let destination = try LibraryLocation(parent)
    let (sourceRoot, _) = try LibraryWriter.directory(source, "backup.md", create: false)
    let (destinationRoot, _) = try LibraryWriter.directory(destination, "backup.md", create: false)
    let sourceInfo = try fileInfo(sourceRoot)
    try checkDestination(destination, directory: destinationRoot, source: sourceInfo, active: active)
    let name = (state == nil ? "Spark 恢复 " : "Spark 备份 ") + String(copyID.uuidString.prefix(10))
    let parentFD = destinationRoot.fileDescriptor
    var existing = stat()
    guard fstatat(parentFD, name, &existing, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
      throw LibraryWriter.Failure("已有同名副本，或无法确认目标。请选择其他位置或重试。")
    }

    let scan = try await LocalLibrary.scan(source)
    guard scan.skipped == 0 else {
      throw LibraryWriter.Failure("有文件未能读取。请检查库中超过限制或无权限的文件。")
    }
    try Task.checkCancellation()
    let files = try libraryFiles(scan, root: sourceRoot)
    var versions: [String: stat] = [:]
    for (path, inode) in files {
      let (input, version) = try openFile(path, inode: inode, in: sourceRoot)
      try input.close()
      versions[path] = version
    }
    try Task.checkCancellation()
    var catalog: Catalog?
    var catalogBytes: Data?
    if let state {
      // Each digest uses 44 Base64 bytes. Reserve space for escaped slashes.
      let blank = files.mapValues { _ in String(repeating: "/", count: 44) }
      let bounds = try JSONEncoder().encode(blank).count + (state.count + 2) / 3 * 4 + 512
      guard bounds <= catalogLimit else {
        throw LibraryWriter.Failure("阅读状态与校验清单超过 64 MiB，未创建副本。")
      }
      try validateState(state)
      if !state.isEmpty { try ReadingJournal.validateBackupBindings(state, files: files) }
    } else {
      let data = try LibraryWriter.read(sourceRoot.fileDescriptor, manifest, limit: catalogLimit)
      let value = try JSONDecoder().decode(Catalog.self, from: data)
      guard (1...2).contains(value.version), Set(value.checksums.keys) == Set(files.keys) else {
        throw LibraryWriter.Failure("备份版本或文件清单不匹配。")
      }
      if value.version == 2 || value.stateHash != nil, value.stateHash != checksum(value.state) {
        throw LibraryWriter.Failure("阅读状态校验失败，未载入恢复副本。")
      }
      try validateState(value.state)
      catalog = value
      catalogBytes = data
    }

    try Task.checkCancellation()
    try checkDestination(destination, directory: destinationRoot, source: sourceInfo, active: active)
    let stagingName = ".spark-copy-" + UUID().uuidString
    guard mkdirat(parentFD, stagingName, 0o700) == 0 else { throw LibraryIssue.unavailable }
    let stagingInfo = try entryInfo(stagingName, in: destinationRoot)
    guard stagingInfo.st_mode & S_IFMT == S_IFDIR else { throw stagingChanged }
    var published = false
    var created = CreatedEntries()
    defer {
      if !published {
        discardStaging(stagingName, in: destinationRoot, original: stagingInfo, prefix: "", created: created)
      }
    }
    let staging = try openDirectory(stagingName, in: destinationRoot)
    guard sameStagedIdentity(stagingInfo, try fileInfo(staging)) else { throw stagingChanged }
    let legacyStandalone = scan.sparkPrefix != "Spark/" && files.keys.contains {
      ($0 as NSString).lastPathComponent == ".manifest.json"
    }
    let standalone = catalog.map { $0.standalone ?? legacyStandalone } ?? false
    let targetPrefix = standalone ? "Spark/" : ""
    var target = staging
    if standalone {
      target = try createStagedDirectory("Spark", in: staging, prefix: "", created: &created)
    }

    var hashes = [String: String]()
    for (path, version) in versions {
      hashes[path] = try copy(path, version: version, from: sourceRoot, to: target,
                              expected: catalog?.checksums[path], targetPrefix: targetPrefix, created: &created)
    }
    // These hashes cover the bytes actually copied, before any standalone path prefix is added.
    if let snapshot = state ?? catalog?.state, !snapshot.isEmpty {
      try ReadingJournal.validateBackupContents(snapshot, hashes: hashes)
    }
    var stagedHashes = standalone ? Dictionary(uniqueKeysWithValues: hashes.map { (targetPrefix + $0.key, $0.value) }) : hashes
    if let state {
      try Task.checkCancellation()
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.withoutEscapingSlashes]
      let data = try encoder.encode(Catalog(
        version: 2, checksums: hashes, state: state, stateHash: checksum(state), standalone: scan.sparkPrefix == ""))
      guard data.count <= catalogLimit else { throw LibraryWriter.Failure("备份清单过大。") }
      try Task.checkCancellation()
      let index = try newFile(manifest, in: staging)
      created["", default: [:]][manifest] = try fileInfo(index)
      try index.write(contentsOf: data)
      try index.synchronize()
      try index.close()
      stagedHashes[manifest] = checksum(data)
    }

    try Task.checkCancellation()
    try afterCopy()
    let snapshot = try stagedVersions(staging, created: created)
    for (path, hash) in stagedHashes {
      guard let version = snapshot[path] else { throw stagingChanged }
      let (input, current) = try openFile(path, inode: version.st_ino, in: staging, failure: stagingChanged)
      defer { try? input.close() }
      guard sameVersion(version, current),
            try readDigest(input, version: current, failure: stagingChanged) == hash else { throw stagingChanged }
    }
    try await verifySource(scan, root: sourceRoot, versions: versions, hashes: hashes, catalogBytes: catalogBytes)
    try Task.checkCancellation()
    guard try LibraryLocation(source.folder) == source else { throw LibraryIssue.changed }
    let checked = try stagedVersions(staging, created: created)
    guard checked.allSatisfy({ path, version in snapshot[path].map { sameVersion($0, version) } == true }),
          sameStagedIdentity(try entryInfo(stagingName, in: destinationRoot), stagingInfo) else { throw stagingChanged }
    try checkDestination(destination, directory: destinationRoot, source: sourceInfo, active: active)
    try beforePublish?()
    try Task.checkCancellation()
    // A picker destination can move while waiting for final authorization.
    try checkDestination(destination, directory: destinationRoot, source: sourceInfo, active: active)
    guard sameStagedIdentity(try entryInfo(stagingName, in: destinationRoot), stagingInfo)
    else { throw stagingChanged }
    guard renameatx_np(parentFD, stagingName, parentFD, name, UInt32(RENAME_EXCL)) == 0 else {
      throw LibraryWriter.Failure("无法安全发布新副本。请检查是否已有同名目标。")
    }
    published = true
    guard try LibraryLocation(destination.folder) == destination,
          sameStagedIdentity(try entryInfo(name, in: destinationRoot), stagingInfo)
    else { throw stagingChanged }
    let publishedURL = destination.folder.appendingPathComponent(name, isDirectory: true)
    let finalURL = standalone ? publishedURL.appendingPathComponent("Spark", isDirectory: true) : publishedURL
    let location = try LibraryLocation(finalURL)
    guard location.inode == (try fileInfo(target)).st_ino else { throw LibraryIssue.changed }
    return (location, catalog?.state ?? Data())
  }

  private static func checksum(_ bytes: Data) -> String {
    Data(SHA256.hash(data: bytes)).base64EncodedString()
  }

  private static func validateState(_ bytes: Data) throws {
    guard !bytes.isEmpty else { return }
    do { try ReadingJournal.validateBackupState(bytes) }
    catch { throw LibraryWriter.Failure("阅读状态格式损坏，未创建副本。") }
  }
}

struct BackupPanel: View {
  let library: LocalLibrary
  @State private var operation: Task<Void, Never>?
  @State private var message = ""
  var body: some View {
    Section("备份与恢复") {
      Text("复制库内文稿与支持的附件、研究项目、旧版标签、备注、清单和本机阅读记录。副本未加密，请妥善保管。不导出钥匙串和订阅设置。恢复写入新目录。").font(.caption)
      HStack {
        Button("创建备份…") { start(false) }.disabled(operation != nil)
        Button("恢复到新目录…") { start(true) }.disabled(operation != nil)
        if let operation {
          ProgressView().controlSize(.small)
          Button("取消") {
            operation.cancel()
            message = "正在取消…"
          }
        }
      }
      if !message.isEmpty { Text(message).textSelection(.enabled) }
    }
    .onDisappear { operation?.cancel() }
    .onChange(of: library.location) { operation?.cancel() }
    LibraryExportPanel(location: library.location).id(library.location.storageID)
  }
  private func select(_ title: String) -> URL? {
    let panel = NSOpenPanel()
    panel.message = title
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    return panel.runModal() == .OK ? panel.url : nil
  }
  private func start(_ restore: Bool) {
    guard operation == nil else { return }
    let source = restore ? select("选择 Spark 备份文件夹") : nil
    if restore && source == nil { return }
    guard let parent = select("选择新副本的存放位置") else { return }
    message = ""
    operation = Task {
      defer { operation = nil }
      do {
        let out = try await Self.transferSelection(from: source, to: parent, active: library.location)
        // Once published, finish restoring the reading state for that copy.
        if restore && !out.1.isEmpty { try ReadingJournal.importState(out.1, into: out.0) }
        message = "已完成　" + out.0.folder.path
        if !Task.isCancelled { NSWorkspace.shared.activateFileViewerSelecting([out.0.folder]) }
      } catch is CancellationError {
        message = "已取消。未发布副本。"
      } catch { message = "未完成。" + error.localizedDescription }
    }
  }

  nonisolated private static func transferSelection(
    from backup: URL?, to parent: URL, active: LibraryLocation
  ) async throws -> (LibraryLocation, Data) {
    try Task.checkCancellation()
    if let backup {
      return try await LibraryBackup.transfer(from: LibraryLocation(backup), to: parent, active: active)
    }
    let state = try ReadingJournal.exportState(active)
    return try await LibraryBackup.transfer(from: active, to: parent, state: state, active: active)
  }
}
