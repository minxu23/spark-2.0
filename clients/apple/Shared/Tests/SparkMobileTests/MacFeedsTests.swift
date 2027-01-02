import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The subscriptions of the phone and of the person's own Mac. Every address is made up.
@MainActor struct MacFeedsTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "SparkMacFeeds-" + UUID().uuidString)
    private let mac = FakeMac()

    @Test func changingMacBeforeFirstInventoryRequiresNewConsent() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = session(), sync = try #require(phone.mac)
        try subscribe(phone, "https://b.example/feed")
        let route = try ServiceRoute(addresses: [URL(string: "https://test-b.local:18764")!], certificate: FakeService.certificate)
        sync.setSyncsFeeds(true)
        #expect(sync.contents.library.isEmpty && sync.feedState.isOn)
        try #require(sync.adopt(.init(service: .personal, route: route, token: "second")))
        #expect(!sync.feedState.isOn && sync.contents.syncsFeeds != true)
        await sync.run()
        #expect(await !mac.asked.contains("feeds"))
        let reopened = session()
        #expect(reopened.mac?.feedState.isOn == false)
        sync.setSyncsFeeds(true)
        _ = await sync.disconnect()
        #expect(!sync.feedState.isOn)
    }

    @Test func privateCredentialsNeverLeaveWithASubscription() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [] }
        let phone = session()
        try subscribe(phone, "https://a.example/feed?access_key=synthetic")
        try subscribe(phone, "https://b.example/feed", feed: "https://b.example/rss?Access-Key=synthetic")
        try subscribe(phone, "https://www.youtube.com/feeds/videos.xml?channel_id=UCsynthetic&access_token=synthetic")
        let sync = try await turnOn(phone)
        #expect(sync.feedState.secretHere == 3)
        #expect(await mac.feedChanges.isEmpty)
    }

    @Test func cannotEnableWhenConsentCannotBeSaved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let phone = session()
        let sync = try #require(phone.mac)
        try #require(sync.load())
        try FileManager.default.createDirectory(at: root.appending(path: "phone/Mac/pairs.json"), withIntermediateDirectories: true)
        sync.setSyncsFeeds(true)
        #expect(!sync.feedState.isOn)
        #expect(sync.feedState.problem != nil)
        #expect(sync.contents.syncsFeeds != true)
    }

    @Test func theMacSaysWhichSourcesAreNotCheckedOnTheirOwn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var quiet = Self.feed("https://a.example/feed"); quiet.manual = true
        var automatic = Self.feed("https://b.example/feed"); automatic.manual = false
        var older = Self.feed("https://c.example/feed")
        let rows = [quiet, automatic, older]
        await mac.set { $0.feeds = rows }
        let phone = session()
        let sync = try await turnOn(phone)
        let own = try #require(phone.subscriptions)
        func manual(_ address: String) -> Bool? { own.feeds.first { $0.address == address }?.manual }
        #expect(manual("https://a.example/feed") == true && manual("https://b.example/feed") == false)
        // A choice made here stays while the Mac says the same.
        own.setManual(try #require(own.feeds.first { $0.address == "https://a.example/feed" }).id, false)
        own.setManual(try #require(own.feeds.first { $0.address == "https://c.example/feed" }).id, true)
        await sync.run()
        #expect(manual("https://a.example/feed") == false)
        automatic.manual = true
        // The first word of a Mac that did not say before, 「on its own」, leaves 「by hand」 chosen here.
        older.manual = false
        // A second row of the same source does not undo the first.
        var twin = quiet; twin.manual = false
        let changed = [quiet, automatic, older, twin]
        await mac.set { $0.feeds = changed }
        await sync.run()
        #expect(manual("https://b.example/feed") == true && manual("https://a.example/feed") == false)
        #expect(manual("https://c.example/feed") == true)
    }

    private func session(_ name: String = "phone") -> MobileSession {
        let route = try! ServiceRoute(addresses: [URL(string: "https://synthetic.local:18764")!], certificate: FakeService.certificate)
        let session = MobileSession(store: MemoryStore(), library: LocalLibrary(root.appending(path: name)), mac: MemoryStore(.init(service: .personal, route: route, token: "phone")),
                                    loadFeed: { _ in throw URLError(.notConnectedToInternet) }, send: mac.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.openLibrary()
        return session
    }

    private nonisolated static func feed(_ address: String, _ title: String = "合成来源") -> MacShare.Feed { .init(addresses: [address], title: title, kind: "信息", group: "组", skipsShorts: false) }

    private func subscribe(_ session: MobileSession, _ address: String, feed: String? = nil) throws {
        let own = try #require(session.subscriptions)
        #expect(own.open() && own.save(Feed(title: "手机的", kind: "播客", address: address, feed: feed ?? address, start: 5)))
    }

    private func turnOn(_ session: MobileSession) async throws -> MacSync {
        let sync = try #require(session.mac)
        sync.setSyncsFeeds(true)
        await sync.run()
        #expect(sync.feedState.problem == nil && sync.feedState.isOn)
        return sync
    }

    private func addresses(_ session: MobileSession) -> [String] { (session.subscriptions?.feeds ?? []).map(\.address).sorted() }

    @Test func nothingIsAskedUntilThePersonWantsIt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [Self.feed("https://a.example/feed")] }
        let session = session()
        try subscribe(session, "https://b.example/feed")
        await session.mac?.run()
        #expect(await !mac.asked.contains("feeds"))
        #expect(addresses(session) == ["https://b.example/feed"])
    }

    @Test func anEmptyPhoneOnlyTakes() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [Self.feed("https://a.example/feed"), Self.feed("https://b.example/feed")] }
        let session = session(), sync = try await turnOn(session)
        await sync.run()
        #expect(addresses(session) == ["https://a.example/feed", "https://b.example/feed"])
        #expect(session.subscriptions?.feeds.allSatisfy { $0.start == 0 && $0.group == "组" } == true)
        #expect(await mac.feedChanges.isEmpty)
        #expect(sync.feedState.shared == 2 && sync.feedState.secretThere == 1)
        // The app is put on anew, or its folder is lost. The Mac keeps all of its own.
        try FileManager.default.removeItem(at: root)
        let again = self.session()
        _ = try await turnOn(again)
        #expect(addresses(again).count == 2)
        #expect(await mac.feedChanges.isEmpty)
    }

    @Test func aListThatVanishedHereTakesNothingFromTheMac() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [Self.feed("https://a.example/feed")] }
        _ = try await turnOn(session())
        try FileManager.default.removeItem(at: root.appending(path: "phone/Feeds"))
        let again = session()
        await again.mac?.run()
        #expect(addresses(again) == ["https://a.example/feed"])
        #expect(await mac.feedChanges.isEmpty)
    }

    @Test func bothListsAreJoinedAndWrittenDifferentlyIsTheSame() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [Self.feed("https://www.a.example/feed/"), Self.feed("https://www.youtube.com/channel/UCaaaaaaaaaaaaaaaaaaaaaa")] }
        let session = session()
        try subscribe(session, "https://a.example/feed")
        try subscribe(session, "https://www.youtube.com/@synthetic", feed: "https://www.youtube.com/feeds/videos.xml?channel_id=UCaaaaaaaaaaaaaaaaaaaaaa")
        try subscribe(session, "https://b.example", feed: "https://b.example/rss")
        try subscribe(session, "https://c.example/feed?token=synthetic")
        let sync = try await turnOn(session)
        #expect(addresses(session).count == 4)
        let changes = await mac.feedChanges
        #expect(changes.count == 1 && changes[0].remove.isEmpty && changes[0].add.map(\.addresses) == [["https://b.example/rss", "https://b.example"]])
        #expect(sync.feedState.shared == 3 && sync.feedState.secretHere == 1)
        await sync.run()
        #expect(await mac.feedChanges.count == 1)
    }

    @Test func leavingGoesBothWaysAndOnlyByName() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = ["a", "b", "c"].map { Self.feed("https://\($0).example/feed") } }
        let session = session(), sync = try await turnOn(session), own = try #require(session.subscriptions)
        own.remove(try #require(own.feeds.first { $0.address.contains("a.example") }).id)
        // One was left on the Mac, and one is only missing there.
        await mac.set { $0.feeds!.removeAll { !$0.addresses[0].contains("a.example") }; $0.feedsGone = ["https://b.example/feed"] }
        await sync.run()
        #expect(addresses(session) == ["https://c.example/feed"])
        #expect(await mac.feeds!.isEmpty)
        #expect(await mac.feedChanges.map(\.remove) == [[["a.example/feed"]]])
        await sync.run()
        #expect(await mac.feedChanges.count == 1)
    }

    @Test func oneThatTheMacDoesNotTakeStaysHere() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = []; $0.refusesFeeds = true; $0.feedsGone = ["https://a.example/feed"] }
        let session = session()
        try subscribe(session, "https://a.example/feed")
        let sync = try await turnOn(session)
        await sync.run()
        await sync.run()
        #expect(addresses(session) == ["https://a.example/feed"] && sync.feedState.shared == 0)
        #expect(await mac.feedChanges.count == 1)
    }

    @Test func aSourceThatIsNotUpdatedHereIsNotHandedToTheMac() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [] }
        let session = session()
        try subscribe(session, "https://a.example/feed")
        let own = try #require(session.subscriptions)
        own.setPaused(own.feeds[0].id, true)
        let sync = try await turnOn(session)
        await sync.run()
        #expect(await mac.feedChanges.allSatisfy { $0.add.isEmpty })
        own.setPaused(own.feeds[0].id, false)
        await sync.run()
        #expect(await mac.feedChanges.contains { !$0.add.isEmpty })
    }

    @Test func turnedOffBothSidesKeepWhatTheyHave() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [Self.feed("https://a.example/feed"), Self.feed("https://b.example/feed")] }
        let session = session(), sync = try await turnOn(session), own = try #require(session.subscriptions)
        sync.setSyncsFeeds(false)
        own.remove(own.feeds[0].id)
        await mac.set { $0.feedsGone = ["https://b.example/feed"]; $0.feeds = [] }
        await sync.run()
        #expect(own.feeds.count == 1)
        #expect(await mac.feedChanges.isEmpty)
    }

    @Test func anotherLibraryIsNotMixedInWithoutAQuestion() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [Self.feed("https://a.example/feed")] }
        let session = session(), sync = try await turnOn(session)
        await mac.set { $0.library = "two"; $0.feeds = [] }
        await sync.run()
        #expect(!sync.feedState.isOn && sync.feedState.problem != nil && addresses(session).count == 1)
        #expect(await mac.feedChanges.isEmpty)
    }

    @Test func anOlderMacIsNamedAndTheRestGoesOn() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let session = session(), sync = try #require(session.mac)
        sync.setSyncsFeeds(true)
        await sync.run()
        #expect(sync.feedState.problem != nil && sync.problem == nil && sync.last != nil)
        #expect(await mac.asked.contains("research"))
    }

    @Test func anArticleThatBothCollectedIsThereOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        await mac.set { $0.feeds = [Self.feed("https://a.example/feed")] }
        let session = session(), sync = try await turnOn(session), library = try #require(session.library), store = try #require(session.local).store
        let feed = try #require(session.subscriptions?.feeds.first), day = Date(timeIntervalSince1970: 1_790_000_000)
        var ids = [String]()
        for name in ["读过", "划过", "别的", "同日不同稿", "每日一读", "缺少日期"] {
            ids.append(try #require(try await library.take(FeedItem(title: name, link: "https://a.example/\(name)", text: String(repeating: "正文。", count: 400), published: day), of: feed, at: day)))
        }
        store.change(.init(kind: .doc, id: ids[0])) { ($0.read, $0.section, $0.part) = (LocalFlag(value: true, was: false), .body, 0.5) }
        store.change(.init(kind: .doc, id: ids[1])) { $0.reflection = "想法" }
        await mac.set { mac in
            for name in ["读过", "划过", "同日不同稿", "每日一读", "缺少日期"] {
                var copy = PhoneCopy.Article()
                (copy.key, copy.title, copy.category, copy.body, copy.link) = (name, name == "同日不同稿" ? "另一篇" : name, "信息", "Mac 的正文。", "https://a.example/" + name)
                (copy.created, copy.updated, copy.published) = (day, day, day)
                if name == "每日一读" { copy.published = day.addingTimeInterval(86_400) }
                if name == "缺少日期" { copy.published = nil }
                mac.copies[PhoneCopy.name(name)] = copy
            }
        }
        await sync.run()
        #expect(try await library.entry(ids[0])?.archived == true)
        #expect(store.record(.init(kind: .doc, id: PhoneCopy.name("读过"))).read?.value == true)
        #expect(store.record(.init(kind: .doc, id: PhoneCopy.name("读过"))).part == 0.5)
        // What the person worked on stays, and so does what the Mac does not have.
        #expect(try await library.entry(ids[1])?.archived == false)
        #expect(try await library.entry(ids[2])?.archived == false)
        #expect(try await library.entry(ids[3])?.archived == false)
        #expect(try await library.entry(ids[4])?.archived == false)
        #expect(try await library.entry(ids[5])?.archived == false)
    }

    @Test(arguments: [("https://WWW.a.example/feed/", "http://a.example/feed", true), ("https://a.example/feed?x=1", "https://a.example/feed", false), ("https://a.example/A", "https://a.example/a", false),
                      ("https://m.youtube.com/playlist?list=PL12345", "https://www.youtube.com/feeds/videos.xml?playlist_id=PL12345", true)])
    func addressesAreCompared(_ one: String, _ other: String, _ isSame: Bool) { #expect((FeedKey.of(one) == FeedKey.of(other)) == isSame) }
}
