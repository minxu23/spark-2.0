import Foundation
import SparkMobile
import Testing
@testable import SparkMac

/// What a phone hears of the subscriptions of the shared library, and changes in them. Every address is made up.
@MainActor struct PersonalFeedsTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("spark-personal-feeds-" + UUID().uuidString, isDirectory: true)

    private func made(_ name: String) throws -> (PersonalFeeds, UserDefaults, String) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try #require(UserDefaults(suiteName: testSuite("personal-feeds-" + name + UUID().uuidString))), location = try LibraryLocation(root)
        return (PersonalFeeds(location: location, defaults: defaults), defaults, "spark2.subscriptions." + LibraryWriter.hash(location.storageID))
    }

    private func feed(_ address: String, _ change: (inout Subscription) -> Void = { _ in }) -> Subscription {
        var feed = Subscription(title: "合成来源", kind: "信息", url: URL(string: address)!)
        change(&feed)
        return feed
    }

    private func new(_ addresses: String...) -> MacShare.Feed { .init(addresses: addresses, title: "手机的", kind: "播客", group: "", skipsShorts: false) }

    @Test func onlyArticlesSayWhetherTheyAreCheckedByHand() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (feeds, defaults, _) = try made("manual"), jobs = LibraryJobs(feeds.location, defaults: defaults)
        jobs.subscriptions = [feed("https://a.example/feed") { $0.kind = "信息"; $0.automatic = true }, feed("https://b.example/feed") { $0.kind = "信息" },
                              feed("https://c.example/feed") { $0.kind = "播客" }]
        #expect(try feeds.answer(.init()).feeds.map(\.manual) == [false, true, nil])
    }

    @Test func aKeyAndAPageStayOnTheMac() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (feeds, defaults, _) = try made("secret"), jobs = LibraryJobs(feeds.location, defaults: defaults)
        jobs.subscriptions = [feed("https://a.example/feed"), feed("https://b.example/feed?token=synthetic"), feed("https://c.example/plain") { $0.privateFeed = true },
                              feed("https://d.example/news") { $0.format = "article" }, feed("https://e.example/archive") { $0.format = "substack" }]
        let answer = try feeds.answer(.init())
        #expect(answer.feeds.map { $0.addresses[0] } == ["https://a.example/feed", "https://e.example/feed"])
        #expect(answer.secret == 2 && answer.unreadable == 1)
        // No longer treated as private by the person, and its address is still a key.
        jobs.subscriptions[1].privateFeed = false
        #expect(try feeds.answer(.init()) == answer)
        jobs.subscriptions[1].privateFeed = nil
        // Nobody can take one away that is not shown, and leaving it writes its address nowhere.
        _ = try feeds.answer(.init(remove: [["https://b.example/feed?token=synthetic"], ["c.example/plain"]]))
        #expect(jobs.subscriptions.count == 5)
        jobs.subscriptions.removeAll { $0.isPrivate }
        #expect(try feeds.answer(.init()).gone.isEmpty)
    }

    @Test func whatAPhoneAddsOrLeavesIsSeenInAnOpenWindow() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (feeds, defaults, _) = try made("change"), jobs = LibraryJobs(feeds.location, defaults: defaults)
        jobs.subscriptions = [feed("https://a.example/feed") { $0.automatic = true }, feed("https://b.example/feed")]
        let answer = try feeds.answer(.init(add: [new("https://www.a.example/feed/"), new("https://c.example/rss", "https://c.example"), new("https://d.example/x?key=synthetic"), new("file:///etc/hosts")],
                                            remove: [["b.example/feed"]]))
        #expect(answer.feeds.map { $0.addresses[0] } == ["https://a.example/feed", "https://c.example/rss"] && answer.gone == ["https://b.example/feed"])
        #expect(jobs.subscriptions.map(\.url.absoluteString) == ["https://a.example/feed", "https://c.example/rss"])
        #expect(jobs.subscriptions.map(\.automatic) == [true, false])
        // The same request once more changes nothing.
        #expect(try feeds.answer(.init(add: [new("https://c.example/rss")], remove: [["b.example/feed"]])) == answer)
        // The window goes on with its own list.
        jobs.subscriptions[0].legacyGroup = "组"
        #expect(try feeds.answer(.init()).feeds.count == 2)
        // Left on the Mac, and then chosen again.
        jobs.subscriptions.removeAll { $0.url.host == "a.example" }
        #expect(try feeds.answer(.init()).gone.contains("https://a.example/feed"))
        jobs.subscriptions.append(feed("https://a.example/feed"))
        #expect(try feeds.answer(.init()).gone == ["https://b.example/feed"])
    }

    @Test func aRunningTaskAndAListThatCannotBeReadAreLeftAlone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (feeds, defaults, key) = try made("busy"), jobs = LibraryJobs(feeds.location, defaults: defaults)
        jobs.subscriptions = [feed("https://a.example/feed")]
        jobs.busy = true
        #expect(throws: PersonalFeeds.Problem.busy) { try feeds.answer(.init(remove: [["a.example/feed"]])) }
        #expect(try feeds.answer(.init()).feeds.count == 1)
        jobs.busy = false
        let broken = Data("不是清单".utf8)
        defaults.set(broken, forKey: key)
        #expect(throws: PersonalFeeds.Problem.unreadable) { try feeds.answer(.init(add: [new("https://c.example/rss")])) }
        #expect(defaults.data(forKey: key) == broken)
    }
}
