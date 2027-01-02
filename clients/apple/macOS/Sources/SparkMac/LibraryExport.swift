import Darwin
import SwiftUI
import Synchronization

enum LibraryExport {
  struct Preview: Sendable, Equatable {
    let source: LibraryLocation
    let entries: [Entry]
    /// Whether holdings were asked for. Checked again with the same choice before the file is written.
    var holdings = false
    var markdownCount: Int { entries.count(where: \.markdown) }
  }

  struct DestinationSelection {
    private(set) var location: LibraryLocation?

    mutating func select(_ url: URL?) throws {
      location = nil
      guard let url else { return }
      let candidate = try LibraryLocation(url)
      try LibraryExport.requireLocalVolume(candidate)
      location = candidate
    }
  }

  struct Entry: Sendable, Equatable {
    let path: String
    let markdown: Bool
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified: Int
    let modifiedNanos: Int
    let changed: Int
    let changedNanos: Int

    init(path: String, markdown: Bool, info: stat) {
      self.path = path
      self.markdown = markdown
      device = info.st_dev
      inode = info.st_ino
      size = info.st_size
      modified = info.st_mtimespec.tv_sec
      modifiedNanos = info.st_mtimespec.tv_nsec
      changed = info.st_ctimespec.tv_sec
      changedNanos = info.st_ctimespec.tv_nsec
    }
  }

  private static let changed = LibraryWriter.Failure("资料库内容已变化。请重新预览并确认。")
  private static let collision = LibraryWriter.Failure("目标已有同名文件。请选择其他位置，或重新预览以生成新的文件名。")
  private static let reservedNames: Set<String> = [
    "credential", "credentials", "apikey", "apikeys", "token", "tokens", "secret", "secrets",
    "keychain", "vault", "trash", "cache", "caches", "subscriptions", "readingstate", "readingjournal",
    "凭据", "密钥", "阅读状态", "阅读记录", "订阅设置", "缓存"
  ]

  private static func isHoldings(_ path: String) -> Bool {
    let parts = path.split(separator: "/").suffix(2).map(String.init)
    return parts.first == InvestmentFiles.folder && parts.last.map(InvestmentFiles.personal.contains) == true
  }

  private static func exportable(_ path: String) -> Bool {
    let parts = path.components(separatedBy: "/")
    guard let leaf = parts.last, !path.contains("\\"), !path.contains(":"),
          path.rangeOfCharacter(from: .controlCharacters) == nil,
          !parts.contains(where: { $0.isEmpty || LocalLibrary.excluded($0) }) else { return false }
    // Settings and credentials are outside the library file types. Also exclude
    // conventionally named copies even when saved with a document or media extension.
    let names = parts.dropLast() + [(leaf as NSString).deletingPathExtension]
    return !names.contains { name in
      reservedNames.contains(name.lowercased().filter { $0.isLetter || $0.isNumber })
    }
  }

  /// Holdings are left out unless asked for. They are personal, and an export is often passed on.
  static func preview(_ source: LibraryLocation, holdings: Bool = false) async throws -> Preview {
    try requireLocalVolume(source)
    let (root, _) = try LibraryWriter.directory(source, "export.md", create: false)
    let scan = try await LocalLibrary.scan(source)
    guard scan.skipped == 0 else {
      throw LibraryWriter.Failure("资料库中有无法安全读取的项目。请检查文件大小、访问权限或别名后重试。")
    }
    var entries = [Entry]()
    let paths = scan.files.map { ($0.relative, $0.inode, true) }
      + (scan.assets.map { $0 } + scan.projects.map { $0 }).map { ($0.key, $0.value, false) }
    for (path, inode, markdown) in paths where exportable(path) && (holdings || !isHoldings(path)) {
      try Task.checkCancellation()
      let fd = openat(root.fileDescriptor, path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
      guard fd >= 0 else { throw changed }
      defer { close(fd) }
      let info = try status(fd)
      guard info.st_mode & S_IFMT == S_IFREG, info.st_ino == inode else { throw changed }
      if info.st_flags & UInt32(UF_HIDDEN) == 0 {
        entries.append(Entry(path: path, markdown: markdown, info: info))
      }
    }
    try LibraryWriter.requireCurrentParent(source, path: "export.md", matching: root.fileDescriptor)
    return Preview(source: source, entries: entries.sorted { $0.path < $1.path }, holdings: holdings)
  }

  static func write(
    _ approved: Preview, to destination: LibraryLocation, filename: String,
    temporaryDirectory: URL = FileManager.default.temporaryDirectory,
    beforePublish: @Sendable (URL) throws -> Void = { _ in }
  ) async throws -> URL {
    try Task.checkCancellation()
    guard !approved.entries.isEmpty else { throw LibraryWriter.Failure("此资料库没有可导出的文稿或附件。") }
    guard exportable(filename), !filename.contains("/"), filename.hasSuffix(".zip") else { throw LibraryIssue.protected }
    try requireLocalVolume(destination)
    let (source, _) = try LibraryWriter.directory(approved.source, "export.md", create: false)
    let (parent, _) = try LibraryWriter.directory(destination, "export.md", create: false)
    let sourceInfo = try status(source.fileDescriptor)
    let parentFD = parent.fileDescriptor
    try requireOutsideSource(parent, source: sourceInfo)
    var existing = stat()
    guard fstatat(parentFD, filename, &existing, AT_SYMLINK_NOFOLLOW) != 0 else { throw collision }
    guard errno == ENOENT else { throw LibraryIssue.unavailable }
    guard try await preview(approved.source, holdings: approved.holdings) == approved else { throw changed }

    let temporaryRoot = try LibraryLocation(temporaryDirectory)
    try requireLocalVolume(temporaryRoot)
    let (temporary, _) = try LibraryWriter.directory(temporaryRoot, "export.md", create: false)
    try requireOutsideSource(temporary, source: sourceInfo)
    // Backup validates its destination as an ordinary library directory.
    let scratch = temporaryRoot.folder.appendingPathComponent("SparkExport-" + UUID().uuidString, isDirectory: true)
    guard mkdirat(temporary.fileDescriptor, scratch.lastPathComponent, 0o700) == 0 else { throw LibraryIssue.unavailable }
    let workspace = try openDirectory(scratch.lastPathComponent, in: temporary)
    let workspaceIdentity = try Identity(status(workspace.fileDescriptor))
    defer { removeOwned(scratch.lastPathComponent, in: temporary, identity: workspaceIdentity) }
    let recorded = Mutex<SnapshotInventory?>(nil)
    let copyID = UUID()
    let snapshotName = "Spark 备份 " + String(copyID.uuidString.prefix(10))
    let snapshot = try await LibraryBackup.transfer(
      from: approved.source, to: scratch, state: Data(), copyID: copyID,
      afterCopy: {
        let inventory = try SnapshotInventory.capture(in: workspace, at: scratch)
        recorded.withLock { $0 = inventory }
      }
    ).0
    guard let inventory = recorded.withLock({ $0 }),
          snapshot.folder.lastPathComponent == snapshotName, snapshot.inode == inventory.root.inode else {
      throw LibraryIssue.changed
    }
    defer {
      if (try? Identity.entry(scratch.lastPathComponent, in: temporary)) == workspaceIdentity {
        inventory.discard(snapshotName, in: workspace)
      }
    }
    guard try await preview(approved.source, holdings: approved.holdings) == approved else { throw changed }

    let stage = ".spark-export-" + UUID().uuidString
    guard mkdirat(parentFD, stage, 0o700) == 0 else { throw LibraryIssue.unavailable }
    let staging = try openDirectory(stage, in: parent)
    let stagingIdentity = try Identity(status(staging.fileDescriptor))
    defer { removeOwned(stage, in: parent, identity: stagingIdentity) }
    let fd = openat(staging.fileDescriptor, "archive.zip",
                    O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw LibraryIssue.unavailable }
    let archive = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer {
      if LibraryWriter.ownsStage(staging.fileDescriptor, "archive.zip", file: fd) {
        _ = unlinkat(staging.fileDescriptor, "archive.zip", 0)
      }
      try? archive.close()
    }
    try await compress(approved, snapshot: snapshot, workspace: workspace, to: archive)
    try archive.synchronize()
    try beforePublish(scratch)
    try LibraryWriter.requireCurrentParent(destination, path: "export.md", matching: parentFD)
    try requireOutsideSource(parent, source: sourceInfo)
    guard LibraryWriter.ownsStage(staging.fileDescriptor, "archive.zip", file: fd) else { throw LibraryIssue.changed }
    try Task.checkCancellation()
    // Commit the closed set of entries in one step and fail even if a target appeared during compression.
    guard renameatx_np(staging.fileDescriptor, "archive.zip", parentFD, filename, UInt32(RENAME_EXCL)) == 0 else {
      if errno == EEXIST { throw collision }
      throw LibraryWriter.Failure("无法写入导出文件。请检查磁盘空间或重新选择保存位置。")
    }
    return destination.folder.appendingPathComponent(filename)
  }

  private static func requireLocalVolume(_ location: LibraryLocation) throws {
    let info = try location.folder.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey])
    guard info.volumeIsLocal == true, info.isUbiquitousItem != true,
          !location.folder.pathComponents.contains(where: { ["Mobile Documents", "CloudStorage"].contains($0) }) else {
      throw LibraryWriter.Failure("请选择本机磁盘上的普通文件夹。")
    }
  }

  private static func status(_ fd: Int32) throws -> stat {
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw LibraryIssue.changed }
    return info
  }

  private static func sameDirectory(_ first: stat, _ second: stat) -> Bool {
    first.st_dev == second.st_dev && first.st_ino == second.st_ino && second.st_mode & S_IFMT == S_IFDIR
  }

  private static func openDirectory(_ name: String, in directory: FileHandle) throws -> FileHandle {
    let fd = openat(directory.fileDescriptor, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
    guard fd >= 0 else { throw LibraryIssue.changed }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

  private struct Identity: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t
    let directory: Bool
    let birth: Int
    let nanos: Int

    init(_ info: stat) throws {
      let type = info.st_mode & S_IFMT
      guard type == S_IFDIR || type == S_IFREG else { throw LibraryIssue.changed }
      device = info.st_dev
      inode = info.st_ino
      directory = type == S_IFDIR
      birth = info.st_birthtimespec.tv_sec
      nanos = info.st_birthtimespec.tv_nsec
    }

    static func entry(_ name: String, in parent: FileHandle) throws -> Self {
      var info = stat()
      guard fstatat(parent.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw LibraryIssue.changed }
      return try Self(info)
    }
  }

  private static func removeOwned(_ name: String, in parent: FileHandle, identity: Identity) {
    guard (try? Identity.entry(name, in: parent)) == identity else { return }
    _ = unlinkat(parent.fileDescriptor, name, identity.directory ? AT_REMOVEDIR : 0)
  }

  private struct SnapshotInventory: Sendable {
    let root: Identity
    let entries: [String: [String: Identity]]

    // Backup verifies its own staging tree after this callback and publishes that same directory.
    // Record only paths in its catalog, so extra entries are never queued for cleanup.
    static func capture(in workspace: FileHandle, at url: URL) throws -> Self {
      let candidates = try FileManager.default.contentsOfDirectory(atPath: url.path)
        .filter { $0.hasPrefix(".spark-copy-") }
      guard candidates.count == 1, let candidate = candidates.first else { throw LibraryIssue.changed }
      let stage = try openDirectory(candidate, in: workspace)
      let root = try Identity(status(stage.fileDescriptor))
      let data = try LibraryWriter.read(stage.fileDescriptor, LibraryBackup.manifest, limit: LibraryBackup.catalogLimit)
      let catalog = try JSONDecoder().decode(LibraryBackup.Catalog.self, from: data)
      var entries = [String: [String: Identity]]()
      for path in Array(catalog.checksums.keys) + [LibraryBackup.manifest] {
        try Task.checkCancellation()
        let parts = path.components(separatedBy: "/")
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") }) else {
          throw LibraryIssue.changed
        }
        var parent = stage
        var prefix = ""
        for (index, name) in parts.enumerated() {
          let identity = try Identity.entry(name, in: parent)
          guard identity.directory == (index < parts.count - 1) else { throw LibraryIssue.changed }
          entries[prefix, default: [:]][name] = identity
          if identity.directory {
            parent = try openDirectory(name, in: parent)
            guard try Identity(status(parent.fileDescriptor)) == identity else { throw LibraryIssue.changed }
            prefix += name + "/"
          }
        }
      }
      return Self(root: root, entries: entries)
    }

    func discard(_ name: String, in parent: FileHandle) {
      func discardEntry(_ name: String, in parent: FileHandle, identity: Identity, prefix: String) {
        guard (try? Identity.entry(name, in: parent)) == identity else { return }
        if identity.directory {
          guard let directory = try? openDirectory(name, in: parent),
                (try? Identity(status(directory.fileDescriptor))) == identity else { return }
          for (child, childIdentity) in entries[prefix] ?? [:] {
            discardEntry(child, in: directory, identity: childIdentity, prefix: prefix + child + "/")
          }
        }
        removeOwned(name, in: parent, identity: identity)
      }
      discardEntry(name, in: parent, identity: root, prefix: "")
    }
  }

  private static func requireOutsideSource(_ directory: FileHandle, source: stat) throws {
    var cursor = directory
    while true {
      let info = try status(cursor.fileDescriptor)
      guard !sameDirectory(source, info) else {
        throw LibraryWriter.Failure("请选择资料库之外的本机文件夹。")
      }
      let ancestor = try openDirectory("..", in: cursor)
      if sameDirectory(info, try status(ancestor.fileDescriptor)) { return }
      cursor = ancestor
    }
  }

  private static func compress(_ approved: Preview, snapshot: LibraryLocation, workspace: FileHandle,
                               to archive: FileHandle) async throws {
    try Task.checkCancellation()
    let list = "files-to-export"
    let parentFD = workspace.fileDescriptor
    let fd = openat(parentFD, list, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw LibraryIssue.unavailable }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer {
      if LibraryWriter.ownsStage(parentFD, list, file: fd) { _ = unlinkat(parentFD, list, 0) }
      try? input.close()
    }
    for entry in approved.entries {
      try Task.checkCancellation()
      try input.write(contentsOf: Data(entry.path.utf8) + Data([0]))
    }
    try input.seek(toOffset: 0)
    let zip = Process()
    // macOS libarchive writes UTF-8 ZIP entries, including for names with leading dashes.
    zip.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    zip.currentDirectoryURL = snapshot.folder
    zip.environment = ["LC_ALL": "en_US.UTF-8"]
    zip.arguments = ["-cf", "-", "--format=zip", "--no-mac-metadata", "--no-xattrs", "--no-acls",
                     "--no-fflags", "--no-recursion", "--null", "-T", "-"]
    zip.standardInput = input
    zip.standardOutput = archive
    zip.standardError = FileHandle.nullDevice
    try zip.run()
    defer {
      if zip.isRunning {
        zip.terminate()
        zip.waitUntilExit()
      }
    }
    while zip.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    try Task.checkCancellation()
    guard zip.terminationStatus == 0 else {
      throw LibraryWriter.Failure("未能生成 ZIP。请检查磁盘空间，然后重试。")
    }
  }
}

struct LibraryExportPanel: View {
  let location: LibraryLocation
  @State private var presented = false
  @State private var preview: LibraryExport.Preview?
  @State private var holdings = false
  @State private var destination = LibraryExport.DestinationSelection()
  @State private var filename = ""
  @State private var operation: Task<Void, Never>?
  @State private var error = ""
  @State private var result: URL?

  var body: some View {
    Section("导出资料") {
      Text("将正文、随手记文稿与支持的附件保存为本机 Markdown ZIP。").font(.caption)
      Button("预览导出…") {
        presented = true
        holdings = false
        prepare()
      }.accessibilityIdentifier("export.preview")
      if let result {
        Text("已保存到 \(result.path)").textSelection(.enabled)
      }
    }
    .sheet(isPresented: $presented) { exportSheet }
    .onDisappear { operation?.cancel() }
  }

  private var exportSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("导出资料").font(.title2)
      Text(location.folder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
      Text("包含正文、随手记文稿、原文里的笔记、支持的附件和研究项目。个人划线与批注、星标和阅读进度不会导出。")
      Text("隐藏项目、保险箱、废纸篓、凭据与订阅设置也留在本机。")
      Text("研究项目按原样导出，包括标为不能导出的材料，以及撤回材料时保留的摘录。").font(.caption).foregroundStyle(.secondary)
      Text("原文会照原样保存，ZIP 未加密。").font(.caption).foregroundStyle(.secondary)
      Toggle("包含资产记录、估价记录和以前保存的版本", isOn: Binding(get: { holdings }, set: { holdings = $0; prepare() })).disabled(operation != nil)
      if let preview {
        if preview.entries.isEmpty {
          Text("此资料库没有可导出的文稿或附件。")
        } else {
          DisclosureGroup("\(preview.markdownCount) 份 Markdown · \(preview.entries.count - preview.markdownCount) 个附件") {
            ScrollView {
              LazyVStack(alignment: .leading) {
                ForEach(preview.entries, id: \.path) { entry in
                  Text(entry.path).font(.caption).textSelection(.enabled)
                }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 140)
          }
          Button("选择本机位置…", action: chooseDestination).disabled(operation != nil)
          if let destination = destination.location {
            Text(destination.folder.appendingPathComponent(filename).path)
              .font(.caption).textSelection(.enabled)
          }
        }
      }
      if !error.isEmpty {
        Text(error).textSelection(.enabled)
      }
      if operation != nil {
        ProgressView(preview == nil ? "正在准备预览…" : "正在生成 ZIP…").controlSize(.small)
      }
      HStack {
        if operation == nil && (!error.isEmpty || preview?.entries.isEmpty == true) {
          Button("重新预览", action: prepare)
        }
        Spacer()
        Button("取消", role: .cancel) {
          if let operation {
            operation.cancel()
          } else {
            presented = false
          }
        }.keyboardShortcut(.cancelAction)
        Button(error.isEmpty ? "导出 ZIP" : "重试导出", action: export)
          .keyboardShortcut(.defaultAction)
          .disabled(operation != nil || destination.location == nil || preview?.entries.isEmpty != false)
      }
    }
    .padding(24)
    .frame(width: 530)
    .interactiveDismissDisabled(operation != nil)
  }

  private func prepare() {
    preview = nil
    destination = LibraryExport.DestinationSelection()
    result = nil
    error = ""
    filename = Self.archiveName(nil)
    operation = Task {
      defer { operation = nil }
      do {
        preview = try await LibraryExport.preview(location, holdings: holdings)
        try Task.checkCancellation()
      } catch is CancellationError {
        presented = false
      } catch {
        self.error = "准备失败。 " + error.localizedDescription
      }
    }
  }

  private func chooseDestination() {
    let panel = NSOpenPanel()
    panel.message = "选择 ZIP 的本机保存文件夹"
    panel.prompt = "选定文件夹"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = false
    do {
      try destination.select(panel.runModal() == .OK ? panel.url : nil)
      filename = Self.archiveName(destination.location)
      error = ""
    } catch {
      self.error = error.localizedDescription
    }
  }

  /// 「Spark资料_20261226.zip」, with the time of day behind it beside one of the same day.
  private static func archiveName(_ folder: LibraryLocation?) -> String {
    let names = DistinctName.candidates("Spark资料_" + LibraryWriter.dayStamp(.now), end: ".zip", time: .now,
                                        identity: UUID().uuidString)
    // The last one carries a mark of its own, so it is free.
    return names.first { name in folder.map { !LibraryWriter.occupied($0, name) } ?? true } ?? names[names.count - 1]
  }

  private func export() {
    guard let preview, let destination = destination.location else { return }
    error = ""
    operation = Task {
      defer { operation = nil }
      do {
        result = try await LibraryExport.write(preview, to: destination, filename: filename)
        presented = false
      } catch is CancellationError {
        error = "已取消导出。可重新确认后重试。"
      } catch {
        self.error = "导出失败。 " + error.localizedDescription
      }
    }
  }
}
