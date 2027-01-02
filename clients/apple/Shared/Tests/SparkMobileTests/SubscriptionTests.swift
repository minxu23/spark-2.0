import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Subscriptions that the phone reads by itself. Nothing here goes to a network.
@MainActor @Suite final class SubscriptionTests {
    private final class Web: @unchecked Sendable {
        private let lock = NSLock()
        private var pages = [String: Result<String, any Error>]()
        private var visits = [String: Int]()
        /// Where a page says that it stays, when it lies elsewhere for a while.
        private var lasting = [String: URL]()
        func stays(_ address: String, at other: String) { lock.withLock { lasting[address] = URL(string: other) } }

        func count(_ address: String) -> Int { lock.withLock { visits[address] ?? 0 } }

        subscript(address: String) -> Result<String, any Error>? {
            get { lock.withLock { pages[address] } }
            set { lock.withLock { pages[address] = newValue } }
        }

        var load: Subscriptions.Load {
            { [self] request in
                let url = request.url!
                lock.withLock { visits[url.absoluteString, default: 0] += 1 }
                // A later page of a list is asked for at the same address.
                let isLater = request.httpBody.map { String(decoding: $0, as: UTF8.self).contains("\"continuation\"") } ?? false
                // A page of a list can name more than the continuation of its videos.
                let isOther = request.httpBody.map { String(decoding: $0, as: UTF8.self).contains("\"section\"") } ?? false
                guard let page = self[url.absoluteString + (isOther ? "#other" : isLater ? "#later" : "")] else { throw FeedSource.Refused(status: 404) }
                return .init(Data(try page.get().utf8), url, lasting: lock.withLock { lasting[url.absoluteString] })
            }
        }
    }

    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-feeds-" + UUID().uuidString)
    private let web = Web()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func session() -> MobileSession {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, loadFeed: web.load, send: FakeService().send)
        held.append(session)
        return session
    }

    private static let long = String(repeating: "这是正文里的一句话。", count: 100)

    private static func rss(_ items: [(name: String, day: Int)], text: String = long) -> String {
        "<?xml version=\"1.0\"?><rss xmlns:content=\"http://purl.org/rss/1.0/modules/content/\"><channel><title>海边 &amp;amp; 书房</title><image><title>图</title></image>"
            + items.map { "<item><title>\($0.name)</title><link>https://example.com/\($0.name)</link><guid>\($0.name)</guid><pubDate>\(String(format: "%02d", $0.day)) Dec 2026 08:00:00 +0000</pubDate><content:encoded><![CDATA[<p>\(text)</p>]]></content:encoded></item>" }.joined()
            + "</channel></rss>"
    }

    private func titles(_ session: MobileSession) async throws -> [String] {
        let library = try #require(session.local)
        await library.shelf.reload()
        return library.shelf.items.map(\.title)
    }

    private func subscribed(_ session: MobileSession, start: Int = 2) async throws -> Subscriptions {
        web["https://example.com/feed"] = .success(Self.rss([("c", 3), ("b", 2), ("a", 1)]))
        session.showLibrary()
        let feeds = try #require(session.subscriptions), offer = try await feeds.look("example.com/feed")
        #expect(offer.title == "海边 & 书房" && offer.kind == "信息" && offer.recent == ["c", "b", "a"])
        #expect(await feeds.add(offer, title: offer.title, kind: offer.kind, group: "", start: start))
        return feeds
    }

    @Test func theLatestComeFirstAndOnlyNewOnesAfterwards() async throws {
        let session = session(), feeds = try await subscribed(session)
        #expect(try await titles(session) == ["c", "b"])
        await feeds.check()
        #expect(try await titles(session) == ["c", "b"])
        #expect(feeds.result == "没有新内容。")
        web["https://example.com/feed"] = .success(Self.rss([("d", 4), ("c", 3), ("b", 2), ("a", 1)]))
        await feeds.check()
        #expect(try await titles(session) == ["d", "c", "b"])
        #expect(feeds.result == "收到1篇新内容。" && feeds.progress == nil)
        let item = try #require(session.local?.shelf.items.first)
        #expect(item.category == "信息" && item.source == "海边 & 书房" && item.summary?.hasPrefix("这是正文里的一句话。") == true)
    }

    @Test func aSourceUpdatedByHandIsAskedOnlyOnItsOwn() async throws {
        let session = session(), feeds = try await subscribed(session)
        web["https://other.example.com/feed"] = .success(Self.rss([("x", 1)]))
        let other = try await feeds.look("other.example.com/feed")
        #expect(await feeds.add(other, title: "另一个", kind: other.kind, group: "", start: 1))
        let id = try #require(feeds.feeds.first { $0.address.contains("//example.com") || $0.address.hasPrefix("example.com") }).id
        feeds.setManual(id, true)
        web["https://example.com/feed"] = .success(Self.rss([("d", 4), ("c", 3), ("b", 2), ("a", 1)]))
        await feeds.checkIfDue(now: .now.addingTimeInterval(7_200))
        await feeds.check()
        await feeds.check(Set(feeds.feeds.map(\.id)))
        #expect(!(try await titles(session)).contains("d"))
        await feeds.check([id])
        #expect(try await titles(session).contains("d"))
    }

    @Test func aShowThatMovesBringsNothingTwice() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions), episodes = try #require(session.episodes)
        func show(_ host: String, _ days: [Int]) -> String {
            "<rss><channel><title>电台</title>" + days.map { "<item><title>第\($0)期</title><guid>\(host)\($0)</guid><pubDate>\(String(format: "%02d", $0)) Dec 2026 08:00:00 +0000</pubDate><enclosure url=\"https://\(host)/\($0).mp3\" type=\"audio/mpeg\"/></item>" }.joined() + "</channel></rss>"
        }
        web["https://example.com/feed"] = .success(show("one.example", [3, 2, 1]))
        let offer = try await feeds.look("https://example.com/feed")
        #expect(await feeds.add(offer, title: "电台", kind: "播客", group: "", start: 3))
        web["https://example.com/feed"] = .success(show("two.example", [3, 2, 1]))
        await feeds.check()
        #expect(try await titles(session).count == 3 && feeds.result == "没有新内容。" && episodes.jobs.isEmpty)
    }

    /// A few kilobytes became hundreds of megabytes, and Spark ended whenever it was opened.
    @Test func aLongAddressInManyLinksStaysSmall() throws {
        func read(_ link: String, _ count: Int, from source: String = "https://example.com/feed") throws -> FeedItem {
            let body = String(repeating: "<a href=b>x</a> ", count: count)
            return try #require(FeedReader.read(Data("<rss><channel><title>x</title><item><title>t</title><link>\(link)</link><guid>g</guid><description><![CDATA[\(body)]]></description></item></channel></rss>".utf8), from: URL(string: source)!)?.items.first)
        }
        let long = "https://example.com/" + String(repeating: "a", count: 20_000) + "/"
        #expect(try read(long, 5000).text.utf8.count < 1_000_000 && read(long, 5000).link.isEmpty)
        #expect(try read("", 5000, from: long).text.utf8.count < 100_000)
        let allowed = "https://example.com/" + String(repeating: "a", count: 1900) + "/", many = try read(allowed, 50_000)
        #expect(many.text.utf8.count < 2_100_000 && many.text.contains("](<https://example.com/a") && many.text.hasSuffix("x"))
        // A picture inside a link has the address of the link written again.
        func item(_ link: String, _ body: String) -> String { "<item><title>t</title><link>\(link)</link><guid>g</guid><description><![CDATA[\(body)]]></description></item>" }
        func all(_ items: String, from source: String = "https://example.com/feed") throws -> [FeedItem] {
            try #require(FeedReader.read(Data(("<rss><channel>" + items + "</channel></rss>").utf8), from: URL(string: source)!)).items
        }
        #expect(try all(item(allowed, "<a href=b>" + String(repeating: "x<img src=//a.b>", count: 20_000)))[0].text.utf8.count < 2_500_000)
        // The addresses of the items themselves.
        let short = try all(String(repeating: "<item><title>a</title><link>b</link></item>", count: 20_000), from: allowed)
        #expect(short.count == 20_000 && short.reduce(0) { $0 + $1.link.utf8.count } < 8_100_000)
        // One that is only long stays.
        let counted = "https://example.com/?to=" + String(repeating: "a", count: 3000)
        #expect(try all(item(counted, "短"))[0].link == counted && all(item(counted, "短"))[0].isWhole == false)
        // All the texts of a feed together.
        let feed = try #require(FeedReader.read(Data(("<rss><channel>" + String(repeating: item(allowed, String(repeating: "<a href=b>x</a> ", count: 5000)), count: 60) + "</channel></rss>").utf8), from: URL(string: "https://example.com/feed")!))
        #expect(feed.items.count == 60 && feed.items.reduce(0) { $0 + $1.text.utf8.count } < 16_000_000)
    }

    @Test func aFeedMadeToGrowStaysSmallAndQuick() throws {
        func text(_ body: String) throws -> FeedItem {
            try #require(FeedReader.read(Data("<rss><channel><item><title>a\(String(repeating: "\u{301}", count: 100_000))</title><link>https://example.com/a</link><description><![CDATA[\(body)]]></description></item></channel></rss>".utf8), from: URL(string: "https://example.com/feed")!)?.items.first)
        }
        let took = try ContinuousClock().measure {
            // Every line inside eight quotes, and items far down in a list.
            let quote = String(repeating: "<blockquote>", count: 8), end = String(repeating: "</blockquote>", count: 8)
            #expect(try text(quote + "<pre>a" + String(repeating: "\n", count: 900_000) + "b</pre>" + end).text.utf8.count < 3_000_000)
            #expect(try text(String(repeating: "<ul>", count: 9) + String(repeating: "<li>x", count: 150_000)).text.utf8.count < 3_000_000)
            // Marks without end on one letter, and pictures that say nothing.
            let marks = try text("a" + String(repeating: "<i>\u{301}", count: 100_000))
            #expect(marks.title.unicodeScalars.count <= 16_000 && marks.title.short(300).unicodeScalars.count <= 1200)
            _ = try text(String(repeating: "<img>", count: 180_000))
        }
        #expect(took < .seconds(60), "\(took)")
        let many = String(repeating: "<item><guid>1</guid><title>a</title></item>", count: 30_000)
        #expect(FeedReader.read(Data(("<rss><channel>" + many + "</channel></rss>").utf8), from: URL(string: "https://example.com/feed")!)?.items.count == FeedReader.most)
        #expect(FeedItem.stamp("甲") == String(SparkTransport.fingerprint(Data("甲".utf8)).prefix(20)))
    }

    /// Each beginning of a picture looked for its end through all the others.
    @Test func manyHalfPicturesAreReadQuickly() async {
        for part in ["![", "![](<", "![](<https:", "![](https:", "![a](https://a.b/c)`", "](<", "](", "[![](https://a.b/c)](<"] {
            let text = String(repeating: part, count: 200_000 / part.count)
            let took = ContinuousClock().measure {
                _ = FeedReader.read(Data("<rss><channel><item><title>t</title><link>https://example.com/a</link><description><![CDATA[\(text)<p>x</p>]]></description></item></channel></rss>".utf8), from: URL(string: "https://example.com/feed")!)
                _ = PagePictures.apart(text)
                _ = Bilingual.words("https://a.b/ " + text)
            }
            #expect(took < .seconds(20), "\(part) \(took)")
        }
    }

    @Test func aPlaceThatIsGoneLeadsBackToTheFirstAddress() async throws {
        let old = "https://old.example/feed", new = "https://new.example/feed"
        web[old] = .failure(FeedSource.Refused(status: 410))
        web[new] = .success(Self.rss([("a", 1)]))
        let source = FeedSource(load: web.load), feed = Feed(title: "x", kind: "信息", address: new, feed: old, start: 1)
        #expect(try await source.read(feed).lasting.absoluteString == new)
        web[new] = .failure(FeedSource.Refused(status: 500))
        await #expect(throws: FeedSource.Refused(status: 410)) { try await source.read(feed) }
        web[new] = .failure(URLError(.notConnectedToInternet))
        await #expect(throws: URLError.self) { try await source.read(feed) }
        // One that answers with something else for a moment is not left.
        web[old] = .failure(FeedSource.Refused(status: 503))
        web[new] = .success(Self.rss([("a", 1)]))
        await #expect(throws: FeedSource.Refused(status: 503)) { try await source.read(feed) }
    }

    @Test func aPassingDetourIsNotRemembered() async throws {
        let session = session(), feeds = try await subscribed(session)
        web.stays("https://example.com/feed", at: "https://new.example.com/feed")
        await feeds.check()
        #expect(feeds.feeds.first?.feed == "https://new.example.com/feed")
        // The new place is gone, and what the person entered still works.
        web.stays("https://example.com/feed", at: "https://example.com/feed")
        web["https://example.com/feed"] = .success(Self.rss([("d", 4), ("c", 3)]))
        await feeds.check()
        #expect(feeds.feeds.first?.feed == "https://example.com/feed" && feeds.failed.isEmpty)
        #expect(try await titles(session) == ["d", "c", "b"])
    }

    /// Asks the system itself, because only it calls the delegate.
    @Test func onlyALastingWayIsRemembered() async throws {
        let session = URLSession(configuration: .ephemeral), task = session.dataTask(with: URL(string: "https://a.example/")!)
        func way(_ steps: [(Int, String)]) async -> (URL?, URLRequest?) {
            let way = FeedSource.Redirects()
            var last: URLRequest?
            for (status, address) in steps {
                var next = URLRequest(url: URL(string: address)!)
                next.setValue("https://a.example/", forHTTPHeaderField: "Referer")
                let response = HTTPURLResponse(url: URL(string: "https://a.example/")!, statusCode: status, httpVersion: nil, headerFields: nil)!
                last = await withCheckedContinuation { done in way.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: next) { done.resume(returning: $0) } }
            }
            return (way.lasting, last)
        }
        #expect(await way([(302, "https://b.example/")]).0 == nil)
        #expect(await way([(301, "http://b.example/"), (307, "https://c.example/"), (301, "https://d.example/")]).0?.absoluteString == "https://b.example/")
        #expect(await way([(308, "https://a.example/x")]).1?.value(forHTTPHeaderField: "Referer") != nil)
        #expect(await way([(302, "https://b.example/x")]).1?.value(forHTTPHeaderField: "Referer") == nil)
        #expect(await way([(301, "http://192.168.1.1/")]).1 == nil)
    }

    @Test func anotherSourceCannotKeepAnArticleAway() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions)
        func subscribe(_ address: String) async throws {
            let offer = try await feeds.look(address)
            #expect(await feeds.add(offer, title: address, kind: "信息", group: "", start: 5))
        }
        web["https://other.example/feed"] = .success(Self.rss([("a", 1)], text: "假的" + Self.long))
        try await subscribe("https://other.example/feed")
        web["https://example.com/feed"] = .success(Self.rss([("a", 1)]))
        try await subscribe("https://example.com/feed")
        #expect(try await titles(session) == ["a", "a"])
        // A third one brings nothing, and neither does the site itself when it is added again.
        web["https://third.example/feed"] = .success(Self.rss([("a", 1)]))
        try await subscribe("https://third.example/feed")
        feeds.remove(try #require(feeds.feeds.first { $0.address == "https://example.com/feed" }).id)
        try await subscribe("https://example.com/feed")
        #expect(try await titles(session) == ["a", "a"])
        #expect(FeedSource.isSite(of: "https://feeds.example.com/x", "https://www.example.com/a") && !FeedSource.isSite(of: "https://a.github.io/x", "https://b.github.io/a"))
        #expect(FeedSource.isSite(of: "https://example.com/feed", "https://blog.example.com/a") && FeedSource.isSite(of: "https://m.example/@a/feed", "https://m.example/@a/1"))
        for (feed, page) in [("https://medium.com/feed/@evil", "https://medium.com/@real/a"), ("https://m.example/@evil/feed", "https://m.example/@real/1"),
                             ("https://feeds.substack.com/x", "https://real.substack.com/p"), ("https://evilexample.com/f", "https://example.com/a")] {
            #expect(!FeedSource.isSite(of: feed, page), "\(feed)")
        }
    }

    @Test func aSourceThatWasLeftKeepsOnlyTheSameArticleAway() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions)
        func subscribe(_ address: String, _ feed: String) async throws {
            web[address] = .success(feed)
            let offer = try await feeds.look(address)
            #expect(await feeds.add(offer, title: address, kind: "信息", group: "", start: 5))
        }
        let real = Self.rss([("a", 1), ("b", 2)])
        // One article by its own name, and one by another.
        try await subscribe("https://other.example/feed", real.replacing("<title>b</title>", with: "<title>假的</title>"))
        feeds.remove(try #require(feeds.feeds.first).id)
        try await subscribe("https://example.com/feed", real)
        #expect(try await titles(session).sorted() == ["a", "b", "假的"])
    }

    @Test func anotherSourceCannotKeepAnEpisodeAway() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions)
        func show(_ host: String, _ title: String) -> String {
            "<rss><channel><title>\(title)</title><item><title>\(title)</title><link>https://\(host)/1</link><guid>\(host)</guid><pubDate>01 Dec 2026 08:00:00 +0000</pubDate><enclosure url=\"https://cdn.example/1.mp3\" type=\"audio/mpeg\"/></item></channel></rss>"
        }
        for (host, title) in [("other.example", "假的"), ("example.com", "真的")] {
            web["https://\(host)/feed"] = .success(show(host, title))
            let offer = try await feeds.look("https://\(host)/feed")
            #expect(await feeds.add(offer, title: title, kind: "播客", group: "", start: 5))
        }
        #expect(Set(try await titles(session)) == ["假的", "真的"])
        // The host of the show names the same episode, whose page lies elsewhere.
        web["https://host.example/feed"] = .success(show("example.com", "真的"))
        let host = try await feeds.look("https://host.example/feed")
        #expect(await feeds.add(host, title: "主机", kind: "播客", group: "", start: 5))
        #expect(try await titles(session).count == 2)
        // Left and added again, it brings nothing twice.
        feeds.remove(try #require(feeds.feeds.first { $0.title == "真的" }).id)
        let offer = try await feeds.look("https://example.com/feed")
        #expect(await feeds.add(offer, title: "真的", kind: "播客", group: "", start: 5))
        #expect(try await titles(session).count == 2)
    }

    @Test func aFalseTitleDoesNotKeepAnEpisodeAwayAfterItsSourceWasLeft() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions)
        for (host, title) in [("other.example", "假的"), ("example.com", "真的")] {
            // The other source names the page of the show.
            web["https://\(host)/feed"] = .success("<rss><channel><title>\(title)</title><item><title>\(title)</title><link>https://example.com/1</link><guid>\(host)</guid><pubDate>01 Dec 2026 08:00:00 +0000</pubDate><enclosure url=\"https://cdn.example/1.mp3\" type=\"audio/mpeg\"/></item></channel></rss>")
            let offer = try await feeds.look("https://\(host)/feed")
            #expect(await feeds.add(offer, title: title, kind: "播客", group: "", start: 5))
            if title == "假的" { feeds.remove(try #require(feeds.feeds.first).id) }
        }
        #expect(Set(try await titles(session)) == ["假的", "真的"])
    }

    @Test func aSearchThatFoundNothingLooksAgainWhenSomethingComes() async throws {
        let session = session(), feeds = try await subscribed(session), list = try #require(session.local?.shelf)
        await list.reload(query: "新来的")
        #expect(list.items.isEmpty)
        web["https://example.com/feed"] = .success(Self.rss([("新来的", 4), ("c", 3)]))
        await feeds.check()
        for _ in 0..<100 where list.items.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(list.items.map(\.title) == ["新来的"])
    }

    @Test func smallMistakesInAFeedAreForgiven() throws {
        let source = URL(string: "https://example.com/feed")!
        func item(_ name: String, _ more: String = "") -> String { "<item><title>\(name)\(more)</title><link>https://example.com/\(name)</link></item>" }
        let text = "\n<?xml version=\"1.0\"?><rss><channel><title>x</title>" + item("a") + item("b", "&nbsp;&hellip;&amp;\u{0B}") + item("c") + "</channel></rss>"
        let found = try #require(FeedReader.read(Data(text.utf8), from: source))
        #expect(found.items.count == 3 && found.items[1].title.hasSuffix("…&"))
    }

    @Test func addressesAtHomeAreNotAsked() async throws {
        for address in ["http://192.168.1.1/a", "https://localhost./a", "https://2130706433/a", "https://0x7f.1/a", "https://100.64.1.1/a", "https://router/a", "https://nas.lan/a", "https://[::1]/a", "https://10.0.0.1/a", "file:///etc/hosts"] {
            #expect(FeedSource.encrypted(URL(string: address)!) == nil, "\(address)")
        }
        #expect(FeedSource.encrypted(URL(string: "http://example.com/a")!)?.absoluteString == "https://example.com/a")
        #expect(FeedSource.encrypted(URL(string: "https://8.8.8.8/a")!) != nil && FeedSource.encrypted(URL(string: "https://100.200.1.1/a")!) != nil)
        await #expect(throws: URLError.self) { _ = try await FeedSource.network(URLRequest(url: URL(string: "http://192.168.1.1/words.vtt")!)) }
    }

    @Test func entitiesInAnyEncodingAreRefused() {
        let text = #"<?xml version="1.0" encoding="UTF-16"?><!DOCTYPE rss [<!ENTITY a "aaaaaaaa"><!ENTITY b "&a;&a;&a;">]><rss><channel><title>x</title><item><title>&b;</title><link>https://example.com/1</link></item></channel></rss>"#
        #expect(FeedReader.read(text.data(using: .utf16)!, from: URL(string: "https://example.com/feed")!) == nil)
    }

    /// The list without dates reaches further back than the feed, and automatic work must not pay for old videos.
    @Test func theListOfAChannelBringsOnlyWhatIsNewer() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions)
        let feed = "https://www.youtube.com/feeds/videos.xml?channel_id=UC" + String(repeating: "a", count: 22)
        func atom(_ ids: [String]) -> String {
            "<feed xmlns:yt=\"y\"><title>频道</title>" + ids.map { "<entry><id>yt:video:\($0)</id><yt:videoId>\($0)</yt:videoId><title>\($0)</title><link href=\"https://www.youtube.com/watch?v=\($0)\"/><published>2026-12-01T08:00:00+00:00</published></entry>" }.joined() + "</feed>"
        }
        web[feed] = .success(atom(["b", "a"]))
        let offer = try await feeds.look(feed)
        #expect(await feeds.add(offer, title: "频道", kind: "播客", group: "", start: 1))
        web[feed] = .failure(FeedSource.Refused(status: 500))
        web["https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"] = .success("{\"contents\":[" + ["new", "b", "old1", "old2"].map {
            "{\"lockupViewModel\":{\"contentType\":\"LOCKUP_CONTENT_TYPE_VIDEO\",\"contentId\":\"\($0)\",\"metadata\":{\"lockupMetadataViewModel\":{\"title\":{\"content\":\"\($0)\"}}}}}"
        }.joined(separator: ",") + "]}")
        await feeds.check()
        #expect(Set(try await titles(session)) == ["b", "new"])
    }

    @Test func aHugeOldListIsReadQuickly() async throws {
        let session = session(), feeds = try await subscribed(session)
        let items = (0..<20_000).map { "<item><title>o\($0)</title><link>https://example.com/o\($0)</link><guid>o\($0)</guid><pubDate>01 Jan 2020 08:00:00 +0000</pubDate></item>" }.joined()
        web["https://example.com/feed"] = .success("<rss><channel><title>t</title>" + items + "</channel></rss>")
        let took = await ContinuousClock().measure { await feeds.check() }
        #expect(took < .seconds(30), "\(took)")
        #expect(try await titles(session) == ["c", "b"])
    }

    @Test func aDeletedArticleAndAnOldOneDoNotComeBack() async throws {
        let session = session(), feeds = try await subscribed(session), library = try #require(session.local)
        #expect(try await titles(session).count == 2)
        let item = try #require(library.shelf.items.first)
        _ = try await session.library!.send { [:] }(Self.request("archive", ["id": item.id, "rev": item.rev]), nil, .init(idle: 1, total: 1))
        try await session.library!.delete(item.id)
        web["https://example.com/feed"] = .success(Self.rss([("c", 3), ("b", 2), ("a", 1)]).replacing("<guid>", with: "<guid>x"))
        await feeds.check()
        #expect(try await titles(session) == ["b"])
    }

    private static func request(_ operation: String, _ body: [String: Any]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://library.invalid/api/v1/" + operation)!)
        request.httpBody = try! JSONSerialization.data(withJSONObject: body)
        return request
    }

    @Test func aDateThatIsStillToComeHidesNothing() async throws {
        let session = session()
        session.showLibrary()
        web["https://example.com/feed"] = .success(Self.rss([("预告", 31)]).replacing("31 Dec 2026", with: "31 Dec 2099"))
        let feeds = try #require(session.subscriptions)
        #expect(await feeds.add(try await feeds.look("https://example.com/feed"), title: "", kind: "信息", group: "", start: 1))
        let today = Date.now.formatted(Date.VerbatimFormatStyle(format: "\(day: .twoDigits) \(month: .abbreviated) \(year: .defaultDigits)", locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: .init(identifier: .gregorian)))
        web["https://example.com/feed"] = .success(Self.rss([("新的", 1)]).replacing("01 Dec 2026", with: today))
        await feeds.check()
        #expect(try await titles(session).contains("新的"))
    }

    @Test func aRestartKeepsTheSubscriptions() async throws {
        _ = try await subscribed(session())
        let second = session()
        second.showLibrary()
        let feeds = try #require(second.subscriptions)
        #expect(feeds.open() && feeds.feeds.map(\.title) == ["海边 & 书房"])
        await feeds.check()
        #expect(try await titles(second) == ["c", "b"])
        await #expect(throws: FeedSource.Failure.self) { try await feeds.look("https://example.com/feed") }
    }

    @Test func aFailureStaysWithItsSourceAndNoNetworkIsNoFailure() async throws {
        let session = session(), feeds = try await subscribed(session)
        web["https://example.com/feed"] = .failure(URLError(.notConnectedToInternet))
        await feeds.check()
        #expect(feeds.failed.isEmpty && feeds.result == "没有网络，连上后再检查。")
        web["https://example.com/feed"] = nil
        await feeds.check()
        #expect(feeds.failed.first?.failure == "地址已经失效（404）。" && feeds.result == "1个来源没有打开：海边 & 书房。")
        #expect(try await titles(session).count == 2)
        web["https://example.com/feed"] = .success(Self.rss([("c", 3)]))
        await feeds.check()
        #expect(feeds.failed.isEmpty)
    }

    @Test func aCheckOfAllAsksTheOthersAfterARoundForSome() async throws {
        let session = session(), feeds = try await subscribed(session)
        web["https://example.org/feed"] = .success(Self.rss([("x", 1)]))
        #expect(await feeds.add(try await feeds.look("https://example.org/feed"), title: "另一个", kind: "信息", group: "", start: 1))
        let first = try #require(feeds.feeds.first { $0.title == "海边 & 书房" }), before = web.count("https://example.org/feed")
        // Neither round is over when the other wish comes.
        async let some: Void = feeds.check([first.id])
        async let all: Void = feeds.check()
        _ = await (some, all)
        #expect(web.count("https://example.org/feed") == before + 1)
    }

    @Test func openingSparkDoesNotAskANewSourceTwice() async throws {
        let session = session()
        session.showLibrary()
        web["https://example.com/feed"] = .success(Self.rss([("a", 1)]))
        let feeds = try #require(session.subscriptions), offer = try await feeds.look("https://example.com/feed")
        // While the first articles are still being written.
        async let added = feeds.add(offer, title: "", kind: "信息", group: "", start: 1)
        async let checked: Void = feeds.checkIfDue()
        _ = await (added, checked)
        #expect(web.count("https://example.com/feed") == 1)
    }

    @Test func theTextOfTheFeedStaysWhenItsPageCannotBeRead() async throws {
        let session = session(), text = String(repeating: "订阅源给的一段文字。", count: 30)
        session.showLibrary()
        web["https://example.com/feed"] = .success(Self.rss([("a", 1)], text: text))
        let feeds = try #require(session.subscriptions), library = session.library!
        #expect(await feeds.add(try await feeds.look("https://example.com/feed"), title: "", kind: "信息", group: "", start: 5))
        let id = try #require(try await library.waiting().first?.id)
        func body() async throws -> String {
            let answer = try await library.send { [:] }(Self.request("read", ["id": id]), nil, .init(idle: 1, total: 1)).0
            return try #require((try JSONSerialization.jsonObject(with: answer) as? [String: Any])?["body"] as? String)
        }
        #expect(try await !body().contains(text))
        #expect(try await library.missed(id, "打不开")?.rev == 2)
        let kept = try await body()
        #expect(kept.contains(text) && !kept.contains(LocalLibrary.placeholder))
        // The page still takes its place later.
        try await library.tryAgain(id)
        _ = try await library.arrived(id, title: "", text: "整篇")
        let whole = try await body()
        #expect(whole.hasSuffix("整篇") && !whole.contains(text))
    }

    @Test func whatTheLastRoundBroughtIsSaidAfterARestart() async throws {
        let first = try await subscribed(session())
        let feeds = try #require(session().subscriptions)
        #expect(feeds.open() && feeds.result == first.result && feeds.result != nil)
    }

    @Test func aShortTextWaitsForItsPage() async throws {
        let session = session()
        session.showLibrary()
        web["https://example.com/feed"] = .success(Self.rss([("a", 1)], text: "只有开头。"))
        let feeds = try #require(session.subscriptions), offer = try await feeds.look("https://example.com/feed")
        #expect(await feeds.add(offer, title: "", kind: "信息", group: "", start: 5))
        let waiting = try await session.library!.waiting()
        #expect(waiting.map(\.address) == ["https://example.com/a"])
        let new = try await session.library!.arrived(waiting[0].id, title: "网页标题", text: "全文")
        #expect(new?.title == "a")
        #expect(try await session.library!.waiting().isEmpty)
    }

    @Test func aPageNamesItsFeed() async throws {
        web["https://example.com"] = .success(#"<html><head><link rel="alternate" type="application/rss+xml" title="Comments" href="/comments/feed"><link href='/feed' type='application/rss+xml' rel='alternate'></head></html>"#)
        web["https://example.com/feed"] = .success(Self.rss([("a", 1)]))
        let found = try await FeedSource(load: web.load).find(URL(string: "https://example.com")!)
        #expect(found.lasting.absoluteString == "https://example.com/feed" && found.items.count == 1)
        web["https://example.org"] = .success("<html></html>")
        await #expect(throws: FeedSource.Failure.self) { try await FeedSource(load: self.web.load).find(URL(string: "https://example.org")!) }
    }

    @Test func episodesKeepTheirNotes() throws {
        let text = #"""
        <rss xmlns:itunes="i"><channel><title>节目</title><item><title>第一期</title><guid>1</guid><itunes:duration>1:02:03</itunes:duration>
        <enclosure url="https://cdn.example.com/1.mp3?a=1" type="audio/mpeg"/><description>嘉宾介绍</description></item></channel></rss>
        """#
        let read = try #require(FeedReader.read(Data(text.utf8), from: URL(string: "https://example.com/feed")!)), item = try #require(read.items.first)
        #expect(item.isEpisode && item.isWhole && item.seconds == 3723 && item.audio == "https://cdn.example.com/1.mp3?a=1" && item.text == "嘉宾介绍")
    }

    @Test func aVideoFeedNamesItsVideos() throws {
        let text = #"""
        <feed xmlns:yt="u" xmlns:media="m"><title>频道</title><link rel="self" href="https://www.youtube.com/x"/><entry><id>yt:video:abc</id><yt:videoId>abc</yt:videoId><title>短片</title>
        <link rel="alternate" href="https://www.youtube.com/shorts/abc"/><published>2026-12-20T08:00:00+00:00</published><updated>2026-12-21T08:00:00+00:00</updated>
        <media:group><media:title>短片</media:title><media:description>第一行
        第二行</media:description></media:group></entry><entry><id>yt:video:p</id><yt:videoId>p</yt:videoId><title>[Private video]</title></entry></feed>
        """#
        let read = try #require(FeedReader.read(Data(text.utf8), from: URL(string: "https://www.youtube.com/feeds/videos.xml")!))
        #expect(read.title == "频道" && read.items.count == 1)
        let item = read.items[0]
        #expect(item.video == "abc" && item.isShort && item.text == "第一行\n\n第二行" && item.published == ISO8601DateFormatter().date(from: "2026-12-20T08:00:00Z"))
    }

    @Test func aChannelIsReadFromItsListWhileYouTubeAnswersForNoFeed() async throws {
        let id = "UC" + String(repeating: "a", count: 22), session = session()
        session.showLibrary()
        web["https://www.youtube.com/feeds/videos.xml?channel_id=" + id] = .failure(FeedSource.Refused(status: 503))
        web["https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"] = .success(#"""
        {"metadata":{"playlistMetadataRenderer":{"title":"Uploads from 频道"}},"contents":[{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"abc",
        "metadata":{"lockupMetadataViewModel":{"title":{"content":"一期"}}}}},{"lockupViewModel":{"contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentId":"p",
        "metadata":{"lockupMetadataViewModel":{"title":{"content":"[Private video]"}}}}}]}
        """#)
        let feeds = try #require(session.subscriptions), offer = try await feeds.look("https://www.youtube.com/channel/" + id)
        #expect(offer.title == "频道" && offer.kind == "播客" && offer.recent == ["一期"])
        // A channel that is gone stays an error.
        web["https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"] = nil
        await #expect(throws: FeedSource.Failure.self) { try await feeds.look("https://www.youtube.com/channel/" + id) }
    }

    @Test func whatIsOlderThanTheSubscriptionCanBeChosenLater() async throws {
        let session = session(), feeds = try await subscribed(session, start: 1)
        let id = try #require(feeds.feeds.first?.id)
        #expect(try await titles(session) == ["c"])
        var list = try await feeds.catalogue(of: id)
        #expect(list.entries.map(\.title) == ["c", "b", "a"] && list.entries.map(\.isCollected) == [true, false, false] && !list.isPartial)
        let done = await feeds.collect(Array(list.entries.dropFirst(2)), of: id)
        #expect(done.created == 1 && done.articles.count == 1 && done.left == 0)
        // Under its own day, so it stands below the newer one.
        #expect(try await titles(session) == ["c", "a"])
        list = try await feeds.catalogue(of: id)
        #expect(list.entries.map(\.isCollected) == [true, false, true])
        // One that is there already is named again and not stored twice.
        let again = await feeds.collect(list.entries, of: id)
        #expect(again.created == 1 && again.articles.count == 3)
        #expect(try await titles(session) == ["c", "b", "a"])
        await feeds.check()
        #expect(feeds.result == "没有新内容。")
    }

    @Test func aShortPlaylistThatGrowsPastItsFeedBringsWhatIsNew() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions)
        let address = "https://www.youtube.com/feeds/videos.xml?playlist_id=PLshort", browse = "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"
        func feed(_ count: Int) -> String {
            "<feed xmlns:yt=\"y\"><title>大会</title>" + (1...count).map {
                "<entry><id>yt:video:v\($0)</id><yt:videoId>v\($0)</yt:videoId><title>v\($0)</title><link href=\"https://www.youtube.com/watch?v=v\($0)\"/><published>2026-12-01T08:00:00+00:00</published></entry>"
            }.joined() + "</feed>"
        }
        func page(_ count: Int) -> String {
            "{\"contents\":[" + (1...count).map {
                "{\"lockupViewModel\":{\"contentType\":\"LOCKUP_CONTENT_TYPE_VIDEO\",\"contentId\":\"v\($0)\",\"metadata\":{\"lockupMetadataViewModel\":{\"title\":{\"content\":\"v\($0)\"}}}}}"
            }.joined(separator: ",") + "]}"
        }
        // The feed leaves one of fifteen out, and the list has twenty.
        web[address] = .success(feed(14))
        web[browse] = .success(page(20))
        let offer = try await feeds.look(address)
        #expect(await feeds.add(offer, title: "大会", kind: "会议", group: "", start: 0))
        // The feed is full again, and one video was added at the end.
        web[address] = .success(feed(15))
        web[browse] = .success(page(21))
        var old = try #require(feeds.feeds.first)
        old.wholeAt = .distantPast
        #expect(feeds.save(old))
        await feeds.check()
        #expect(try await titles(session) == ["v21"])
    }

    @Test func aLongPlaylistIsListedWholeAndGrowsAtItsEnd() async throws {
        let session = session()
        session.showLibrary()
        let feeds = try #require(session.subscriptions)
        let address = "https://www.youtube.com/feeds/videos.xml?playlist_id=PLsynthetic", browse = "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"
        web[address] = .success("<feed xmlns:yt=\"y\"><title>大会</title>" + (1...15).map {
            "<entry><id>yt:video:v\($0)</id><yt:videoId>v\($0)</yt:videoId><title>v\($0)</title><link href=\"https://www.youtube.com/watch?v=v\($0)\"/><published>2026-12-01T08:00:00+00:00</published></entry>"
        }.joined() + "</feed>")
        func page(_ numbers: ClosedRange<Int>, more: Bool) -> String {
            var rows = numbers.map { "{\"lockupViewModel\":{\"contentType\":\"LOCKUP_CONTENT_TYPE_VIDEO\",\"contentId\":\"v\($0)\",\"metadata\":{\"lockupMetadataViewModel\":{\"title\":{\"content\":\"v\($0)\"}}}}}" }
            if more { rows.append(#"{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"t"}}}}"#) }
            // The real page also has a continuation for what follows the whole list.
            let section = #"{"continuationItemViewModel":{"continuationCommand":{"innertubeCommand":{"continuationCommand":{"token":"section"}}}}}"#
            return "{\"contents\":[{\"contents\":[" + rows.joined(separator: ",") + "]}" + (more ? "," + section : "") + "]}"
        }
        web[browse] = .success(page(1...20, more: true))
        web[browse + "#later"] = .success(page(21...30, more: false))
        let offer = try await feeds.look(address)
        #expect(await feeds.add(offer, title: "大会", kind: "会议", group: "", start: 0, updates: false))
        let feed = try #require(feeds.feed(of: offer))
        #expect(feed.paused)
        #expect(try await titles(session).isEmpty)
        let list = try await feeds.catalogue(of: feed.id)
        #expect(list.entries.count == 30 && !list.isPartial)
        feeds.setPaused(feed.id, false)
        let asked = web.count(browse)
        await feeds.check()
        #expect(try await titles(session).isEmpty)
        // The whole list is not asked for twice a day.
        #expect(web.count(browse) == asked)
        func nextDay() throws {
            var old = try #require(feeds.feeds.first)
            old.wholeAt = .distantPast
            #expect(feeds.save(old))
        }
        try nextDay()
        web[browse + "#later"] = .success(page(21...31, more: false))
        await feeds.check()
        #expect(try await titles(session) == ["v31"])
        // A list that breaks off says so, and what it did not reach does not come back as new.
        web[browse + "#later"] = .success("{}")
        #expect(try await feeds.catalogue(of: feed.id).isPartial)
        try nextDay()
        await feeds.check()
        web[browse + "#later"] = .success(page(21...31, more: false))
        try nextDay()
        await feeds.check()
        #expect(try await titles(session) == ["v31"])
        // More than one check takes are all taken without waiting a day.
        web[browse + "#later"] = .success(page(21...56, more: false))
        try nextDay()
        await feeds.check()
        await feeds.check()
        #expect(try await titles(session).count == 26)
        // Without the later pages the feed alone still counts.
        web[browse] = nil
        let short = try await feeds.catalogue(of: feed.id)
        #expect(short.entries.count == 15 && short.isPartial)
    }

    /// Many shows name their own page as the address of every episode.
    @Test func episodesWithTheSameAddressAllComeIn() async throws {
        func show(_ days: [Int]) -> String {
            "<rss><channel><title>节目</title>" + days.map {
                "<item><title>第 \($0) 期</title><link>https://example.com/show</link><guid>e\($0)</guid><pubDate>\(String(format: "%02d", $0)) Dec 2026 08:00:00 +0000</pubDate><enclosure url=\"https://example.com/\($0).mp3\" type=\"audio/mpeg\"/></item>"
            }.joined() + "</channel></rss>"
        }
        let session = session()
        session.showLibrary()
        web["https://example.com/show.xml"] = .success(show([3, 2, 1]))
        let feeds = try #require(session.subscriptions)
        #expect(await feeds.add(try await feeds.look("https://example.com/show.xml"), title: "", kind: "播客", group: "", start: 5))
        #expect(try await titles(session) == ["第 3 期", "第 2 期", "第 1 期"])
        // Also when only one is left in the feed.
        web["https://example.com/show.xml"] = .success(show([4]))
        await feeds.check()
        #expect(try await titles(session).first == "第 4 期")
        // Subscribing once more brings none of them twice.
        feeds.remove(try #require(feeds.feeds.first?.id))
        #expect(await feeds.add(try await feeds.look("https://example.com/show.xml"), title: "", kind: "播客", group: "", start: 5))
        #expect(try await titles(session).count == 4)
    }

    @Test func aFileThatIsNoFeedIsRefused() {
        let url = URL(string: "https://example.com")!
        #expect(FeedReader.read(Data("<html><body/></html>".utf8), from: url) == nil)
        #expect(FeedReader.read(Data("<!DOCTYPE a [<!ENTITY b \"c\">]><rss/>".utf8), from: url) == nil)
        // What came before a mistake counts.
        #expect(FeedReader.read(Data("<rss><channel><item><title>a</title><guid>1</guid></item><item><title>b & c".utf8), from: url)?.items.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func hostileMarksCostLittleTimeAndSpace() {
        let start = Date.now
        for piece in ["<a ", "<a \"", "<!--", "<a href='x'>", "<b>", "<blockquote>a<br>", "<ul><li>a", "<<<<", "&"] {
            let text = String(repeating: piece, count: 300_000 / piece.count)
            #expect(FeedText.markdown("<p>" + text, base: nil).utf8.count < 40_000_000)
            _ = FeedSource.named(in: text.replacing("<a ", with: "<link "), of: URL(string: "https://example.com")!)
        }
        #expect(Date.now.timeIntervalSince(start) < 30)
        // Nothing is lost behind a mark that is never closed.
        #expect(FeedText.markdown("<p>前</p><p class=it's>中</p><p>后</p>", base: nil).contains("后"))
        #expect(FeedText.markdown("<p>前</p><!-- 中 <p>后</p>", base: nil).contains("后"))
        #expect(FeedText.markdown("<p>前</p><!-- 中 -->", base: nil) == "前")
        #expect(FeedText.markdown("<p>一 < 二</p><p>三</p>", base: nil) == "一 < 二\n\n三")
    }

    @Test func marksBecomeMarkdown() {
        let base = URL(string: "https://example.com/a/")
        #expect(FeedText.markdown("<h2>题</h2><p>一 <b>粗 </b>和<a href=\"b?x=1&amp;y=2\">链接</a>。</p><ul><li><p>甲</p></li><li>乙</li></ul>", base: base)
            == "## 题\n\n一 **粗** 和[链接](<https://example.com/a/b?x=1&y=2>)。\n\n- 甲\n- 乙")
        #expect(FeedText.markdown("<blockquote><p>一</p><p>二</p></blockquote><pre><code>a\n  b</code></pre><script>x</script>", base: base) == "> 一\n>\n> 二\n\n```\na\n  b\n```")
        #expect(FeedText.markdown("<p>没有<b>关上<a href=\"javascript:x\">文字", base: base) == "没有**关上文字**")
        #expect(FeedText.entities("&amp;lt; &#x4e00; &#20108; &unknown;") == "&lt; 一 二 &unknown;")
    }

    @Test func listsFromElsewhereComeInOnce() async throws {
        let session = session(), feeds = try await subscribed(session)
        let outline = #"""
        <opml version="2.0"><body><outline text="技术"><outline text="已有" xmlUrl="https://example.com/feed"/><outline text="新的" xmlUrl="http://example.org/rss"/></outline>
        <outline text="坏的" xmlUrl="file:///etc/passwd"/></body></opml>
        """#
        let list = try #require(feeds.listing(Data(outline.utf8)))
        #expect(list.count == 1 && list.known == 1 && list.left == 1 && list.feeds == [.init(title: "新的", address: "https://example.org/rss", kind: "信息", group: "技术")])
        let old = #"{"subscriptions":[{"name":"会","url":"https://www.youtube.com/@a","kind":"conference","category":"AI"},{"name":"栏目","url":"https://example.net","kind":"track","source_type":"article"}]}"#
        let second = try #require(feeds.listing(Data(old.utf8)))
        #expect(second.count == 1 && second.left == 1 && second.feeds[0].kind == "会议" && second.feeds[0].group == "AI")
        #expect(feeds.listing(Data("别的".utf8)) == nil)
    }

    @Test func aNewNameGoesToTheArticlesAndLeavingKeepsThem() async throws {
        let session = session(), feeds = try await subscribed(session), id = try #require(feeds.feeds.first?.id)
        await feeds.change(id, title: "新名字", kind: "播客", group: "甲", skipsShorts: true)
        #expect(try await titles(session).count == 2 && session.local?.shelf.items.allSatisfy { $0.source == "新名字" } == true)
        feeds.remove(id)
        #expect(feeds.feeds.isEmpty)
        #expect(try await titles(session).count == 2)
        let again = self.session()
        #expect(again.subscriptions?.open() == true && again.subscriptions?.feeds.isEmpty == true)
    }

    @Test func onlyWhatIsDueIsAskedByItself() async throws {
        let session = session(), feeds = try await subscribed(session)
        web["https://example.com/feed"] = .success(Self.rss([("d", 4), ("c", 3)]))
        await feeds.checkIfDue()
        #expect(try await titles(session).count == 2)
        feeds.isAutomatic = false
        await feeds.checkIfDue(now: .now.addingTimeInterval(4000))
        #expect(try await titles(session).count == 2)
        feeds.isAutomatic = true
        await feeds.checkIfDue(now: .now.addingTimeInterval(4000))
        #expect(try await titles(session).count == 3)
    }
}
