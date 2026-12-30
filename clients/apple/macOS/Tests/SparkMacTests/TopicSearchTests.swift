import Foundation
import Testing
@testable import SparkMac

struct TopicSearchTests {
    @Test func wholeVaultIsExplicitAndReadOnly() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at:root) }
        let location = try LibraryLocation(root)
        for (path,body) in [
            ("Spark/a.md","# One\nRAG 检索增强生成 Retrieval Augmented Generation"),
            ("Spark/b.md","# Two\nRAG 检索增强生成 Retrieval-Augmented Generation"),
            ("Spark/c.md","# Dragging\nFragment"),
            ("Spark/报告/d.md","# RAG 检索增强生成\nRAG"),
            ("speech/example.md","# Retrieval Augmented Generation\nRAG 检索增强生成"),
            ("transcripts/example.md","# Retrieval Augmented Generation\nFull text"),
            ("保险箱/secret.md","# RAG 检索增强生成\nsecret")
        ] {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            try body.write(to:file,atomically:true,encoding:.utf8)
        }
        let normal = try await LocalLibrary.scan(location)
        #expect(normal.files.count == 4)
        let result = try await TopicSearch.vault("RAG 检索增强生成",location:location)
        #expect(Set(result.map(\.id)) == ["local:Spark/a.md","local:Spark/b.md","local:transcripts/example.md"])
        #expect(LocalLibrary.researchNote("local:保险箱/secret.md",at:location) == nil)
        #expect(LocalLibrary.researchNote("local:../escape.md",at:location) == nil)
        #expect(LocalLibrary.researchNote("local:transcripts/example.md",at:location)?.sections == ["Full text"])
    }
}

extension TopicSearchTests {
    @MainActor @Test func vaultConsentExpiresAfterEditAndRejectsCloud() throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("sample.md")
        try "first".write(to:file,atomically:true,encoding:.utf8)
        let defaults = try #require(UserDefaults(suiteName:testSuite("TopicSearch.\(UUID())")))
        let ws = Workspace(local: LocalLibrary(location:try LibraryLocation(root), articles:[], skipped:0), defaults:defaults)
        let jobs = try #require(ws.jobs)
        let id = "local:sample.md"
        func capture() -> DeepReportScope? {
            DeepReportScope.capture(ws,jobs:jobs,question:"example",ids:[id],separateReviewer:false,tracking:true,vaultIDs:[id])
        }
        jobs.setProvider(.router,for:.report)
        jobs.setModel("mock",for:.report)
        let remote = try #require(capture())
        #expect(!remote.allowed)
        jobs.setProvider(.local,for:.report)
        jobs.setModel("local-model",for:.report)
        let approved = try #require(capture())
        try approved.validate(ws,jobs:jobs)
        try "changed".write(to:file,atomically:true,encoding:.utf8)
        #expect(throws: (any Error).self) { try approved.validate(ws,jobs:jobs) }
    }
}

extension TopicSearchTests {
    @Test func followupCanFindEvidenceOutsideFirstRanking() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at:root) }
        let location = try LibraryLocation(root)
        try "# 初始记录\n风电验收".write(to:root.appendingPathComponent("Spark/a.md"),atomically:true,encoding:.utf8)
        try "# 实测记录\n停机时长与调试日志".write(to:root.appendingPathComponent("b.md"),atomically:true,encoding:.utf8)
        let first = try await TopicSearch.vault("风电验收",location:location)
        #expect(first.map(\.title) == ["初始记录"])
        let result = try await ResearchFollowup.research("风电验收",ranked:first,location:location) { prompt,context in
            if prompt.contains("编号整数数组") {
                #expect(context.contains("实测记录"))
                return "[1]"
            }
            return #"[{"question":"停机多久","terms":["停机时长","调试日志"]}]"#
        }
        #expect(result.additions.map(\.id) == ["local:b.md"])
        do {
            _ = try await ResearchFollowup.research("风电验收",ranked:first,location:location) { prompt,_ in
                prompt.contains("编号整数数组") ? "[1,1]" : #"[{"question":"停机多久","terms":["停机时长","调试日志"]}]"#
            }
            Issue.record("重复选材编号未被拒绝")
        } catch is LibraryWriter.Failure {}
    }
}
