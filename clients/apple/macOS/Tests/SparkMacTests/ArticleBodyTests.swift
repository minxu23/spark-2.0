import AppKit
import Testing
import WebKit
@testable import SparkMac

@MainActor struct ArticleBodyTests {
    private let feedURL = URL(string:"https://example.org/feeds/archive.xml")!

    @Test func footnotesAreMarksAndNoAddresses() async throws {
        _ = NSApplication.shared
        let page = try await WebCapture().capture(try #require(URL(string:"https://example.org/wiki/Paper")),requiresBody:true,fixture:"""
        <title>纸</title><article><h1>纸</h1>
          <h2>历史<span class="mw-editsection">[<a href="/edit">编辑</a>]</span></h2>
          <p>第一句话有两处来源，写得足够长，才算是正文的一段。<sup><a href="#note-1">[1]</a></sup><sup><a href="/wiki/Paper#note-2">[2]</a></sup>
            另见<a href="/wiki/Ink#use">墨 [用法]</a>和<a href="https://example.org/wiki/Pen">笔</a>。</p>
          <ol><li id="note-1"><span class="mw-cite-backlink"><b><a href="#ref-1">^</a></b></span> <a href="https://books.example.net/a">某书</a>，第三页。</li>
            <li id="note-2">另一本书。<a href="#ref-2" class="footnote-backref">↩</a></li></ol>
        </article>
        """)
        #expect(page.markdown.contains("才算是正文的一段。[1][2] 另见"))
        #expect(page.markdown.contains("[墨 （用法）](<https://example.org/wiki/Ink#use>)和[笔](<https://example.org/wiki/Pen>)"))
        #expect(page.markdown.contains("1. [某书](<https://books.example.net/a>)，第三页。"))
        #expect(page.markdown.contains("另一本书。"))
        #expect(!page.markdown.contains("Paper#") && !page.markdown.contains("编辑") && !page.markdown.contains("^") && !page.markdown.contains("↩"))
    }

    @Test func rssToApprovedBodyOnTheSameShelfItem() async throws {
        _ = NSApplication.shared
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed = Subscription(title:"合成订阅",kind:"信息",url:feedURL,format:"rss")
        let xml = """
        <rss><channel>
          <item><title>只有链接</title><guid>one</guid><link>../links/one</link></item>
          <item><title>订阅标题</title><guid>two</guid><link>../articles/two</link>
            <description>这里是订阅导语。</description></item>
        </channel></rss>
        """
        let entries = try FeedParser().parse(Data(xml.utf8),source:feedURL)
        #expect(try LocalTasks.store(feed,library:library,entries:entries) == 2)
        let collected = try await LocalLibrary.load(LocalLibrary.scan(location))
        let link = try #require(collected.articles.first {$0.title == "只有链接"})
        let linkPath = try #require(link.documents.first?.path)
        #expect(ArticleBody(article:link,path:linkPath)?.status == .linkOnly)
        #expect(ArticleBody(article:link,path:linkPath)?.url?.absoluteString == "https://example.org/links/one")
        let article = try #require(collected.articles.first {$0.title == "订阅标题"})
        let path = try #require(article.documents.first?.path)
        let original = try #require(article.originals[path])
        let body = try #require(ArticleBody(article:article,path:path))
        #expect(body.status == .unverified)
        let url = try #require(body.url)
        let excerpt = WebCapture.Page(title:"网页原题",markdown:"这里是订阅导语。",url:url)
        #expect(throws:LibraryWriter.Failure.self) {try body.appending(excerpt,to:original)}

        let redirected = try #require(URL(string:"https://www.example.org/editions/two.html"))
        let page = try await WebCapture().capture(redirected,requiresBody:true,fixture:"""
        <title>站点名称</title><base href="./refs/"><article><h1>网页原题</h1>
          <p>这里是订阅导语。</p><p>按照<a href="method">实验方法</a>执行第二步。
          <img src="../figures/sample.png" alt="对照图">
          <img src="https://images.example.net/sample.png" alt="外站图片"></p>
          <p>末段校验词蓝鹭。</p><a href="javascript:void(0)">页面控件</a>
        </article>
        """)
        #expect(page.title == "网页原题")
        #expect(page.markdown.contains("https://www.example.org/editions/refs/method"))
        #expect(page.markdown.contains("https://www.example.org/editions/figures/sample.png"))
        #expect(page.markdown.contains("![外站图片](<https://images.example.net/sample.png>)"))
        #expect(!page.markdown.contains("javascript:"))
        #expect(try LibraryWriter.latest(location,path:path) == original)

        let manualDraft = original + "\n\n手工备注[^note-1]\n\n[^note-1]: 原批注\n"
        let reviewed = try body.appending(page,to:manualDraft)
        #expect(reviewed.hasPrefix(manualDraft))
        #expect(reviewed.contains("[正文来源](<\(redirected.absoluteString)>)"))
        try LibraryWriter.write(location,path:path,text:reviewed,expected:original)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location),replacing:collected)
        #expect(reopened.articles.count == collected.articles.count)
        let updated = try #require(reopened.articles.first {$0.id == article.id})
        #expect(updated.documents.first?.markdown.contains("末段校验词蓝鹭") == true)
        let matches = reopened.index?.candidates("末段校验词蓝鹭")?.map {reopened.articles[$0].id}
        #expect(matches == [article.id])
        #expect(updated.meta.episodeURL == url)
        #expect(ArticleBody(article:updated,path:path)?.status == .reviewed)
        #expect(throws:LibraryWriter.Failure.self) {try body.appending(page,to:reviewed)}
        #expect(try LocalTasks.store(feed,library:reopened,entries:entries) == 0)
        let folder = location.folder.appendingPathComponent((path as NSString).deletingLastPathComponent)
        let backup = try #require(FileManager.default.contentsOfDirectory(atPath:folder.path).first {$0.hasSuffix(".bak")})
        #expect(try String(contentsOf:folder.appendingPathComponent(backup),encoding:.utf8) == original)
    }

    @Test func legacyDraftKeepsNotesAndRejectsConcurrentChange() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let path = "Spark/信息跟进/旧源/记录.md"
        let original = "# 旧文\r\n\r\n- 原文链接：https://example.org/story\r\n\r\n## 小结\r\n\r\n旧导语[^note-1]\r\n\r\n## 原文\r\n\r\n[阅读原文](https://example.org/story)\r\n\r\n[^note-1]: 人工批注\r\n"
        try LibraryWriter.write(location,path:path,text:original)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let article = try #require(library.articles.first)
        let body = try #require(ArticleBody(article:article,path:path))
        #expect(body.status == .unverified)
        let url = try #require(body.url)
        let page = WebCapture.Page(title:"网页",markdown:"新增段落用于离线阅读。",url:url)
        let draft = try body.appending(page,to:original)
        #expect(draft.hasPrefix(original))
        #expect(draft.contains("\r\n## 补取的网页正文\r\n"))
        let crossSite = WebCapture.Page(title:"跳转",markdown:page.markdown,url:URL(string:"https://different.example/story")!)
        #expect(throws:LibraryWriter.Failure.self) {try body.appending(crossSite,to:original)}
        let later = original + "\r\n另一窗口的改动\r\n"
        try LibraryWriter.write(location,path:path,text:later,expected:original)
        #expect(throws:LibraryWriter.Conflict.self) {
            try LibraryWriter.write(location,path:path,text:draft,expected:original)
        }
        #expect(try LibraryWriter.latest(location,path:path) == later)
    }

    @Test(arguments:[
        "<article><h1>标题</h1><p>加载中…</p></article>",
        "<article><h1>加载中…</h1><img src='/loading.png' alt='占位图'></article>",
        "<article><h1>文章标题</h1><button>加载中…</button><img src='/loading.png' alt='占位图'></article>",
        "<article><h1>标题</h1><p><a href='/essay'>阅读全文</a></p></article>",
        "<article><h1>标题</h1><p>这里是网页导语。</p><a href='/essay'>Continue reading on the blog</a></article>",
        "<article><h1>文章标题</h1><p>这是公开导语。</p><a href='/login'>Sign in to continue reading</a></article>",
        "<main><article><h1>文章标题</h1><p>这是公开导语。</p><div>登录后阅读</div></article></main>",
        "<main><article><h1>文章标题</h1><p>这是公开导语。</p></article><div><span>登录后</span> <span>阅读</span></div></main>",
        "<main><h1>欢迎</h1><form><p>账户</p><input type='password'></form></main>",
        "<div><h2>环境异常</h2><p>当前环境异常，完成验证后即可继续访问。</p><a href='#'>去验证</a></div>",
        "<main><h1>404 Not Found</h1><p>The requested page has moved.</p></main>"
    ])
    func rejectsNonArticles(_ html:String) async throws {
        _ = NSApplication.shared
        do {
            _ = try await WebCapture().capture(feedURL,requiresBody:true,fixture:html)
            Issue.record("不可读页面进入了正文草稿")
        } catch let failure as LibraryWriter.Failure {
            #expect(failure.localizedDescription.contains("正文") || failure.localizedDescription.contains("登录"))
        }
    }

    @Test func shortFullArticleMayLinkToAnotherPost() async throws {
        _ = NSApplication.shared
        let address = try #require(URL(string:"https://sample.substack.com/p/story"))
        let prose = String(repeating:"We compared two cities and found differences in load. ",count:6)
        for slug in ["other","story/?utm_source=feed"] {
            let html = "<article><h1>Results</h1><p>\(prose)</p><p><a href='/p/\(slug)'>Read more</a></p></article>"
            do {
                let page = try await WebCapture().capture(address,requiresBody:true,fixture:html)
                #expect(slug == "other" && page.markdown.contains("compared two cities"))
            } catch is LibraryWriter.Failure {
                #expect(slug != "other")
            }
        }
    }

    @Test func keepsArticleWithoutAdvertisingOrComments() async throws {
        _ = NSApplication.shared
        let html = """
        <div class="top-menu"><a href="/">首页</a><a href="/news">新闻</a></div>
        <div class="wrap"><div class="col"><h1>新的并网规则</h1>
          <p>电网公司在十一月公布了新的并网规则，要求所有新建的数据中心提前两年提交负载预测。</p>
          <div class="ad-slot"><p>限时优惠，立即购买。</p></div><p>广告</p>
          <p>研究人员比较了三个地区的记录，发现实际用电量比最初的估计低了大约百分之十五。</p>
          <img src="/figures/load.png" alt="负载曲线">
          <section id="related-work"><h2>相关工作</h2><p>另一组研究采用同样的方法，在两年之后得到了接近的结果。</p></section>
          <h2>参考资料</h2><ul><li><a href="/a">论文甲</a></li><li><a href="/b">论文乙</a></li></ul>
          <div><h3>相关阅读</h3><ul><li><a href="/1">另一篇文章的标题</a></li></ul></div>
        </div><div id="comments"><p>读者留言写得很长，也有完整的句子，不过它并不属于这篇文章。</p></div></div>
        """
        let page = try await WebCapture().capture(feedURL,requiresBody:true,fixture:html)
        #expect(page.title == "新的并网规则")
        for kept in ["提前两年提交负载预测","低了大约百分之十五","figures/load.png","接近的结果","论文甲"] {
            #expect(page.markdown.contains(kept),"缺少 \(kept)")
        }
        for clutter in ["首页","立即购买","广告","相关阅读","另一篇文章","读者留言"] {
            #expect(!page.markdown.contains(clutter),"多出 \(clutter)")
        }
        // A section page is read for its links, so nothing is taken out of it.
        let section = try await WebCapture().capture(feedURL,fixture:html)
        #expect(section.markdown.contains("另一篇文章"))
    }

    @Test func keepsLinksImagesAndNumbersOfAnArticle() async throws {
        _ = NSApplication.shared
        let text = String(repeating:"研究人员比较了三个地区的用电记录，结果低于最初的估计。",count:4)
        let html = """
        <article><h1><a href="/">示例网站</a></h1><h1>新的并网规则</h1><p>\(text)</p>
          <table><tr><th>项目</th></tr><tr><td><a href="/tool">工具</a></td></tr><tr><td><img src="/chart.png" alt="图表"></td></tr></table>
          <ol><li>提交预测</li><li>等待审核</li></ol><p>见<a href="http://papers.example.org/t.pdf">论文</a>。</p><p>喜欢的话可以 <a href="/s">subscribe to them</a>，这样能及时看到后续的比较结果。</p><h2>Subscribe to events</h2><p>\(text)</p>
          <a class="btn" href="/more">Sign up</a>
          <div class="news-group"><h2>Related posts</h2><div><article class="card"><h3>另一篇文章</h3><a href="/b"><div>Learn more</div></a></article></div></div>
        </article>
        """
        let page = try await WebCapture().capture(feedURL,requiresBody:true,fixture:html)
        #expect(page.title == "新的并网规则")
        for kept in ["/tool>","/chart.png>","1. 提交预测","2. 等待审核","http://papers.example.org/t.pdf","subscribe to them","Subscribe to events"] {
            #expect(page.markdown.contains(kept),"缺少 \(kept)")
        }
        for clutter in ["Related posts","另一篇文章","Learn more","Sign up"] {
            #expect(!page.markdown.contains(clutter),"多出 \(clutter)")
        }
    }

    @Test func explainsThatAPaidArticleIsIncomplete() async throws {
        _ = NSApplication.shared
        let text = String(repeating:"这是公开的开头部分，说明了研究的背景。",count:12)
        let html = "<article><h1>付费文章</h1><p>\(text)</p><div class='paywall'><h3>Continue reading</h3><p>Already a subscriber?</p></div></article>"
        do {
            _ = try await WebCapture().capture(feedURL,requiresBody:true,fixture:html)
            Issue.record("只有开头的付费文章进入了正文草稿")
        } catch let failure as LibraryWriter.Failure {
            #expect(failure.localizedDescription.contains("需要订阅"))
        }
    }

    @Test func webCaptureBlocksImageRequestsBeforeLoading() async throws {
        _ = NSApplication.shared
        let control = WKWebViewConfiguration()
        control.websiteDataStore = .nonPersistent()
        #expect(try await imageRequests(using:control) == 1)
        let protected = try await WebCapture.configuration()
        #expect(try await imageRequests(using:protected) == 0)
    }

    private func imageRequests(using config:WKWebViewConfiguration) async throws -> Int {
        let probe = ImageRequestProbe()
        config.setURLSchemeHandler(probe,forURLScheme:"spark-image-probe")
        let view = WKWebView(frame:CGRect(x:0,y:0,width:320,height:240),configuration:config)
        try await probe.load(view)
        let script = """
        await new Promise(resolve => {
          const image = new Image()
          image.onerror = image.onload = resolve
          image.src = 'spark-image-probe://third-party.invalid/pixel.png'
          setTimeout(resolve, 1000)
        })
        return true
        """
        try await withCheckedThrowingContinuation { (ready:CheckedContinuation<Void,Error>) in
            view.callAsyncJavaScript(script,arguments:[:],in:nil,in:.page) { result in
                ready.resume(with:result.map {_ in ()})
            }
        }
        return probe.requests
    }
}

@MainActor private final class ImageRequestProbe:NSObject,WKURLSchemeHandler,WKNavigationDelegate {
    private(set) var requests = 0
    private var navigation:CheckedContinuation<Void,Error>?

    func load(_ view:WKWebView) async throws {
        try await withCheckedThrowingContinuation { ready in
            navigation = ready
            view.navigationDelegate = self
            view.loadHTMLString("<p>离线图片请求探针</p>",baseURL:nil)
        }
    }

    func webView(_ view:WKWebView,didFinish page:WKNavigation!) {
        navigation?.resume()
        navigation = nil
    }

    func webView(_ view:WKWebView,didFailProvisionalNavigation page:WKNavigation!,withError error:Error) {
        navigation?.resume(throwing:error)
        navigation = nil
    }

    func webView(_ webView:WKWebView,start task:WKURLSchemeTask) {
        requests += 1
        task.didFailWithError(URLError(.resourceUnavailable))
    }

    func webView(_ webView:WKWebView,stop task:WKURLSchemeTask) {}
}
