import Foundation
import ImageIO
import WebKit
import Testing
@testable import SparkMobile

@Suite(.serialized) @MainActor struct VisiblePageWebKitTests {
    private let address = URL(string: "https://mp.weixin.qq.com/s/sample")!

    private func show(_ html: String, at address: URL) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 410, height: 800), configuration: config)
        let policy = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">"#
        view.loadHTMLString(policy + html, baseURL: address)
        let stop = ContinuousClock.now + .seconds(8)
        while view.isLoading && ContinuousClock.now < stop { try await Task.sleep(for: .milliseconds(25)) }
        try #require(!view.isLoading)
        return view
    }

    @Test func readAlreadyDisplayed() async throws {
        let sample = #"<title>题目</title><div id="js_content"><p>验证以后的正文。</p></div>"#
        let view = try await show(sample, at: address)
        let saved = try await VisiblePage.extract(from: view, expected: address)
        #expect(saved.kind == .article)
        #expect(saved.text.contains("验证以后的正文"))
        #expect(saved.title == "题目")
    }

    /// WeChat names features in the classes of the whole page, and lets long lines of code scroll.
    @Test func wholeWeChatPage() async throws {
        let long = String(repeating: "x", count: 120)
        let view = try await show("""
            <body class="wx_wap_page comment_feature discuss_tab"><div id="js_content" style="overflow:hidden">
            <p>第一段正文。</p><pre style="overflow-x:auto"><code style="white-space:pre">\(long) LINE_END</code></pre>
            <div class="comment_list">COMMENT_ONLY</div></div><a role="button" id="js_name">测试号</a>
            """, at: address)
        let page = try await VisiblePage.extract(from: view, expected: address)
        #expect(page.kind == .article && page.text.contains("第一段正文") && page.text.contains("LINE_END"))
        #expect(!page.text.contains("COMMENT_ONLY"))
        #expect(page.facts.author == "测试号")
        let url = URL(string: "https://reader.example.org/a")!
        let closed = try await show("<body class='has-paywall'><article><p>开头一段，有足够多的文字和标点，只是很小的一部分。</p></article>", at: url)
        #expect(try await VisiblePage.extract(from: closed, expected: url).kind == .link)
    }

    @Test func previewsDoNotMasqueradeAsArticles() async throws {
        let url = URL(string: "https://reader.example.org/read?id=42&token=discard")!
        for prompt in ["<div class='login'>登录后继续阅读</div>", "<div class='subscribe'>订阅后阅读全文</div>",
                       "<button><span>展开全文</span></button>"] {
            let view = try await show("""
                <article><p>这是登录前展示的第一段，有真实的文字和标点，但只是一小部分。</p>
                <span style="position:fixed;left:9999px">OFFSCREEN_MARKER</span>\(prompt)</article>
                """, at: url)
            let page = try await VisiblePage.extract(from: view, expected: url)
            #expect(page.kind == .partial)
            #expect(page.address == "https://reader.example.org/read?id=42")
            #expect(!page.text.contains("OFFSCREEN_MARKER"))
        }
        let a = URL(string: "https://reader.example.org/read#A")!
        let b = URL(string: "https://reader.example.org/read#B")!
        let view = try await show("<article><p>Never replace an entirely different page.</p></article>", at: b)
        await #expect(throws: SitePages.Failure.self) { _ = try await VisiblePage.extract(from: view, expected: a) }
        let byCode = URL(string: "https://reader.example.org/read?code=A")!
        let other = URL(string: "https://reader.example.org/read?code=B")!
        let jumped = try await show("<article><p>This article was not the requested one.</p></article>", at: other)
        await #expect(throws: SitePages.Failure.self) { _ = try await VisiblePage.extract(from: jumped, expected: byCode) }
    }

    @Test func shareCallbackReadsCurrentDOM() async throws {
        let view = try await show("<div id='js_content'><p>当前界面的第一段</p></div>", at: address)
        let url = try #require(VisiblePage.scriptURL)
        let script = try String(contentsOf: url, encoding: .utf8)
        let result = try await view.evaluateJavaScript(script + """
        ;(() => {
          document.getElementById('js_content').innerHTML = '<p>分享瞬间的版本</p>';
          let answer; ExtensionPreprocessingJS.run({completionFunction: x => { answer = x.spark; }});
          return answer;
        })();
        """)
        let page = try #require((result as? String).flatMap(VisiblePage.init(json:)))
        #expect(page.kind == .article && page.text == "分享瞬间的版本")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_WECHAT_GATE"] != nil))
    func verificationIsNotAnArticle() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_WECHAT_GATE"])
        let html = try String(contentsOfFile: path, encoding: .utf8)
        let view = try await show(html, at: address)
        let page = try await VisiblePage.extract(from: view, expected: address)
        #expect(page.kind == .link && page.text.isEmpty)
    }

    @Test func signedInPageAndSelection() async throws {
        let url = URL(string: "https://reader.example.org/paid/13")!
        let view = try await show("""
        <title>会员阅读</title><article><h1>行业回顾</h1>
        <form><input type="password" value="never-keep"><p>excluded-from-form</p></form>
        <p id="content">请登录后阅读全文</p>
        <p hidden>never-share-hidden</p><p style="display:none">not-yet-visible</p>
        </article>
        """, at: url)
        let closed = try await VisiblePage.extract(from: view, expected: url)
        #expect(closed.kind == .link && closed.text.isEmpty)
        _ = try await view.evaluateJavaScript("""
            document.getElementById('content').innerHTML = '会员第一段。<strong>核心结论</strong>需要可追溯的原始证据。这里是第二句和足够长的说明。';void 0
            """)
        let a = try await VisiblePage.extract(from: view, expected: url)
        #expect(a.kind == .article && a.text.contains("**核心结论**"))
        #expect(!["excluded-from-form", "never-keep", "never-share-hidden", "not-yet-visible"].contains { a.text.contains($0) })
        _ = try await view.evaluateJavaScript("getSelection().selectAllChildren(document.querySelector('strong'));void 0")
        let selected = try await VisiblePage.extract(from: view, expected: url)
        #expect(selected.kind == .selection && selected.text.contains("核心结论") && !selected.text.contains("第二句"))
        _ = try await view.evaluateJavaScript("getSelection().removeAllRanges();document.querySelector('article').textContent='版本B';void 0")
        try await roundTrip(a, marker: "会员第一段")
        let other = URL(string:"https://reader.example.org/paid/14")!
        do {
            _ = try await VisiblePage.extract(from: view, expected: other)
            Issue.record("The page changed while the share action was open.")
        } catch is SitePages.Failure {}
    }

    private func pictures(_ blocks: [ArticleBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block.kind {
            case .image(_, let source): return ArticleBlock.attachment(source).map { [$0] } ?? []
            case .quote(let inner): return pictures(inner)
            default: return []
            }
        }
    }

    private func roundTrip(_ page: VisiblePage, marker: String, expectedImages: Int? = nil) async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "spark-visible-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let inbox = InboxFolder(tmp.appending(path: "Inbox"))
        _ = try inbox.add(title: page.title, shared: true, visiblePage: page)
        let item = try #require(inbox.load().items.first)
        let files = try item.files.map { file in try #require(inbox.data(file, of: item.id)) }
        let folder = tmp.appending(path: "offline")
        let id = try await LocalLibrary(folder).collect(item, files: files)
        for _ in 1...2 {
            let reader = LocalLibrary(folder)
            let entry = try #require(try await reader.entry(id))
            let body = try await reader.text(entry)
            let complete = body.contains(marker) && !body.contains("版本B")
            try #require(complete)
            #expect(try await reader.waiting().isEmpty)
            if let expectedImages {
                let local = pictures(ArticleBlock.parse(body))
                #expect(local.count == expectedImages)
                #expect(entry.files.count == Set(page.embedded.values).count)
                #expect(Set(local) == Set(entry.files.map(\.name)))
            }
            for file in entry.files {
                let bytes = try #require(try await reader.data(of: file.name, in: id))
                #expect(!bytes.isEmpty && body.contains(file.name))
                let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
                #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
                #expect(CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_OFFLINE_FIXTURES"] != nil))
    func copiedWeChatLibrary() async throws {
        struct Sample: Decodable { let id, embedded: Int }
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_OFFLINE_FIXTURES"])
        let root = URL(filePath: path)
        let cases = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: root.appending(path: "manifest.json")))
        try #require(cases.count == 10)
        for item in cases {
            let html = try String(contentsOf: root.appending(path: "\(item.id).html"), encoding: .utf8)
            let view = try await show(html, at: address)
            let a = try await VisiblePage.extract(from: view, expected: address)
            let start = a.text.contains("REPLAY_START_\(item.id)") || a.text.contains("REPLAY\\_START\\_\(item.id)")
            let end = a.text.contains("REPLAY_END_\(item.id)") || a.text.contains("REPLAY\\_END\\_\(item.id)")
            print("Replay \(item.id) kind=\(a.kind.rawValue) bytes=\(a.text.utf8.count) boundaries=\(start),\(end) images=\(a.embedded.count)/\(item.embedded)")
            #expect(start && end && a.kind == .article)
            #expect(a.embedded.count == item.embedded)
            if start && end { try await roundTrip(a, marker: "REPLAY", expectedImages: item.embedded) }
        }
    }

    /// Run twice, in separate processes. The second process needs only the new
    /// library and its list of local article IDs. No browser or HTML fixtures.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_CLIP_REOPEN"] != nil))
    func offlineRelaunch() async throws {
        struct Saved: Codable { let id: String; let index, count: Int }
        let env = ProcessInfo.processInfo.environment
        let root = URL(filePath: try #require(env["SPARK_CLIP_REOPEN"]))
        let index = root.appending(path: "reopen.json")
        let library = LocalLibrary(root.appending(path: "Library"))
        if let source = env["SPARK_OFFLINE_FIXTURES"] {
            try #require(!FileManager.default.fileExists(atPath: index.path))
            let inbox = InboxFolder(root.appending(path: "Inbox"))
            var saved = [Saved]()
            for n in 1...10 {
                let path = URL(filePath: source).appending(path: "\(n).html")
                let view = try await show(String(contentsOf: path, encoding: .utf8), at: address)
                let page = try await VisiblePage.extract(from: view, expected: address)
                let item = try inbox.add(title: page.title, visiblePage: page)
                let files = try item.files.map { file in try #require(inbox.data(file, of: item.id)) }
                let id = try await library.collect(item, files: files)
                saved.append(Saved(id: id, index: n, count: page.embedded.count))
            }
            try JSONEncoder().encode(saved).write(to: index, options: .withoutOverwriting)
            return
        }
        let saved = try JSONDecoder().decode([Saved].self, from: Data(contentsOf: index))
        try #require(Set(saved.map(\.id)).count == 10)
        var images = 0
        for sample in saved {
            let row = try #require(try await library.entry(sample.id))
            let text = try await library.text(row).replacing("\\_", with: "_")
            let complete = text.contains("REPLAY_START_\(sample.index)") && text.contains("REPLAY_END_\(sample.index)")
            try #require(complete)
            let refs = pictures(ArticleBlock.parse(text))
            #expect(refs.count == sample.count)
            for ref in refs {
                let data = try #require(try await library.data(of: ref, in: row.id))
                let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
                #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
                images += 1
            }
        }
        #expect(try await library.waiting().isEmpty)
        #expect(images == 60)
    }
}
