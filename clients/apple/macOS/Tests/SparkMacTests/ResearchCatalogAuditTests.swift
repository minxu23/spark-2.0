import CryptoKit
import Foundation
import Testing

@testable import SparkMac

/// Explicit, local, read-only benchmark. Set SPARK_READ_ONLY_AUDIT to a vault directory.
/// Use SPARK_AUDIT_DIRECTORY outside the vault to avoid SwiftPM truncating long console output.
/// No input paths, original passages, or speaker names are exported.
struct ResearchCatalogAuditTests {
  private static func hash(_ value: String) -> String {
    SHA256.hash(data: Data(value.precomposedStringWithCanonicalMapping.utf8)).map {
      String(format: "%02x", $0)
    }.joined()
  }
  @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_READ_ONLY_AUDIT"] != nil))
  func inspectVisibleVault() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["SPARK_READ_ONLY_AUDIT"])
    try #require(path.hasPrefix("/") && path != "/")
    let location = try LibraryLocation(URL(fileURLWithPath: path))
    var output = Data()
    func log(_ fields: [String: Any]) throws {
      output.append(try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys))
      output.append(10)
    }
    let start = Date()
    let snapshot = try await ResearchIndex.vaultSnapshot(location, excluding: [])
    let scan = snapshot.coverage
    try log([
      "scan": scan.scanned, "excluded": scan.inspection.excluded, "unreadable": scan.unreadable,
      "partial": scan.partial, "readSeconds": Date().timeIntervalSince(start),
    ])
    let index = try await ResearchIndex.build(snapshot.items, inspection: scan.inspection)
    let catalog = index.catalog
    let byID = Dictionary(grouping: snapshot.items.compactMap(\.sparkID), by: { $0 })
    try log([
      "records": catalog.records.count, "indexed": index.stats.documents,
      "guides": index.guideCount,
      "passages": index.stats.passages, "questions": catalog.questions.count,
      "withSparkID": byID.values.reduce(0) { $0 + $1.count },
      "repeatedSparkIDs": byID.values.filter { $0.count > 1 }.count,
      "seconds": Date().timeIntervalSince(start),
    ])
    for id in catalog.records.keys.sorted() {
      guard let r = catalog.records[id] else { continue }
      let codes = r.candidates.map { $0.subject }
      try log([
        "id": Self.hash(id), "family": Self.hash(r.family), "role": r.role.rawValue,
        "kind": r.medium, "format": scan.inspection.declared[id] == nil ? r.format : "已有分类",
        "state": r.state.rawValue, "findings": r.findings.map(\.rawValue).sorted(),
        "primary": r.subject.map { codes.contains($0) ? $0 : "已有主题" } ?? "",
        "subjects": codes, "scores": r.candidates.map(\.score),
        "terms": r.candidates.map(\.matches),
        "omitted": r.omitted, "speaker": r.speaker != nil,
      ])
    }
    for q in catalog.questions {
      try log(["question": q.reason.rawValue, "ids": q.ids.map(Self.hash)])
    }
    for id in catalog.unreadable.sorted() { try log(["unreadableID": Self.hash(id)]) }
    try #require(catalog.records.count == snapshot.items.count)
    try #require(try LibraryLocation(location.folder) == location)
    if let directory = ProcessInfo.processInfo.environment["SPARK_AUDIT_DIRECTORY"] {
      try #require(directory.hasPrefix("/") && directory != "/")
      let target = URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath()
      let vault = location.folder.resolvingSymlinksInPath()
      var relation = FileManager.URLRelationship.other
      try FileManager.default.getRelationship(&relation, ofDirectoryAt: vault, toItemAt: target)
      try #require(relation == .other)
      let file = target.appendingPathComponent("audit-\(UUID().uuidString).jsonl")
      try output.write(to: file, options: .withoutOverwriting)
      try #require(try Data(contentsOf: file) == output)
      print("Audit output: \(file.lastPathComponent)")
    } else {
      FileHandle.standardOutput.write(output)
    }
  }
}
