import Darwin
import Foundation
import Testing
@testable import SparkMac

struct LibraryExportTests {
  private struct Fixture {
    let root: URL
    let source: LibraryLocation
    let destination: LibraryLocation

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appendingPathComponent("SparkExportFixture-" + UUID().uuidString, isDirectory: true)
      let library = root.appendingPathComponent("资料库", isDirectory: true)
      let output = root.appendingPathComponent("输出", isDirectory: true)
      try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
      source = try LibraryLocation(library)
      destination = try LibraryLocation(output)
    }

    @discardableResult
    func put(_ path: String, _ data: Data) throws -> URL {
      let url = source.folder.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .withoutOverwriting)
      return url
    }

    func names() throws -> [String] {
      try FileManager.default.contentsOfDirectory(atPath: destination.folder.path).sorted()
    }
  }

  private func readArchive(_ arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.environment = ["LC_ALL": "en_US.UTF-8"]
    process.arguments = arguments
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    try process.run()
    let result = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
    return result
  }

  @Test func approvedPathsAndBytesOnly() async throws {
    let fixture = try Fixture()
    let documents = [
      "Spark/信息/正文.md": Data("# 正文\n\n[附件](附件.pdf)\n".utf8),
      "Spark/笔记/随手记.markdown": Data("# 笔记\n".utf8)
    ]
    let attachments = [
      "Spark/信息/附件.pdf": Data("%PDF-1.7\n".utf8) + Data([0, 2, 255]),
      "Spark/笔记/-录音.m4a": Data([0, 1, 2, 255])
    ]
    let included = documents.merging(attachments) { current, _ in current }
    for (path, data) in included { try fixture.put(path, data) }
    let excluded = [
      ".env", "SparkBackup.json", "Spark/.tags.json", "Spark/.remarks.json", "Spark/.manifest.json",
      "Spark/.私有/正文.md", "Spark/笔记/.隐藏.md", "Spark/保险箱/内容.md", "Spark/废纸篓/附件.pdf",
      "Spark/回收站/已删.md", "Spark/credentials/扫描件.pdf", "Spark/笔记/Api_Keys.md",
      "Spark/笔记/reading-state.md", "Spark/笔记/reading-state.plist", "Spark/笔记/subscriptions.json",
      "Spark/笔记/不能导出.zip", "其他目录/外部正文.md"
    ]
    let sentinel = Data("SYNTHETIC-ONLY".utf8)
    for path in excluded { try fixture.put(path, sentinel) }
    let hidden = try fixture.put("Spark/笔记/标记隐藏.md", sentinel)
    try #require(chflags(hidden.path, UInt32(UF_HIDDEN)) == 0)

    let preview = try await LibraryExport.preview(fixture.source)
    #expect(preview.markdownCount == documents.count)
    #expect(Set(preview.entries.map(\.path)) == Set(included.keys))
    #expect(try fixture.names().isEmpty)

    let zip = try await LibraryExport.write(preview, to: fixture.destination, filename: "合成资料.zip")
    let listing = try readArchive(["-tf", zip.path])
    let names = String(decoding: listing, as: UTF8.self).split(separator: "\n").map(String.init)
    #expect(names.sorted() == included.keys.sorted())
    for (path, data) in included {
      #expect(try readArchive(["-xOf", zip.path, "--", path]) == data)
      #expect(try Data(contentsOf: fixture.source.folder.appendingPathComponent(path)) == data)
    }
    for path in excluded {
      #expect(try Data(contentsOf: fixture.source.folder.appendingPathComponent(path)) == sentinel)
    }
    #expect(try fixture.names() == ["合成资料.zip"])
  }

  @Test func cancelledBeforePublicationCanRetry() async throws {
    let fixture = try Fixture()
    try fixture.put("笔记.md", Data("# 合成笔记\n".utf8))
    let approved = try await LibraryExport.preview(fixture.source)
    let operation = Task {
      try await LibraryExport.write(approved, to: fixture.destination, filename: "资料.zip") { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    await #expect(throws: CancellationError.self) { try await operation.value }
    #expect(try fixture.names().isEmpty)

    let zip = try await LibraryExport.write(approved, to: fixture.destination, filename: "资料.zip")
    #expect(try readArchive(["-xOf", zip.path, "--", "笔记.md"]) == Data("# 合成笔记\n".utf8))
    #expect(try fixture.names() == ["资料.zip"])
  }

  @Test func concurrentTargetWinsWithoutOverwrite() async throws {
    let fixture = try Fixture()
    try fixture.put("正文.md", Data("# 正文".utf8))
    let approved = try await LibraryExport.preview(fixture.source)
    let occupied = fixture.destination.folder.appendingPathComponent("结果.zip")
    let existing = Data("合成同名文件".utf8)
    await #expect(throws: LibraryWriter.Failure.self) {
      try await LibraryExport.write(approved, to: fixture.destination, filename: "结果.zip") { _ in
        try existing.write(to: occupied, options: .withoutOverwriting)
      }
    }
    #expect(try fixture.names() == ["结果.zip"])
    #expect(try Data(contentsOf: occupied) == existing)
    let retry = try await LibraryExport.write(approved, to: fixture.destination, filename: "重试.zip")
    #expect(try readArchive(["-xOf", retry.path, "--", "正文.md"]) == Data("# 正文".utf8))
  }

  @Test func stalePreviewRequiresFreshConfirmation() async throws {
    let fixture = try Fixture()
    let note = try fixture.put("正文.md", Data("# 版本 A".utf8))
    let old = try await LibraryExport.preview(fixture.source)
    let newBytes = Data("# 版本 B".utf8)
    try newBytes.write(to: note, options: .atomic)

    await #expect(throws: LibraryWriter.Failure.self) {
      try await LibraryExport.write(old, to: fixture.destination, filename: "结果.zip")
    }
    #expect(try fixture.names().isEmpty)

    let fresh = try await LibraryExport.preview(fixture.source)
    let zip = try await LibraryExport.write(fresh, to: fixture.destination, filename: "结果.zip")
    #expect(try readArchive(["-xOf", zip.path, "--", "正文.md"]) == newBytes)
  }

  @Test func destinationInsideLibraryIsRejected() async throws {
    let fixture = try Fixture()
    try fixture.put("笔记/原件.md", Data("# 合成笔记\n".utf8))
    let inner = try LibraryLocation(fixture.source.folder.appendingPathComponent("笔记", isDirectory: true))
    let preview = try await LibraryExport.preview(fixture.source)
    await #expect(throws: LibraryWriter.Failure.self) {
      try await LibraryExport.write(preview, to: inner, filename: "结果.zip")
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: inner.folder.path) == ["原件.md"])
  }

  @Test func failedDestinationSelectionRevokesPreviousFolder() throws {
    let fixture = try Fixture()
    let protected = fixture.root.appendingPathComponent("保险箱", isDirectory: true)
    try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: false)
    var selection = LibraryExport.DestinationSelection()
    try selection.select(fixture.destination.folder)
    #expect(selection.location == fixture.destination)
    #expect(throws: LibraryIssue.self) { try selection.select(protected) }
    #expect(selection.location == nil)
    #expect(try fixture.names().isEmpty)
  }

  @Test func cleanupLeavesReplacedWorkspaceAlone() async throws {
    let fixture = try Fixture()
    try fixture.put("原文.md", Data("# 合成原文".utf8))
    let approved = try await LibraryExport.preview(fixture.source)
    let moved = fixture.root.appendingPathComponent("移出的工作目录", isDirectory: true)
    let external = Data("外部新增的合成文件".utf8)
    _ = try await LibraryExport.write(approved, to: fixture.destination, filename: "结果.zip",
                                      temporaryDirectory: fixture.root) { scratch in
      try FileManager.default.moveItem(at: scratch, to: moved)
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
      try external.write(to: scratch.appendingPathComponent("外部.md"), options: .withoutOverwriting)
    }
    let remaining = try FileManager.default.contentsOfDirectory(at: fixture.root, includingPropertiesForKeys: nil)
    let replacement = try #require(remaining.first { $0.lastPathComponent.hasPrefix("SparkExport-") })
    #expect(try Data(contentsOf: replacement.appendingPathComponent("外部.md")) == external)
    #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).contains { $0.hasPrefix("Spark 备份 ") })
  }

  @Test func cleanupLeavesAddedAndReplacedSnapshotEntries() async throws {
    let fixture = try Fixture()
    let original = Data("# 合成原文".utf8)
    let external = Data("# 外部合成文稿".utf8)
    try fixture.put("笔记/原文.md", original)
    try fixture.put("笔记/清理.md", original)
    let approved = try await LibraryExport.preview(fixture.source)
    let zip = try await LibraryExport.write(approved, to: fixture.destination, filename: "结果.zip",
                                            temporaryDirectory: fixture.root) { scratch in
      let snapshot = try #require(FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
        .first { $0.lastPathComponent.hasPrefix("Spark 备份 ") })
      let notes = snapshot.appendingPathComponent("笔记", isDirectory: true)
      let replaced = notes.appendingPathComponent("原文.md")
      try external.write(to: replaced, options: .atomic)
      try external.write(to: notes.appendingPathComponent("新增.md"), options: .withoutOverwriting)
    }
    let remaining = try FileManager.default.contentsOfDirectory(at: fixture.root, includingPropertiesForKeys: nil)
    let scratch = try #require(remaining.first { $0.lastPathComponent.hasPrefix("SparkExport-") })
    let snapshot = try #require(FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
      .first { $0.lastPathComponent.hasPrefix("Spark 备份 ") })
    let notes = snapshot.appendingPathComponent("笔记", isDirectory: true)
    #expect(try FileManager.default.contentsOfDirectory(atPath: notes.path).sorted() == ["原文.md", "新增.md"])
    #expect(try Data(contentsOf: notes.appendingPathComponent("原文.md")) == external)
    #expect(try Data(contentsOf: notes.appendingPathComponent("新增.md")) == external)
    #expect(try readArchive(["-xOf", zip.path, "--", "笔记/原文.md"]) == original)
  }
}
