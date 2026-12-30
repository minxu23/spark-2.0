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

    @Test func translationKeepsQuotedSummaryAndSendsOnlyVisibleSupplement() async throws {
        let header = "---\ntldr: 'Author''s summary'\n---\n# Title\n\n## 摘要\n\n"
        let preview = String(repeating:"Private preview. ",count:24)
        let prefix = header + preview + "\n\n## 补取的网页正文\n\n[正文来源](https://origin.invalid)\n\n"
        let prose = String(repeating:"These are the original article details. ",count:9)
        let body = prose + "[reference](https://hidden.invalid/a(b)/page) ![photo](assets/private.png) "
            + "![[private.jpg]] <img src=\"https://hidden.invalid/photo\"> https://hidden.invalid"
        let doc = try ContentProcessing.Document(path:"文章.md",original:prefix + body)
        #expect(doc.summaryInput(kind:"剪藏") == nil)
        #expect(throws:(any Error).self) { try doc.updated("新摘要") }
        let target = ModelConnection(provider:.router,model:"fixture",podcast:true)
        for kind in ["信息","剪藏"] {
            let input = try #require(doc.translationInput(kind:kind))
            let output = try await input.translated(selected:target,approval:target,check:{},progress:{ _ in }) { _, json in
                let request = try JSONDecoder().decode([String:String].self,from:Data(json.utf8))
                #expect(Array(request.values) == [prose + "reference"])
                let key = try #require(request.keys.first)
                return "{\"\(key)\":\"这是正文译文。\"}"
            }
            #expect(doc.withTranslation(output,range:input.range) == prefix + body + "\n\n> 这是正文译文。")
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

    @MainActor @Test func shortArticleMenuTranslatesWithoutSummaryAndKeepsExistingTranslation() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let prefix = "---\nkind: \"剪藏\"\ntldr: '旧摘要'\n---\n# A title outside the source\n\n"
        let first = String(repeating:"English detail ",count:9).trimmingCharacters(in:.whitespaces)
        let second = String(repeating:"Another detail ",count:10) + "Extra detail."
        #expect((first + "\n\n" + second).unicodeScalars.count == 299)
        let translated = first + "\n\n> 已有译文。\n\n" + second
        let body = translated + "\n\n[阅读原文](<https://example.invalid/story>)\n"
        let original = (prefix + body).replacingOccurrences(of:"\n",with:"\r\n")
        let path = "Spark/剪藏/短文.md"
        try LibraryWriter.write(location,path:path,text:original)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let article = try #require(library.articles.first)
        let defaults = try #require(UserDefaults(suiteName:testSuite("ShortArticle." + UUID().uuidString)))
        let workspace = Workspace(local:library,defaults:defaults)
        let jobs = try #require(workspace.jobs)
        jobs.setProvider(.router,for:.translation)
        jobs.setModel("fixture",for:.translation)
        let menu = EpisodeSupplementMenu()
        #expect(menu.actions(for:article,in:workspace) == [.translate])
        menu.request(.translate,articleID:article.id,in:workspace)
        let pending = try #require(menu.confirmation)
        #expect(pending.isArticle && pending.role == .translation && pending.target.model == "fixture")

        let requests = RequestCount()
        jobs.processArticle(.translate,article:article,workspace:workspace,approval:pending.target) { instruction, material in
            await requests.record()
            #expect(instruction.contains("翻译"))
            let input = try JSONDecoder().decode([String:String].self,from:Data(material.utf8))
            #expect(Array(input.values) == [second])
            let key = try #require(input.keys.first)
            return "{\"\(key)\":\"合成的第二段译文。\"}"
        }
        await jobs.task?.value
        #expect(await requests.value == 1)
        #expect(jobs.importSummary == "已补中文翻译")
        let expected = (prefix + body.replacingOccurrences(of:second,with:second + "\n\n> 合成的第二段译文。"))
            .replacingOccurrences(of:"\n",with:"\r\n")
        let saved = try LibraryWriter.latest(location,path:path)
        #expect(saved.utf8.elementsEqual(expected.utf8))
        let doc = try ContentProcessing.Document(path:path,original:saved)
        #expect(doc.translationInput(kind:"剪藏") == nil)
        #expect(doc.summaryInput(kind:"剪藏") == nil)
    }

    @MainActor @Test func articleTranslationDenialInvalidReplyAndConcurrentEditKeepOriginal() async throws {
        let root = try WorkflowTests().root()
        let location = try LibraryLocation(root)
        let path = "Spark/信息/导语.md"
        let source = String(repeating:"An English article preview with three useful details. ",count:5)
        let original = "---\nkind: \"信息\"\npaid: true\n---\n" + source + "\n"
        try LibraryWriter.write(location,path:path,text:original)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let article = try #require(library.articles.first)
        let defaults = try #require(UserDefaults(suiteName:testSuite("TeaserTranslation." + UUID().uuidString)))
        let workspace = Workspace(local:library,defaults:defaults)
        let jobs = try #require(workspace.jobs)
        jobs.setProvider(.router,for:.translation)
        jobs.setModel("fixture",for:.translation)
        #expect(EpisodeSupplementMenu().actions(for:article,in:workspace) == [.translate])

        let requests = RequestCount()
        jobs.processArticle(.translate,article:article,workspace:workspace,approval:nil) { _,_ in
            await requests.record()
            return "{}"
        }
        await jobs.task?.value
        #expect(await requests.value == 0)
        #expect(try LibraryWriter.latest(location,path:path) == original)

        jobs.processArticle(.translate,article:article,workspace:workspace,approval:jobs.target(.translation)) { _,_ in
            await requests.record()
            return "{}"
        }
        await jobs.task?.value
        #expect(await requests.value == 1)
        #expect(try LibraryWriter.latest(location,path:path) == original)

        let revised = original + "\nA correction made during the request.\n"
        jobs.processArticle(.translate,article:article,workspace:workspace,approval:jobs.target(.translation)) { _, material in
            await requests.record()
            try revised.write(to:root.appendingPathComponent(path),atomically:true,encoding:.utf8)
            let input = try JSONDecoder().decode([String:String].self,from:Data(material.utf8))
            let key = try #require(input.keys.first)
            return "{\"\(key)\":\"合成译文。\"}"
        }
        await jobs.task?.value
        #expect(await requests.value == 2)
        #expect(try LibraryWriter.latest(location,path:path) == revised)
    }

    private actor RequestCount {
        private(set) var value = 0
        func record() { value += 1 }
    }
}
