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
  static let catalogLimit=64*1024*1024
  static let manifest = "SparkBackup.json"
  static let sidecars: Set<String> = [".tags.json", ".remarks.json", ".manifest.json"]
  static func sidecarFiles(_ scan: LibraryPreview) throws -> [String: UInt64] {
    let base = scan.sparkPrefix ?? ""
    var candidates = Set([base + ".tags.json", base + ".remarks.json"])
    for file in scan.files where file.relative.hasPrefix(base) {
      var bits = file.relative.split(separator: "/").dropLast()
      while !bits.isEmpty {
        let path = bits.joined(separator: "/") + "/"
        if path.hasPrefix(base) { candidates.insert(path + ".manifest.json") }
        bits = bits.dropLast()
      }
    }
    let root = open(scan.location.folder.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC)
    guard root >= 0 else { throw LibraryIssue.changed }
    defer { close(root) }
    var result = [String: UInt64]()
    for path in candidates {
      let fd = openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
      if fd < 0 && errno == ENOENT { continue }
      guard fd >= 0 else { throw LibraryIssue.changed }
      defer { close(fd) }
      var statInfo = stat()
      guard fstat(fd, &statInfo) == 0, statInfo.st_mode & S_IFMT == S_IFREG, statInfo.st_nlink == 1
      else { throw LibraryIssue.changed }
      result[path] = statInfo.st_ino
    }
    return result
  }
  static func copy(_ input: LibraryAsset, to target: LibraryLocation, expected: String?) throws
    -> String
  {
    let ext = (input.path as NSString).pathExtension.lowercased()
    let leaf = (input.path as NSString).lastPathComponent
    guard
      sidecars.contains(leaf) || LibraryAsset.types[ext] != nil || ["md", "markdown"].contains(ext)
    else {
      throw LibraryIssue.protected
    }
    let (source, length) = try input.openVerified(limit: 8_589_934_592)
    defer { try? source.close() }
    let directoryPath = String(input.path.dropLast(leaf.count)) + "target.md"
    let (parent, _) = try LibraryWriter.directory(target, directoryPath, create: true)
    defer { try? parent.close() }
    let fd = openat(
      parent.fileDescriptor, leaf, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw LibraryIssue.changed }
    let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? out.close() }
    var hash = SHA256()
    var remaining = length
    while remaining > 0 {
      try Task.checkCancellation()
      guard let bytes = try source.read(upToCount: Int(min(remaining, 1_048_576))), !bytes.isEmpty
      else { throw LibraryIssue.changed }
      remaining -= Int64(bytes.count)
      hash.update(data: bytes)
      try out.write(contentsOf: bytes)
    }
    var info = stat()
    guard fstat(source.fileDescriptor, &info) == 0 else {throw LibraryIssue.changed}
    var stamps = [info.st_atimespec,info.st_mtimespec]
    guard futimens(out.fileDescriptor,&stamps) == 0 else {throw LibraryIssue.changed}
    try out.synchronize()
    let digest = Data(hash.finalize()).base64EncodedString()
    if let expected, expected != digest { throw LibraryWriter.Failure("文件校验失败，未载入恢复副本。") }
    return digest
  }
  static func transfer(from source: LibraryLocation, to parent: URL, state: Data? = nil, active: LibraryLocation? = nil)
    async throws -> (LibraryLocation, Data)
  {
    guard try LibraryLocation(source.folder) == source,
          state == nil || active == nil || active == source else {throw LibraryIssue.changed}
    let destination = try LibraryLocation(parent)
    guard !destination.folder.pathComponents.starts(with: source.folder.pathComponents) else {
      throw LibraryWriter.Failure("请选择源文件夹以外的位置。")
    }
    if let active, destination.folder.pathComponents.starts(with:active.folder.pathComponents) {
      throw LibraryWriter.Failure("请在当前资料库之外恢复副本。")
    }
    let restore = state == nil
    let url = destination.folder.appendingPathComponent(
      (restore ? "Spark 恢复 " : "Spark 备份 ") + String(UUID().uuidString.prefix(10)))
    let scan = try await LocalLibrary.scan(source)
    guard scan.skipped == 0 else { throw LibraryWriter.Failure("有文件未能读取。请检查库中超过限制或无权限的文件。") }
    var files = scan.assets
    files.merge(try sidecarFiles(scan)) { a, _ in a }
    for entry in scan.files { files[entry.relative] = entry.inode }
    if let state {
      // Each 32-byte digest uses 44 Base64 bytes. Reserve space for escaped slashes.
      let blank=Dictionary(uniqueKeysWithValues:files.keys.map{($0,String(repeating:"/",count:44))})
      let bounds=try JSONEncoder().encode(blank).count + (state.count+2)/3*4 + 512
      guard bounds <= catalogLimit else {throw LibraryWriter.Failure("阅读状态与校验清单超过 64 MiB，未创建副本。")}
    }
    guard mkdir(url.path, 0o700) == 0 else { throw LibraryIssue.unavailable }
    var target = try LibraryLocation(url)
    var catalog: Catalog?
    if restore {
      let fd = open(source.folder.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC)
      guard fd >= 0 else { throw LibraryIssue.changed }
      defer { close(fd) }
      let data = try LibraryWriter.read(fd, manifest,limit:catalogLimit)
      let value = try JSONDecoder().decode(Catalog.self, from: data)
      if value.version == 2 {
        guard value.stateHash == Data(SHA256.hash(data: value.state)).base64EncodedString() else {
          throw LibraryIssue.changed
        }
      }
      guard (1...2).contains(value.version), Set(value.checksums.keys) == Set(files.keys) else {
        throw LibraryWriter.Failure("备份版本或文件清单不匹配。")
      }
      catalog = value
      if value.standalone ?? (files[".manifest.json"] != nil) {
        let inner = url.appendingPathComponent("Spark")
        guard mkdir(inner.path,0o700)==0 else {throw LibraryIssue.unavailable}
        target = try LibraryLocation(inner)
      }
    }
    var hashes = [String: String]()
    for (path, inode) in files {
      let file = LibraryAsset(path: path, mime: "", location: source, inode: inode)
      hashes[path] = try copy(file, to: target, expected: catalog?.checksums[path])
    }
    guard try LibraryLocation(source.folder) == source else {throw LibraryIssue.changed}
    if let state {
      let encoder=JSONEncoder()
      encoder.outputFormatting=[.withoutEscapingSlashes]
      let data = try encoder.encode(
        Catalog(
          version: 2, checksums: hashes, state: state,
          stateHash: Data(SHA256.hash(data: state)).base64EncodedString(), standalone: scan.sparkPrefix == ""))
      guard data.count <= catalogLimit else { throw LibraryWriter.Failure("备份清单过大。") }
      try data.write(to: url.appendingPathComponent(manifest), options: .withoutOverwriting)
    }
    return (target, catalog?.state ?? Data())
  }
}

struct BackupPanel: View {
  let library: LocalLibrary
  @State private var busy = false
  @State private var message = ""
  var body: some View {
    Section("备份与恢复") {
      Text("复制库内文稿与支持的附件、旧版标签、备注、清单和本机阅读记录。副本未加密，请妥善保管。不导出钥匙串和订阅设置。恢复写入新目录。").font(.caption)
      HStack {
        Button("创建备份…") { start(false) }
        Button("恢复到新目录…") { start(true) }
        if busy { ProgressView().controlSize(.small) }
      }.disabled(busy)
      if !message.isEmpty { Text(message).textSelection(.enabled) }
    }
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
    let source = restore ? select("选择 Spark 备份文件夹") : library.location.folder
    guard let source, let parent = select("选择新副本的存放位置") else { return }
    busy = true
    message = ""
    Task {
      defer { busy = false }
      do {
        let loc = try LibraryLocation(source)
        let out = try await LibraryBackup.transfer(
          from: loc, to: parent, state: restore ? nil : ReadingJournal.exportState(library.location), active: library.location
        )
        if restore { try ReadingJournal.importState(out.1, into: out.0) }
        message = "已完成　" + out.0.folder.path
        NSWorkspace.shared.activateFileViewerSelecting([out.0.folder])
      } catch { message = "未完成。" + error.localizedDescription }
    }
  }
}
