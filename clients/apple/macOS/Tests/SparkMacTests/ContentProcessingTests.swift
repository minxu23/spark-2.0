import Foundation
import Testing
@testable import SparkMac

struct ContentProcessingTests {
    @Test func rewritePreservesBodyAndMetadata() throws {
        let body = "# 论文\n\n原文与 [引用](paper.pdf)\n\ntldr: 正文内容\n"
        let doc = try ContentProcessing.Document(path:"论文.md",
            original:"---\ntitle: 论文\ntldr: 旧摘要\n---\n" + body)
        #expect(doc.body == body)
        #expect(try doc.updated("新摘要\n第二行") == "---\ntitle: 论文\ntldr: \"新摘要 第二行\"\n---\n" + body)
        let plain = try ContentProcessing.Document(path:"文章.md",original:body)
        #expect(try plain.updated("摘要").hasSuffix(body))
        #expect(throws: (any Error).self) { try plain.updated("  ") }
        for text in ["# 只有标题","==划线==","---\ntldr: A\ntldr: B\n---\n正文","---\nspark_summary: pending\n---\n正文"] {
            #expect(throws: (any Error).self) { try ContentProcessing.Document(path:"文章.md",original:text) }
        }
    }

    @Test func cloudNeedsExactApproval() async throws {
        let selected = ModelConnection(provider:.compatible,model:"test",podcast:true,base:"https://a.invalid/v1")
        let other = ModelConnection(provider:.compatible,model:"test",podcast:true,base:"https://b.invalid/v1")
        for approval in [nil,other] {
            await #expect(throws: (any Error).self) {
                try await ContentProcessing.cloudText(selected,approval:approval,instruction:"翻译",part:"sample",
                    check:{},send:{ _,_ in Issue.record("未授权发送"); return "" })
            }
        }
        let result = try await ContentProcessing.cloudText(selected,approval:selected,instruction:"翻译",part:"sample",
            check:{},send:{ _,part in
                #expect(part == "sample")
                return #"{"text":"样例"}"#
            })
        #expect(result == "样例")
    }

    @MainActor @Test func changeDuringRequestDiscardsResponse() async {
        let selected = ModelConnection(provider:.router,model:"fixture",podcast:true)
        var checks = 0
        do {
            _ = try await ContentProcessing.cloudText(selected,approval:selected,instruction:"总结",part:"sample",
                check:{
                    checks += 1
                    if checks > 1 { throw LibraryIssue.changed }
                },send:{ _,_ in #"{"text":"旧结果"}"# })
            Issue.record("目标变更后仍接受结果")
        } catch { #expect(checks == 2) }
    }

    @MainActor @Test func articleMenuFollowsDailyUntilQualityIsSelected() async throws {
        let root = try WorkflowTests().root().appendingPathComponent("Spark")
        let file = root.appendingPathComponent("摘要路由.md")
        let original = "---\nkind: \"论文\"\n---\n# 摘要路由\n\n研究方法和实验结果。\n"
        try original.write(to:file,atomically:true,encoding:.utf8)
        let library = try await LocalLibrary.load(LocalLibrary.scan(try LibraryLocation(root)))
        let article = try #require(library.articles.first { $0.originals.values.contains(original) })
        let defaults = try #require(UserDefaults(suiteName:testSuite("ContentProcessingTests." + UUID().uuidString)))
        let workspace = Workspace(local:library,defaults:defaults)
        let jobs = try #require(workspace.jobs)
        #expect(jobs.target(.summary).provider == .local)
        #expect(jobs.target(.translation) == jobs.episodeTarget)
        jobs.setProvider(.router,for:.summary)
        jobs.setModel("daily",for:.summary)
        #expect(jobs.target(.quality) == jobs.target(.summary))
        let menu = EpisodeSupplementMenu()
        menu.request(.summary,articleID:article.id,in:workspace)
        let pending = try #require(menu.confirmation)
        #expect(pending.rewrite && pending.target.model == "daily")
        jobs.setProvider(.router,for:.quality)
        jobs.setModel("quality",for:.quality)
        menu.confirm(pending,in:workspace)
        #expect(!jobs.busy && menu.confirmation == nil)
        menu.request(.summary,articleID:article.id,in:workspace)
        #expect(menu.confirmation?.target.model == "quality")
        #expect(try String(contentsOf:file,encoding:.utf8) == original)
    }
}
