import Foundation
import Testing

@testable import SparkMac

struct PlanTests {
  @Test func branchContext() throws {
    let root = ReviewTurn(text: "主题", sources: [])
    let side = ReviewTurn(text: "无关", sources: [], parent: root.id)
    let child = ReviewTurn(text: "追问", sources: [], parent: root.id)
    let history = [child, side, root]
    let restored = try JSONDecoder().decode([ReviewTurn].self, from: JSONEncoder().encode(history))
    #expect(restored[0].context(in: restored) == "主题\n\n追问")
    #expect(child.context(in: [child, side]) == "追问")
    var cycle = root
    cycle.parent = cycle.id
    #expect(cycle.context(in: [cycle]) == "主题")
    var chain = history
    for _ in 0..<10 {
      chain.insert(ReviewTurn(text: "续", sources: [], parent: chain[0].id), at: 0)
    }
    #expect(chain[0].context(in: chain).split(separator: "\n").count == 6)
  }

  @Test func loadAndFind() async throws {
    let root = try WorkflowTests().root()
    let loc = try LibraryLocation(root)
    let name = "Spark/报告/样本.md"
    let original = "---\nstatus: draft\nreport_type: 专题\n---\n# 首份报告\n\n可检索的内容"
    try LibraryWriter.write(loc, path: name, text: original)
    func load() async throws -> LocalLibrary { try await LocalLibrary.load(LocalLibrary.scan(loc)) }
    let first = try await load()
    let a = try #require(first.articles.first)
    #expect(a.archiveStatus == "草稿" && a.archiveGroup == "专题")
    #expect(try await first.matching("检索").count == 1)
    try LibraryWriter.write(loc, path: name, text: "# 更新\n\n新数据", expected: original)
    let updated = try await load()
    #expect(try await updated.matching("检索").isEmpty)
    #expect(try await updated.matching("数据").count == 1)
    let extra = "Spark/报告/新增.md"
    try LibraryWriter.write(loc, path:extra,text:"# 二\n\n第二索引")
    let added = try await load()
    #expect(try await added.matching("第二索引").count == 1)
    let other = try LibraryLocation(WorkflowTests().root())
    try LibraryWriter.write(other,path:extra,text:"# 另一库\n\n其他资料")
    let isolated = try await LocalLibrary.load(LocalLibrary.scan(other),replacing:added)
    #expect(try await isolated.matching("第二索引").isEmpty)
    #expect(try await isolated.matching("其他资料").count == 1)
    let parked = root.appendingPathComponent(".excluded.md")
    try FileManager.default.moveItem(at:root.appendingPathComponent(extra),to:parked)
    let reduced = try await LocalLibrary.load(LocalLibrary.scan(loc),replacing:added)
    #expect(try await reduced.matching("第二索引").isEmpty)
    #expect(try await reduced.matching("其他资料").isEmpty)
    #expect(try await reduced.matching("新数据").count == 1)
  }
  @Test func largeIndex() async throws {
    let start = Date()
    let articles = (0..<10000).map { i in
      Article(
        id: "a\(i)", kind: "论文", source: "期刊", title: "论文 \(i)", summary: "",
        sections: ["长上下文与推理 第\(i)期"])
    }
    let index = try TextIndex(articles)
    let mid = Date()
    let lib = LocalLibrary(
      location: try LibraryLocation(WorkflowTests().root()), articles: articles, skipped: 0,
      index: index)
    #expect(try await lib.matching("第9876期").map(\.id) == ["a9876"])
    print("万篇合成数据索引", mid.timeIntervalSince(start), "查询含防抖", Date().timeIntervalSince(mid))
  }
}

extension PlanTests {
  @Test func isolatedRestore() async throws {
    let source = try LibraryLocation(WorkflowTests().root())
    let dest = try WorkflowTests().root()
    try LibraryWriter.write(source, path: "Spark/资料/测试.md", text: "# 备用\n\n原文")
    let tags = Data(#"{"version":1,"docs":{"资料/测试.md":["主题"]}}"#.utf8)
    try tags.write(to: source.folder.appendingPathComponent("Spark/.tags.json"))
    try Data("不导出".utf8).write(to: source.folder.appendingPathComponent("Spark/.private.json"))
    let defaults = try #require(UserDefaults(suiteName: testSuite("restore-" + UUID().uuidString)))
    var journal = ReadingJournal(source, defaults: defaults)
    journal.setFlag("star", "one", value: true)
    let original = try await LocalLibrary.load(LocalLibrary.scan(source))
    let id = try #require(original.articles.first?.id)
    journal.record(id, ReadingSpot(part:0,block:1,percent:50))
    try journal.save(LocalMark(id:"test",block:1,start:0,quote:"原文",comment:"批注",total:1,before:"",after:""),path:id)
    try FileManager.default.createDirectory(at:source.folder.appendingPathComponent("保险箱"),withIntermediateDirectories:true)
    let backup = try await LibraryBackup.transfer(
      from: source, to: dest, state: ReadingJournal.exportState(source, defaults: defaults))
    await #expect(throws: (any Error).self) {
      try await LibraryBackup.transfer(from: backup.0, to: source.folder, active:source)
    }
    let restored = try await LibraryBackup.transfer(from: backup.0, to: dest, active:source)
    try ReadingJournal.importState(restored.1, into: restored.0, defaults: defaults)
    #expect(ReadingJournal(restored.0, defaults: defaults).flag("star", "one") == true)
    let lib = try await LocalLibrary.load(LocalLibrary.scan(restored.0))
    let restoredJournal = ReadingJournal(restored.0, defaults:defaults)
    #expect(restoredJournal.saved(lib.articles).first?.1?.percent == 50)
    #expect(restoredJournal.marks(id).first?.comment == "批注")
    #expect(lib.articles.first?.title == "备用")
    #expect(lib.articles.first?.tags == ["主题"])
    #expect(
      !FileManager.default.fileExists(
        atPath: restored.0.folder.appendingPathComponent("Spark/.private.json").path))
    let manifest = backup.0.folder.appendingPathComponent(LibraryBackup.manifest)
    let catalog = try JSONDecoder().decode(LibraryBackup.Catalog.self,from:Data(contentsOf:manifest))
    let legacy = LibraryBackup.Catalog(version:1,checksums:catalog.checksums,state:catalog.state)
    try JSONEncoder().encode(legacy).write(to:manifest,options:.atomic)
    let migrated = try await LibraryBackup.transfer(from:backup.0,to:dest,active:source)
    try ReadingJournal.importState(migrated.1,into:migrated.0,defaults:defaults)
    #expect(ReadingJournal(migrated.0,defaults:defaults).marks(id).first?.comment == "批注")
    let upgraded = try await LibraryBackup.transfer(from:migrated.0,to:dest,state:ReadingJournal.exportState(migrated.0,defaults:defaults))
    let data = try Data(contentsOf:upgraded.0.folder.appendingPathComponent(LibraryBackup.manifest))
    #expect(try JSONDecoder().decode(LibraryBackup.Catalog.self,from:data).version == 2)
    try LibraryWriter.write(backup.0, path: "Spark/资料/测试.md", text: "改变", expected: "# 备用\n\n原文")
    await #expect(throws: (any Error).self) {
      try await LibraryBackup.transfer(from: backup.0, to: dest)
    }
  }
  @Test @MainActor func reversible() async throws {
    let location = try LibraryLocation(WorkflowTests().root())
    try LibraryWriter.write(location, path: "Spark/信息/文.md", text: "# 文章\n\n内容")
    let lib = try await LocalLibrary.load(LocalLibrary.scan(location))
    let a = try #require(lib.articles.first)
    let ws = Workspace(local: lib)
    ws.libraryScope = "信息"
    ws.applyOrganization([a.id], action: "加标签", tag: "主题")
    #expect(ws.articles.first?.tags.contains("主题") == true)
    ws.applyOrganization([a.id], action: "折叠", tag: "")
    #expect(ws.categoryItems.isEmpty)
    ws.undoOrganization()
    #expect(ws.categoryItems.count == 1)
    ws.undoOrganization()
    #expect(ws.articles.first?.tags == a.tags)
    #expect(try PeriodicReview.generate(lib, weekly: false))
    #expect(try !PeriodicReview.generate(lib, weekly: false))
  }
  @Test func providers() throws {
    let a = try ModelService.claude.request(model: "model", prompt: "prompt", token: "fixture")
    #expect(a.value(forHTTPHeaderField: "x-api-key") == "fixture")
    #expect(a.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(
      try ModelService.claude.parse(Data(#"{"content":[{"type":"text","text":"回答"}]}"#.utf8))
        == "回答")
    #expect(
      try ModelService.router.parse(Data(#"{"choices":[{"message":{"content":"文本"}}]}"#.utf8))
        == "文本")
  }
}

extension PlanTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_STRESS_TEST"] == "1"))
  func tenThousandFiles() async throws {
    let root = try WorkflowTests().root()
    let location = try LibraryLocation(root)
    let dir = root.appendingPathComponent("Spark")
    for i in 0..<10000 {
      let text =
        "# 长篇样例 \(i)\n\n" + String(repeating: "同类研究的实验方法与结论需要对照。", count: 8) + "\n\n唯一编号\(i)号"
      try Data(text.utf8).write(
        to: dir.appendingPathComponent("\(i).md"), options: .withoutOverwriting)
    }
    let start = Date()
    var lib = try await LocalLibrary.load(LocalLibrary.scan(location))
    let first = Date()
    #expect(lib.articles.count == 10000)
    let a = try #require(lib.articles.first)
    let path = try #require(a.documents.first?.path)
    let original: String = try #require(a.originals[path])
    try LibraryWriter.write(location, path: path, text: "# 唯一变更\n\n验证热更新", expected: original)
    lib = try await LocalLibrary.load(LocalLibrary.scan(location),replacing:lib)
    let reload = Date()
    #expect(lib.reused == 9999)
    #expect(lib.index?.reused == 9999)
    #expect(try await lib.matching("验证热更新").count == 1)
    var stats = rusage()
    getrusage(RUSAGE_SELF, &stats)
    print(
      "STRESS", first.timeIntervalSince(start), reload.timeIntervalSince(first),
      Date().timeIntervalSince(reload), stats.ru_maxrss, lib.reused)
    let directory=try WorkflowTests().root()
    let beforeCache=Date()
    _=try await LocalLibrary.load(LocalLibrary.scan(location),cacheDirectory:directory)
    let startCached=Date()
    let cached=try await LocalLibrary.load(LocalLibrary.scan(location),cacheDirectory:directory)
    #expect(cached.reused==10000)
    #expect(cached.index?.reused==10000)
    #expect(try await cached.matching("验证热更新").count==1)
    print("DISK_INDEX",startCached.timeIntervalSince(beforeCache),Date().timeIntervalSince(startCached),cached.reused)
  }
}

extension PlanTests {
  @Test func episodeAttachments() async throws {
    let loc = try LibraryLocation(WorkflowTests().root())
    let path = "Spark/播客/节目.md"
    try LibraryWriter.write(loc, path: path, text: "---\naudio_file: sample.m4a\n---\n# 一期节目\n\n原文")
    let reference = LibraryWriter.hash("Spark/播客/sample.m4a")
    try LibraryWriter.write(
      loc, path: "Spark/转写/a.md", text: "---\ntranscript_for: \(reference)\n---\n# 转写\n\n完整的文字记录")
    let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
    #expect(lib.articles.count == 1)
    #expect(lib.articles.first?.documents.last?.tab == "transcript")
    #expect(try await lib.matching("完整的文字").count == 1)
    try LibraryWriter.write(
      loc, path: "Spark/播客/重复.md", text: "---\naudio_file: sample.m4a\n---\n# 另一期")
    let mixed = try await LocalLibrary.load(LocalLibrary.scan(loc))
    #expect(mixed.articles.count == 3)
  }
  @Test func replacement() async throws {
    let root = try WorkflowTests().root()
    let location = try LibraryLocation(root)
    try LibraryWriter.write(location, path: "Spark/测试.md", text: "移动前")
    let preview = try await LocalLibrary.scan(location)
    let moved = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try FileManager.default.moveItem(at: root, to: moved)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    await #expect(throws: (any Error).self) { try await LocalLibrary.load(preview) }
    #expect(throws: (any Error).self) {
      try LibraryWriter.write(location, path: "Spark/测试.md", text: "不应写入")
    }
    let reselected = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(moved)))
    #expect(reselected.articles.count == 1)
  }
}
