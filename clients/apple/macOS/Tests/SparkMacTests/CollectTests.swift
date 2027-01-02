import Foundation
import SparkCapture
import Testing
@testable import SparkMac

@MainActor @Suite(.serialized)
struct CollectTests {
    private func workspace() async throws -> Workspace {
        let location = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(location, path: "Spark/剪藏/旧.md", text: LibraryWriter.document("旧", kind: "剪藏", source: "example.com", body: "正文", link: "https://example.com/old"))
        return Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(location)), defaults: nil)
    }

    @Test func postKeepsAuthorUnlessExplicitlyFiled() async throws {
        let workspace = try await workspace()
        let jobs = try #require(workspace.jobs)
        for (id, given) in [("20",""),("21","访谈")] {
            var filing = LinkFiling()
            filing.source = given
            jobs.collect(LinkIntake("https://x.com/jack/status/" + id), filing, workspace: workspace, approval:nil, read: { url in
                .init(title:"post" + id,markdown:"正文",url:url,author:"jack")
            })
            await jobs.waitUntilIdle()
            let article = try #require(workspace.articles.first { $0.title == "post" + id })
            #expect(article.source == (given.isEmpty ? "jack" : given))
        }
    }

    /// 「单集收录」丢过入口：播客页打开的收录表单从播客分类开始，存下的单期不订阅节目。
    @Test func podcastPageCollectsOneEpisodeWithoutSubscribing() async throws {
        let workspace = try await workspace()
        workspace.collectEpisode()
        #expect(workspace.showTools && workspace.toolTab == "网页链接" && workspace.collectKind == "播客")
        let jobs = try #require(workspace.jobs)
        var filing = LinkFiling()
        filing.kind = try #require(workspace.collectKind)
        jobs.collect(LinkIntake("https://example.com/episode"), filing, workspace: workspace, approval: nil, read: { url in
            .init(title: "合成单期", markdown: "合成正文。", url: url)
        })
        await jobs.waitUntilIdle()
        #expect(workspace.articles.first { $0.title == "合成单期" }?.kind == "播客")
        #expect(jobs.subscriptions.isEmpty)
        workspace.tools("网页链接")
        #expect(workspace.collectKind == nil)
    }

    @Test func oneVideoIsFiledUnderItsChannel() throws {
        var source = MeetingSource()
        let url = try #require(URL(string: "https://www.youtube.com/watch?v=abcdefghijk"))
        try source.add(Data(#"{"id":"abcdefghijk","title":"合成单期","channel":"合成频道"}"#.utf8), from: url)
        #expect(source.title.isEmpty && source.channel == "合成频道" && source.topics.map(\.title) == ["合成单期"])
        try source.add(Data(#"{"id":"bcdefghijkl","title":"另一期","channel":"另一频道"}"#.utf8), from: url)
        #expect(source.channel.isEmpty)
    }

    @Test func linksAreSortedIntoPagesAndEpisodes() {
        let links = LinkIntake("""
            https://example.com/a
            https://example.com/a#part
              https://www.youtube.com/watch?v=abcdefghijk&list=PL0123456789

            https://www.youtube.com/playlist?list=PL0123456789
            """)
        #expect(links.isReady && links.pages.map(\.path) == ["/a"])
        #expect(links.summary == "1 个网页，1 期节目，1 个播放列表")
        #expect(!LinkIntake("").isReady && LinkIntake("").problem.isEmpty)
        for wrong in ["随便写的", "http://example.com/a", "https://www.youtube.com/@example"] {
            #expect(!LinkIntake("https://example.com/a\n" + wrong).isReady)
        }
    }

    @Test func weChatDeduplicatesWithinAndAcrossBatchesWithoutChangingSignedLinks() async throws {
        let short = "https://mp.weixin.qq.com/s/fixture"
        let signed = "https://mp.weixin.qq.com/s?__biz=A%2BB&mid=42&idx=2&signature=C%2fD%2bE"
        let workspace = try await workspace()
        let library = try #require(workspace.local)
        try LibraryWriter.write(library.location, path: "Spark/剪藏/旧公众号.md",
                                text: LibraryWriter.document("旧公众号", kind: "剪藏", source: "公众号", body: "旧正文", link: short + "，"))
        workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library))
        let jobs = try #require(workspace.jobs)
        let mixed = LinkIntake([short + "，", short, signed, signed + "#top"].joined(separator: "\n"))
        #expect(mixed.summary == "2 个网页")
        #expect(mixed.pages.map(\.absoluteString) == [short, signed])
        var read = [String]()
        jobs.collect(mixed, LinkFiling(), workspace: workspace, approval: nil, read: { url in
            read.append(url.absoluteString)
            return .init(title: "签名文章", markdown: "合成正文。", url: url)
        })
        await jobs.waitUntilIdle()
        #expect(read == [signed])
        #expect(jobs.importSummary == "网页：已收录 1 · 原来就有 1 · 未完成 0")
        #expect(workspace.articles.filter { $0.title == "签名文章" }.map { $0.meta.episodeURL?.absoluteString } == [signed])
        jobs.collect(LinkIntake(short + "，\n" + signed), LinkFiling(), workspace: workspace, approval: nil, read: { url in
            Issue.record("Already archived: \(url)")
            throw URLError(.unsupportedURL)
        })
        await jobs.waitUntilIdle()
        #expect(jobs.importSummary == "网页：已收录 0 · 原来就有 2 · 未完成 0")
        #expect(workspace.articles.count == 3 && jobs.linkDraft.isEmpty)
    }

    @Test func papersAreKnownByTheirAddress() throws {
        for (address, isPaper) in [("https://arxiv.org/pdf/2401.00001", true), ("https://example.com/a.PDF", true), ("https://arxiv.org/abs/2401.00001", false),
                                   ("https://notarxiv.org/pdf/1", false)] {
            #expect(LinkIntake.isPaper(try #require(URL(string: address))) == isPaper)
        }
    }

    @Test func pagesAreSavedOnceAndUnreadLinksComeBack() async throws {
        let workspace = try await workspace()
        let jobs = try #require(workspace.jobs)
        let links = LinkIntake("https://example.com/old\nhttps://example.com/new\nhttps://example.com/broken")
        jobs.collect(links, LinkFiling(), workspace: workspace, approval: nil, read: { url in
            if url.path == "/broken" { throw CapturePolicy.HTTPFailure(status: 404) }
            return .init(title: "新文章", markdown: "合成正文", url: url)
        })
        #expect(jobs.busy)
        await jobs.waitUntilIdle()
        #expect(workspace.articles.filter { $0.title == "新文章" }.map(\.kind) == ["剪藏"])
        #expect(workspace.articles.count == 2)
        #expect(jobs.linkDraft == "https://example.com/broken")
        #expect(jobs.importSummary.hasPrefix("网页：已收录 1 · 原来就有 1 · 未完成 1\nexample.com · "))
        #expect(jobs.importSummary.contains(CapturePolicy.HTTPFailure(status: 404).localizedDescription))
    }

    @Test func aNoteOutlastsTheAppWithoutItsFile() throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let defaults = try #require(UserDefaults(suiteName: testSuite("Collect-\(UUID())")))
        var note = LibraryTools.Drafts.Capture()
        note.body = "# 第一行\n第二行"
        note.kind = "论文"
        note.pdf = .init(data: Data("synthetic".utf8), ext: "pdf")
        #expect(note.name == "第一行")
        let jobs = LibraryJobs(location, defaults: defaults)
        jobs.noteDraft = note
        #expect(jobs.noteDraft?.pdf != nil)
        let later = LibraryJobs(location, defaults: defaults)
        #expect(later.noteDraft?.body == note.body && later.noteDraft?.kind == "论文" && later.noteDraft?.pdf == nil)
        later.noteDraft = nil
        #expect(LibraryJobs(location, defaults: defaults).noteDraft == nil)
    }

    @Test func aFeedIsReadBeforeItIsAdded() async throws {
        let feed = """
            <rss><channel><title><![CDATA[深空 &amp; 通讯]]></title>
            <item><title>旧</title><guid>1</guid><pubDate>Mon, 1 Dec 2025 08:00:00 +0000</pubDate><enclosure url="https://example.com/1.mp3"/></item>
            <item><title>新</title><guid>2</guid><pubDate>Tue, 2 Dec 2025 08:00:00 +0000</pubDate><enclosure url="https://example.com/2.mp3"/></item>
            </channel></rss>
            """
        let page = "<html><head><title>首页</title><link rel=\"alternate\" type=\"application/rss+xml\" href=\"/feed.xml\"></head></html>"
        let fetch: FeedCheck.Fetch = { url in
            switch url.path {
            case "/feed.xml": Data(feed.utf8)
            case "/plain": Data("<html><title>栏目</title></html>".utf8)
            case "/text": Data("只有文字".utf8)
            default: Data(page.utf8)
            }
        }
        let found = try await FeedCheck.read(try #require(FeedCheck.address("example.com")), fetch: fetch)
        #expect(found.url.absoluteString == "https://example.com/feed.xml" && found.format == "rss")
        #expect(found.title == "深空 & 通讯" && found.latest == "新" && found.count == 2 && found.hasAudio)
        let column = try await FeedCheck.read(try #require(FeedCheck.address("https://example.com/plain")), fetch: fetch)
        #expect(column.format == "article" && column.title == "栏目")
        let text = try #require(FeedCheck.address("https://example.com/text"))
        await #expect(throws: LibraryWriter.Failure.self) { try await FeedCheck.read(text, fetch: fetch) }
        #expect(FeedCheck.address("http://example.com") == nil && FeedCheck.address("https://a:b@example.com") == nil)
    }
}
