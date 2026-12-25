import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// How long lists and searches take with several thousand articles. Only a build with optimizations says anything:
/// `SPARK_SPEED=5000 swift test -c release -Xswiftc -enable-testing --filter SpeedTests`
@MainActor @Suite(.serialized) final class SpeedTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-speed-" + UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: root) }

    nonisolated static let count = Int(ProcessInfo.processInfo.environment["SPARK_SPEED"] ?? "") ?? 0

    private func measure(_ name: String, _ work: () async throws -> Void) async rethrows {
        let start = ContinuousClock.now
        try await work()
        print("SPEED", name, (ContinuousClock.now - start).formatted(.units(allowed: [.milliseconds])))
    }

    @Test(.enabled(if: SpeedTests.count > 0)) func listsAndSearches() async throws {
        let feeds = (0..<60).map { Feed(title: "合成来源 \($0)", kind: $0 % 5 == 0 ? "播客" : "信息", address: "https://example.org/\($0)", start: 5) }
        let sentence = "这是一段合成的正文，讲 Example 产品的第 % 次更新，Ｔｅｓｔ 数据没有任何真实来源。", library = LocalLibrary(root.appending(path: "Local"))
        for number in 0..<Self.count {
            var item = FeedItem()
            let paragraph = String(repeating: sentence.replacing("%", with: "\(number)"), count: 4)
            (item.title, item.key) = ("合成文章 \(number)：\(["安", "北", "川", "东"][number % 4])边的记录", "\(number)")
            item.text = Array(repeating: paragraph, count: 4 + number % 28).joined(separator: "\n\n") + (number == 17 ? "\n\n藏在最后的话" : "")
            item.published = Date(timeIntervalSince1970: Double(Int(Date.now.timeIntervalSince1970) - number * 3000))
            let feed = feeds[number % feeds.count]
            if feed.kind == "播客" { item.audio = "https://example.org/\(number).mp3" }
            let id = try #require(try await library.take(item, of: feed, at: Date(timeIntervalSince1970: Double(Int(Date.now.timeIntervalSince1970) - number * 2000))))
            if feed.kind == "播客", number % 2 == 0 {
                let parts = (0..<600).map { Transcript.Part(at: Double($0 * 6), text: "第 \($0) 段说到合成的内容，" + sentence, speaker: "甲") }
                _ = try await library.keep(Transcript(parts: parts, language: "zh", origin: .heard, title: "", seconds: 3600, show: ""), of: id)
            }
        }
        print("SPEED articles", Self.count, "MB", try await library.size().bytes / 1_000_000)

        // As when Spark is opened.
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, loadFeed: { _ in throw URLError(.notConnectedToInternet) })
        session.showLibrary()
        let connection = try #require(session.current), list = connection.shelf, subscriptions = try #require(session.subscriptions)
        await measure("open and first page") { await list.reload() }
        await measure("first page again") { await list.reload() }
        await measure("today") { await connection.refreshToday() }
        await measure("counts of the shelf") { await connection.facets.load() }
        await measure("counts of the sources") { await subscriptions.count() }
        for order in [ShelfOrder.name, .published, .newest] { await measure("sorted by \(order.rawValue)") { await list.reload(order: order) } }
        await measure("all pages") { while list.hasMore { await list.loadMore() } }
        await measure("days of all rows") { #expect(!ShelfDays.of(list.items, moment: list.moment).isEmpty) }
        await measure("rows as shown") { #expect(!connection.folded.fold(list.items.map(connection.merged)).isEmpty) }
        await measure("reload with all rows") { await list.reload() }
        for words in ["藏在最后的话", "没有这些字", "nothing like this", "Résumé", "合成", "test"] {
            await measure("search \(words)") { await list.reload(query: words) }
            print("SPEED   found", list.items.count)
        }
        // An article opens while a search goes on.
        async let search: Void = list.reload(query: "还是没有")
        try await Task.sleep(for: .milliseconds(20))
        let page = connection.page(connection.today.items[0])
        await measure("open an article during a search") { await page.open() }
        await search
    }

    /// Half of what the service has is on this phone too.
    @Test(.enabled(if: SpeedTests.count > 0)) func listsWithAService() async throws {
        let library = LocalLibrary(root.appending(path: "Joined")), service = ArticleService(), now = Int(Date.now.timeIntervalSince1970)
        for number in 0..<Self.count {
            var item = InboxItem(title: "合成文章 \(number)", text: "正文 \(number)")
            item.address = "https://example.org/\(number)"
            _ = try await library.collect(item, files: [])
        }
        await service.set {
            for number in 0..<Self.count {
                let same = number + Self.count / 2
                $0.articles["there-\(number)"] = .init(title: "合成文章 \(same)", body: "正文 \(same)", category: "剪藏", source: "来源 \(number % 40)", owner: number % 10 == 0 ? "friend" : nil,
                                                      link: "https://example.org/\(same)", updated: now - number * 60, summary: "正文 \(same)")
            }
        }
        await service.base.set {
            $0.state = "allowed"
            $0.abilities = ["library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": false] as [String: Any], "continuity": ["version": 1, "personal": true] as [String: Any]]
        }
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Joined")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send)
        session.showLibrary()
        let local = try #require(session.local), list = local.shelf
        await list.reload()
        // How long the main thread cannot answer, which is what the person would feel.
        let watch = Task { @MainActor in
            var worst = Duration.zero
            while !Task.isCancelled {
                let start = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(5))
                worst = max(worst, ContinuousClock.now - start)
            }
            return worst
        }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        await measure("until both stand together") { while local.guests?.last == nil { try? await Task.sleep(for: .milliseconds(5)) } }
        watch.cancel()
        print("SPEED   longest standstill", await watch.value.formatted(.units(allowed: [.milliseconds])))
        await measure("list again") { await list.reload() }
        await measure("all pages") { while list.hasMore { await list.loadMore() } }
        #expect(list.items.count == Self.count + Self.count / 2)
        await measure("a star") { local.set(.starred, true, of: list.items[3]) }
        await measure("list after the star") { await list.reload() }
        await measure("counts") { await local.facets.load() }
        await measure("today") { await local.refreshToday() }
        await measure("rows as shown") { #expect(!local.folded.fold(list.items.map(local.merged)).isEmpty) }
        await measure("search") { await local.search(ShelfFilter(), on: "search").reload(query: "没有这些字") }
    }
}
