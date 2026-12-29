import WebKit
import SparkCapture
import Foundation
import Testing
@testable import SparkMac

@MainActor struct CompatibilityActionsTests {
    @Test func A14PrivateArticleStaysOnSite() {
        let source = URL(string:"https://host.example.org/a")!
        let disposable = ArticleBrowser(source)
        #expect(!disposable.view.configuration.websiteDataStore.isPersistent)
        for url in ["http://host.example.org/a","https://www.host.example.org/a","https://host.example.org.evil.org/a","https://account@host.example.org/a","https://host.example.org:444/a"] {
            #expect(!ArticleBrowser.permits(URL(string:url), from:source))
        }
        #expect(ArticleBrowser.permits(URL(string:"https://host.example.org/signin"), from:source))
        #expect(disposable.view.url == nil)
    }

    @Test func A14PrivateSessionKeepsTextOnly() async throws {
        let url = URL(string: "https://news.example.org/entry")!
        let view = ArticleBrowser(url).view
        view.navigationDelegate = nil
        let paragraph = String(repeating: "登录后可见的有效正文，带有上下文和例子。", count: 20)
        view.loadHTMLString("""
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
        <article><h1>示例</h1><p>\(paragraph)</p><p>\(paragraph)</p>
        <a href="/session/PRIVATE_MARKER">参考文章</a>
        <img src="/image?token=PRIVATE_MARKER"></article>
        """, baseURL: url)
        for _ in 0..<200 {
            if !view.isLoading && view.url == url { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let page = try await SparkCapture.WebCapture.readVisibleArticle(view, original: url)
        #expect(page.markdown.contains("登录后可见"))
        #expect(!page.markdown.contains("PRIVATE_MARKER"))
        var draft = "原稿"
        for wrong in ["http://news.example.org/entry","https://other.example.org/entry","https://news.example.org/other"] {
            do {
                draft = try await SparkCapture.WebCapture.readVisibleArticle(view, original: URL(string: wrong)!).markdown
                Issue.record("Unexpected article")
            } catch { #expect(!error.localizedDescription.isEmpty) }
        }
        #expect(draft == "原稿")
    }

    @Test func D08UnrelatedAliasesSurviveMergeAndSeparation() throws {
        var state = Organization()
        state.merged = ["X":"Y","Y":"Z","A":"B"]
        try state.combine(["B"], into:"C")
        #expect(state.merged == ["X":"Y","Y":"Z","A":"C","B":"C"])
        state.separate("A")
        let change = try #require(state.history.first?.aliasEdits)
        let undone = state.restoreAliases(change)
        #expect(undone && state.merged?["A"] == "C")
    }

    @Test func D08BatchAliasRollbackAndUndo() throws {
        var state = Organization()
        state.entries["article"] = .init(tags: ["A","D"])
        state.merge("A", into:"B")
        let before = state.merged
        do {
            try state.combine(["B","D"], into:"C") { if $0 == "D" { throw CancellationError() } }
            Issue.record("Partial action committed")
        } catch is CancellationError {}
        #expect(state.merged == before)
        try state.combine(["B","D"], into:"C")
        #expect(state.merged == ["A":"C","B":"C","D":"C"])
        let saved = try JSONEncoder().encode(state)
        var restored = try JSONDecoder().decode(Organization.self, from:saved)
        let edits = try #require(restored.history.first?.aliasEdits)
        restored.merged?["X"] = "Y"
        let undone = restored.restoreAliases(edits)
        #expect(undone && restored.merged == ["A":"B","X":"Y"])
        #expect(restored.entries["article"]?.tags == ["A","D"])
        state.merged?["B"] = "Z"
        let conflict = state.restoreAliases(edits)
        #expect(!conflict && state.merged?["A"] == "C")
    }

    @Test func D08PersistedAliasUndoKeepsMarkdownBytes() async throws {
        let suite = testSuite("alias-persist." + UUID().uuidString)
        let defaults = try #require(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let location = try LibraryLocation(WorkflowTests().root())
        let path = "Spark/剪藏/旧标签.md"
        let text = "---\ntitle: 旧标签\ntags: [\"A\"]\n---\n原文与 ==划线==。\n"
        try LibraryWriter.write(location,path:path,text:text)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(library.articles.first?.tags == ["A"])
        let jobs = LibraryJobs(location,defaults:defaults)
        var state = jobs.latestOrganization()
        try state.combine(["A"],into:"B")
        jobs.organization = state
        #expect(throws:CancellationError.self) {
            try state.combine(["B","D"],into:"C") { if $0 == "D" { throw CancellationError() } }
        }
        #expect(jobs.latestOrganization().merged == ["A":"B"])
        try state.combine(["B","D"],into:"C")
        jobs.organization = state
        let workspace = Workspace(local:library,defaults:defaults)
        #expect(workspace.articles.first?.tags.contains("C") == true)
        workspace.undoOrganization()
        let reopened = Workspace(local:library,defaults:defaults)
        #expect(reopened.jobs?.latestOrganization().merged == ["A":"B"])
        #expect(reopened.articles.first?.tags.contains("B") == true)
        #expect(try LibraryWriter.latest(location,path:path).utf8.elementsEqual(text.utf8))
    }
}
