import AppKit
import SparkCapture
import Testing
@testable import SparkMac
@MainActor struct AuditPublicClips {
 @Test func publicBatch() async throws {
    _ = NSApplication.shared
    let root = try #require(ProcessInfo.processInfo.environment["SPARK_CHECK_ROOT"])
    let path = URL(fileURLWithPath:root,isDirectory:true)
    let directory = path.deletingLastPathComponent().lastPathComponent
    let base = URL(fileURLWithPath:"/private/tmp",isDirectory:true).resolvingSymlinksInPath()
    let expected = base.appendingPathComponent(directory).appendingPathComponent("Spark")
    try #require(expected.path == path.resolvingSymlinksInPath().path)
    try #require(path.lastPathComponent == "Spark")
    try #require(path.deletingLastPathComponent().deletingLastPathComponent().path == "/private/tmp")
    try #require(path.deletingLastPathComponent().lastPathComponent.hasPrefix("spark-check76-"))
    let loc = try LibraryLocation(URL(fileURLWithPath:root))
    let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
    print("RESULT initial",lib.articles.count)
    let workspace = Workspace(local:lib,defaults:nil)
    let jobs = try #require(workspace.jobs)
    let wx="https://mp.weixin.qq.com/s/iKaYiHCZocozB0p_2pGzLg"
    let links=LinkIntake([wx+"，",wx,"https://arxiv.org/pdf/1706.03762","https://x.com/jack/status/20","https://example.org/spark-missing-76"].joined(separator:"\n"))
    try #require(links.pages.count==4)
    jobs.collect(links,LinkFiling(),workspace:workspace,approval:nil)
    await jobs.waitUntilIdle()
    print("RESULT",jobs.importSummary.replacingOccurrences(of:"\n",with:" / "))
    #expect(jobs.importSummary.contains("已收录 3") && jobs.importSummary.contains("404"))
    let loaded=try await LocalLibrary.load(LocalLibrary.scan(loc))
    let other=Workspace(local:loaded,defaults:nil)
    let second=try #require(other.jobs)
    second.collect(LinkIntake(wx+"，"),LinkFiling(),workspace:other,approval:nil)
    await second.waitUntilIdle()
    print("RESULT retry",second.importSummary)
    #expect(second.importSummary.contains("原来就有 1"))
 }
}
