import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Sorting, days, search, folding and what is done with many rows at once.
@MainActor @Suite final class ShelfTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-shelf-" + UUID().uuidString)
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func opened(_ library: LocalLibrary) async throws -> (session: MobileSession, connection: Connection) {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: library,
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, loadFeed: { _ in throw URLError(.notConnectedToInternet) })
        held.append(session)
        session.showLibrary()
        return (session, try #require(session.current))
    }

    private var library: LocalLibrary { LocalLibrary(root.appending(path: "Local")) }

    private let feed = Feed(title: "合成周刊", kind: "信息", group: "", address: "https://example.org/feed", start: 5)

    @discardableResult private func add(_ library: LocalLibrary, _ title: String, _ text: String = "正文。", published: Int? = nil, at: Int = 1_000_000, of feed: Feed? = nil,
                                        author: String = "", audio: String = "") async throws -> String {
        var item = FeedItem()
        (item.title, item.text, item.key, item.author, item.audio) = (title, text, title, author, audio)
        item.published = published.map { Date(timeIntervalSince1970: Double($0)) }
        return try #require(try await library.take(item, of: feed ?? self.feed, at: Date(timeIntervalSince1970: Double(at))))
    }

    // MARK: Sorting

    @Test func timelineMatchesCursorPagesAndNeverExpandsAReferencePicker() async throws {
        let library = library
        for n in 0..<215 {
            try await add(library, "文章 \(n)", published: 5_000_000 - n * 10, at: 1_000_000 + n / 3)
        }
        let (session, connection) = try await opened(library)
        #expect(await until { connection.revision > 0 })
        for order in [ShelfOrder.newest, .oldest, .published] {
            var expected = [ShelfItem]()
            var cursor = ""
            repeat {
                let page = try await connection.client.shelf(after: cursor, order: order)
                expected += page.items
                cursor = page.next ?? ""
            } while !cursor.isEmpty
            let list = connection.shelf
            await list.reload(order: order)
            #expect(list.items.count == 100)
            await list.indexCatalog()
            #expect(list.items == expected)
            #expect(!list.hasMore && list.items.count == 215)
            await list.reload()
            #expect(list.items == expected)
        }
        let picker = try #require(ShelfList.articleReferences(in: connection))
        await picker.reload()
        await picker.indexCatalog()
        #expect(!picker.canIndexLocally && picker.hasMore && picker.items.count == 100)
        let scoped = connection.list(ShelfFilter(category: "信息"))
        await scoped.reload()
        await scoped.indexCatalog()
        #expect(scoped.items.count == 215)
        await scoped.choose(ShelfFilter(category: "信息", source: "不存在"))
        #expect(scoped.items.isEmpty && !scoped.hasMore)
        #expect(session.current === connection)
    }

    @Test func everyOrderGoesOnOverItsPages() async throws {
        let library = library
        for number in 0..<230 { try await add(library, "文章 \(number)", published: 5_000_000 - number * 10, at: 1_000_000 + number / 3) }
        let list = try await opened(library).connection.shelf
        func all(_ order: ShelfOrder) async -> [ShelfItem] {
            await list.reload(order: order)
            while list.hasMore { await list.loadMore() }
            return list.items
        }
        for order in ShelfOrder.allCases {
            let rows = await all(order)
            #expect(Set(rows.map(\.id)).count == 230 && rows.count == 230 && list.order == order)
            switch order {
            case .newest: #expect(rows.map(\.updated) == rows.map(\.updated).sorted(by: >))
            case .oldest: #expect(rows.map(\.updated) == rows.map(\.updated).sorted())
            case .published: #expect(rows.compactMap(\.published) == rows.compactMap(\.published).sorted(by: >))
            case .unread: #expect(rows.map(\.updated) == rows.map(\.updated).sorted(by: >))
            case .name: #expect(rows.prefix(3).map(\.title) == ["文章 0", "文章 1", "文章 2"] && rows.last?.title == "文章 229")
            }
        }
    }

    @Test func namesGoBySoundAndUnknownDatesByArrival() async throws {
        let library = library
        try await add(library, "张三", published: 50, at: 300)
        try await add(library, "阿里", at: 200)
        try await add(library, "北京", published: 250, at: 100)
        let connection = try await opened(library).connection
        // Opening the library schedules its own refresh. Do not let that supersede
        // the request whose sort order this test is about to inspect.
        let deadline = ContinuousClock.now + .seconds(10)
        while connection.revision == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(connection.revision > 0)
        let list = connection.shelf
        await list.reload(order: .name)
        #expect(list.items.map(\.title) == ["阿里", "北京", "张三"] && !list.hasDays)
        await list.reload(order: .published)
        #expect(list.items.map(\.title) == ["北京", "阿里", "张三"] && list.items.map(list.moment) == [250, 200, 50])
    }

    @Test func aServiceIsNeverAskedForAnotherOrder() async throws {
        let service = FakeService()
        await service.set { $0.shelfPages["|"] = ["items": [], "next": NSNull()] }
        let connection = try #require(await connect(service).connection)
        await connection.shelf.reload(order: .name)
        let bodies = await service.calls.filter { $0.operation == "shelf" }.map { String(decoding: $0.body, as: UTF8.self) }
        #expect(connection.shelf.order == .newest && bodies.count == 1 && !bodies[0].contains("order"))
    }

    // MARK: Service media directories

    nonisolated private static func mediaRow(_ id: String, category: String, source: String = "近期资料") -> [String: Any] {
        ReadingTests.row(id).merging(["category": category, "source": source]) { $1 }
    }

    @Test func allShelfResumesAfterNinePagesOfMediaOverviews() async throws {
        let service = FakeService()
        await service.set {
            for page in 0..<10 {
                let cursor = page == 0 ? "" : String(page)
                let category = page.isMultiple(of: 2) ? "会议" : "播客"
                let title = category == "会议" ? "大会总结" : "节目总结"
                let overview = Self.mediaRow("overview-\(page)", category: category).merging(["title": title]) { $1 }
                $0.shelfPages["|" + cursor] = ["items": [overview], "next": String(page + 1)]
            }
            $0.shelfPages["|10"] = ["items": [ReadingTests.row("article")], "next": NSNull()]
        }
        let session = await connect(service)
        let shelf = try #require(session.connection).shelf
        let before = await service.calls.count
        func cursors() async throws -> [String] {
            try await service.calls.dropFirst(before).filter { $0.operation == "shelf" }.map {
                let input = try #require(JSONSerialization.jsonObject(with: $0.body) as? [String: Any])
                return try #require(input["after"] as? String)
            }
        }

        await shelf.reload()
        #expect(shelf.loaded && shelf.problem == nil && shelf.items.isEmpty && shelf.hasMore)
        #expect(try await cursors() == [""] + (1...8).map(String.init))

        await shelf.loadMore()
        #expect(shelf.items.map(\.id) == ["article"] && !shelf.hasMore && shelf.problem == nil)
        #expect(try await cursors() == [""] + (1...10).map(String.init))
    }

    @Test func allShelfDoesNotRestoreAnItemRemovedDuringLoadMore() async throws {
        let service = FakeService()
        await service.set {
            $0.state = "allowed"
            $0.shelfPages["|"] = ["items": [ReadingTests.row("keep"), ReadingTests.row("remove")], "next": "2"]
            $0.shelfPages["|2"] = ["items": [ReadingTests.row("remove"), ReadingTests.row("older")], "next": NSNull()]
        }
        let (permission, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let session = MobileSession(store: MemoryStore(), send: { request, certificate, limits in
            let reply = try await service.send(request, certificate, limits)
            if request.url?.lastPathComponent == "shelf", let body = request.httpBody,
               let input = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               input["after"] as? String == "2" {
                // Keep the stale page in flight until the removal has happened.
                for await _ in permission {}
            }
            return reply
        }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        try #require(await until { session.connection != nil })
        let shelf = try #require(session.connection).shelf
        await shelf.reload()
        let removed = try #require(shelf.items.first { $0.id == "remove" }?.key)
        let before = await service.calls.filter { $0.operation == "shelf" }.count

        let more = Task { await shelf.loadMore() }
        let asked = await until { await service.calls.filter { $0.operation == "shelf" }.count > before }
        #expect(asked && shelf.loading)
        shelf.remove(removed)
        #expect(shelf.items.map(\.id) == ["keep"])
        release.finish()
        await more.value

        #expect(shelf.items.map(\.id) == ["keep", "older"])
        #expect(!shelf.hasMore && !shelf.loading && shelf.problem == nil)
    }

    @Test(arguments: [MediaIndex.Kind.meeting, .podcast])
    func mediaCatalogReadsThroughEmptyPagesAndKeepsSearchSeparate(_ kind: MediaIndex.Kind) async throws {
        let service = FakeService()
        let category = kind.rawValue
        await service.set {
            let recent = Self.mediaRow("recent", category: category)
            $0.shelfPages["|"] = ["items": [recent], "next": "2"]
            $0.shelfPages["|2"] = ["items": [recent], "next": "3"]
            $0.shelfPages["|3"] = ["items": [], "next": "4"]
            $0.shelfPages["|4"] = ["items": [Self.mediaRow("old", category: category, source: "早期资料")], "next": NSNull()]
            $0.shelfPages["问|"] = ["items": [], "next": NSNull()]
        }
        let session = await connect(service)
        let connection = try #require(session.connection)
        let archive = connection.list(ShelfFilter(category: category))
        await archive.choose(ShelfFilter(category: category, source: "近期资料"))
        let search = connection.search(archive.base, on: "目录")
        await search.reload(query: "问", order: .name)

        let catalog = connection.mediaList(kind)
        let before = await service.calls.count
        await catalog.loadMedia()
        #expect(catalog.items.map(\.id) == ["recent", "old"])
        #expect(catalog.media?.groups.first(where: { $0.name == "早期资料" })?.all.first?.item.id == "old")
        #expect(catalog.loaded && !catalog.hasMore && catalog.problem == nil)
        #expect(archive.filter.source == "近期资料" && archive.items.map(\.id) == ["recent"] && archive.hasMore)
        #expect(search.answers("问"))

        let requests = try await service.calls.dropFirst(before).filter { $0.operation == "shelf" }.map {
            try #require(JSONSerialization.jsonObject(with: $0.body) as? [String: Any])
        }
        #expect(requests.compactMap { $0["after"] as? String } == ["", "2", "3", "4"])
        #expect(requests.allSatisfy {
            $0["category"] as? String == category && $0["query"] as? String == "" && $0["source"] == nil && $0["order"] == nil
        })
    }

    @Test func mediaCatalogRefreshReplacesEveryPageAndCanRetryACursorCycle() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.mediaRow("a", category: "播客")], "next": "2"]
            $0.shelfPages["|2"] = ["items": [Self.mediaRow("b", category: "播客")], "next": NSNull()]
        }
        let session = await connect(service)
        let connection = try #require(session.connection)
        let catalog = connection.mediaList(.podcast)
        await catalog.loadMedia()
        let generation = catalog.media?.generation
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.mediaRow("new", category: "播客")], "next": "2"]
            $0.shelfPages["|2"] = ["items": [], "next": "3"]
            $0.shelfPages["|3"] = ["items": [], "next": "2"]
        }
        await catalog.loadMedia(refresh: true)
        #expect(catalog.problem != nil && !catalog.loading)
        #expect(catalog.items.map(\.id) == ["a", "b"] && catalog.media?.generation == generation)

        await service.set {
            $0.shelfPages["|2"] = ["items": [Self.mediaRow("older", category: "播客")], "next": NSNull()]
        }
        await connection.refreshLists()
        #expect(catalog.items.map(\.id) == ["new", "older"])
        #expect(catalog.media?.recent.map { $0.talk.item.id }.sorted() == ["new", "older"])
        #expect(catalog.problem == nil && catalog.media?.generation != generation)
    }

    @Test func mediaCatalogDropsRevokedRowsAndClearsAfterSessionRevocation() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.mediaRow("a", category: "会议")], "next": "2"]
            $0.shelfPages["|2"] = ["items": [Self.mediaRow("b", category: "会议")], "next": NSNull()]
        }
        let session = await connect(service)
        let connection = try #require(session.connection)
        let catalog = connection.mediaList(.meeting)
        await catalog.loadMedia()
        let removed = try #require(catalog.items.last?.key)

        await service.set { $0.slow.insert("shelf") }
        let before = await service.calls.filter { $0.operation == "shelf" }.count
        let refresh = Task { await catalog.loadMedia(refresh: true) }
        let asked = await until { await service.calls.filter { $0.operation == "shelf" }.count > before }
        #expect(asked && catalog.loading)
        connection.forget(removed)
        #expect(catalog.items.map(\.id) == ["a"] && catalog.media?.recent.map(\.id) == catalog.items.map(\.key))
        await refresh.value
        #expect(catalog.items.map(\.id) == ["a"])
        #expect(catalog.media?.groups.flatMap(\.all).map(\.id) == catalog.items.map(\.key))
        #expect(!connection.knows(removed))

        await service.set {
            $0.slow.remove("shelf")
            $0.answering = { operation, input in
                if operation == "pair_status" || (operation == "shelf" && input["after"] as? String == "2") {
                    return .refusal(403, "access_denied")
                }
                return nil
            }
        }
        await catalog.loadMedia(refresh: true)
        #expect(session.connection == nil)
        #expect(catalog.items.isEmpty && catalog.media == nil && !catalog.loaded && !catalog.loading)
    }

    @Test func deniedDirectoryForgetsTitlesEvenWhenPairingStaysValid() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.mediaRow("a", category: "会议")], "next": NSNull()]
        }
        let session = await connect(service)
        let connection = try #require(session.connection)
        let catalog = connection.mediaList(.meeting)
        await catalog.loadMedia()
        let key = try #require(catalog.items.first?.key)
        #expect(connection.knows(key))
        await service.set {
            $0.answering = { operation, _ in
                operation == "shelf" ? .refusal(403, "access_denied") : nil
            }
        }
        await catalog.loadMedia(refresh: true)
        #expect(!connection.knows(key))
        #expect(catalog.items.isEmpty && catalog.media == nil)
        #expect(session.connection === connection)
    }

    @Test func endlessUniqueMediaCursorsStopWithoutPublishingPartialRows() async throws {
        let service = FakeService()
        await service.set {
            for n in 0...200 {
                let cursor = n == 0 ? "" : String(n)
                $0.shelfPages["|" + cursor] = ["items": [Self.mediaRow("a", category: "会议")], "next": String(n + 1)]
            }
        }
        let session = await connect(service)
        let connection = try #require(session.connection)
        let catalog = connection.mediaList(.meeting)
        await catalog.loadMedia()
        #expect(catalog.problem != nil && catalog.media == nil && catalog.items.isEmpty)
        #expect(await service.calls.filter { $0.operation == "shelf" }.count == 200)
    }

    // MARK: Days

    @Test func rowsStandUnderDaysAndThenMonths() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Int {
            Int(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!.timeIntervalSince1970)
        }
        let now = Date(timeIntervalSince1970: Double(moment(2026, 12, 3, 9)))
        let moments = [moment(2026, 12, 3, 8), moment(2026, 12, 3, 0), moment(2026, 12, 2, 23), moment(2026, 11, 27, 0), moment(2026, 11, 26, 23), moment(2026, 11, 1, 0), moment(2025, 11, 1, 0)]
        let items = moments.enumerated().map { ShelfItem(kind: .doc, id: "\($0)", title: "", rev: 1, updated: $1) }
        let days = ShelfDays.of(items, now: now, calendar: calendar, moment: \.updated)
        #expect(days.map(\.title) == ["今天，12月3日 周四", "昨天，12月2日 周三", "11月27日 周五", "2026年11月", "2025年11月"])
        #expect(days.map(\.items.count) == [2, 1, 1, 2, 1] && Set(days.map(\.id)).count == 5)
        // The other way round the month comes first and the days follow.
        #expect(ShelfDays.of(items.reversed(), now: now, calendar: calendar, moment: \.updated).map(\.items.count) == [1, 2, 1, 1, 2])
    }

    // MARK: Search

    @Test func aSearchFindsTextsNotesAndTranscripts() async throws {
        let library = library
        let body = try await add(library, "一", "开头。\n\n这里说到**量子**计算机。\n\n再说一次量子计算机。", at: 500)
        let noted = try await add(library, "二", "一段被划线的话。", at: 400), thought = try await add(library, "三", at: 300)
        let heard = try await add(library, "四", at: 200, audio: "https://example.org/a.mp3"), named = try await add(library, "量子 计算机入门", at: 100)
        try await add(library, "五", "没有关系。", at: 600)
        _ = try await library.keep(Transcript(parts: [.init(at: 0, text: "大家好"), .init(at: 9, text: "今天聊量子计算机的进展")], language: "zh", origin: .heard, title: "", seconds: 0, show: ""), of: heard)
        let (_, connection) = try await opened(library), list = connection.shelf
        let page = connection.page(kind: .doc, id: noted, title: "", updated: 0)
        await page.open()
        await page.seeking?.value
        let mark = try #require(page.highlight(0..<4, at: [page.current[0].id]))
        page.setNote(mark, "想到量子计算机")
        connection.page(kind: .doc, id: thought, title: "", updated: 0).setReflection("量子计算机还很远")

        await list.reload(query: "量子计算机")
        #expect(list.items.map(\.id) == [body, noted, thought, heard] && !list.isCut)
        let hits = list.items.map { list.hits[$0.key] }
        #expect(hits.map(\.?.place) == [.body, .note, .reflection, .transcript])
        // Marks inside the words do not hide them.
        #expect(hits[0]?.excerpt == "这里说到量子计算机。" && hits[1]?.mark == mark && hits[3]?.part == 1)
        await list.reload(query: "量子")
        #expect(list.items.first?.id == named && list.items.count == 5)

        // It opens where the words stand, also when the page was open before.
        page.seek("量子计算机", hits[1]!)
        await page.seeking?.value
        #expect(page.placeID == page.current[0].id && page.isAsked)
        let first = connection.page(kind: .doc, id: body, title: "", updated: 0)
        first.seek("量子计算机", hits[0]!)
        await first.seeking?.value
        await first.open()
        await first.seeking?.value
        #expect(first.current.first { $0.id == first.placeID }?.kind == .paragraph("这里说到**量子**计算机。"))
        first.go(to: .body, block: first.current[0].id)
        first.seek("量子计算机", hits[0]!)
        await first.seeking?.value
        #expect(first.placeID != first.current[0].id)
        let other = connection.page(kind: .doc, id: heard, title: "", updated: 0)
        other.seek("量子计算机", hits[3]!)
        await other.seeking?.value
        await other.open()
        await other.seeking?.value
        #expect(other.aside == .words(1))
        let third = connection.page(kind: .doc, id: thought, title: "", updated: 0)
        await third.open()
        await third.seeking?.value
        third.seek("量子计算机", hits[2]!)
        await third.seeking?.value
        #expect(third.aside == .notes)
    }

    @Test func neitherCaseNorWidthNorAccentsHideWords() async throws {
        let library = library
        try await add(library, "一", "用 ＧＰＴ－５ 写的 Résumé。")
        let list = try await opened(library).connection.shelf
        for words in ["gpt-5", "ＧＰＴ-5", "résumé", "写的"] {
            await list.reload(query: words)
            #expect(list.items.count == 1, "\(words)")
        }
        await list.reload(query: "gpt-6")
        #expect(list.items.isEmpty && list.problem == nil)
    }

    @Test func marksOfATextAndOfAFileDoNotHideWords() async throws {
        let library = library
        try await add(library, "一", "只有**量子**计算机这一处。")
        let heard = try await add(library, "二", audio: "https://example.org/a.mp3")
        _ = try await library.keep(Transcript(parts: [.init(at: 0, text: "他说\"走/停\"都行")], language: "zh", origin: .heard, title: "", seconds: 0, show: ""), of: heard)
        let list = try await opened(library).connection.shelf
        for words in ["量子计算机", "\"走/停\""] {
            await list.reload(query: words)
            #expect(list.items.count == 1 && list.hits.values.first?.excerpt.contains(words) == true, "\(words)")
        }
    }

    @Test func linksLinesAndCodeDoNotHideWords() async throws {
        let library = library
        try await add(library, "一", "先说别的。\n\n[苹果](https://example.com/a_b)公司的 long\nline 在这里。\n\n```\nlet answer = 42\n```")
        let heard = try await add(library, "二", audio: "https://example.org/a.mp3")
        _ = try await library.keep(Transcript(parts: [.init(at: 0, text: "spoken\nwords")], language: "en", origin: .heard, title: "", seconds: 0, show: ""), of: heard)
        let connection = try await opened(library).connection, list = connection.shelf
        for words in ["苹果公司", "long line", "long  line", "answer = 42", "spoken words"] {
            await list.reload(query: words)
            #expect(list.items.count == 1 && list.hits.count == 1, "\(words)")
        }
        await list.reload(query: "answer = 42")
        let page = connection.page(list.items[0])
        page.seek("answer = 42", list.hits.values.first)
        await page.seeking?.value
        await page.open()
        await page.seeking?.value
        #expect(page.current.first { $0.id == page.placeID }?.kind == .code("let answer = 42"))
    }

    @Test func marksOfLinesDoNotHideWords() async throws {
        let library = library
        try await add(library, "一", "> foo\n> bar well-known\n\nNew\u{a0}York one<br>two\n\n[wiki](<https://example.org/A_(b)>) end")
        let list = try await opened(library).connection.shelf
        for words in ["foo bar", "well-known", "bar well-", "New York", "one two", "wiki end"] {
            await list.reload(query: words)
            #expect(list.items.count == 1, "\(words)")
        }
    }

    @Test(.timeLimit(.minutes(1))) func textsMadeToTakeForEverDoNot() async throws {
        let clock = ContinuousClock()
        let spaces = String(repeating: " ", count: 100_000), links = String(repeating: "](", count: 200_000), names = String(repeating: "@(<name>", count: 200_000)
        #expect(clock.measure { _ = ArticleFacts(in: "作者：a\(spaces)b\n作者：" + spaces + "\n作者：林一") } < .seconds(2))
        #expect(ArticleFacts(in: "作者：a\(spaces)b\n作者：林一").author == "林一")
        #expect(clock.measure { _ = FeedReader.author(names) } < .seconds(2))
        #expect(clock.measure { _ = SearchWords("没有").mayStand(in: Data(links.utf8)) } < .seconds(2))
    }

    @Test func anAuthorCannotPassForAnotherFact() {
        let line = ArticleFacts(author: ArticleFacts.name("张三 · · 时长：9:99:99 · 发表于：1999-01-01")).line, read = ArticleFacts(in: line)
        #expect(read.seconds == nil && read.published == nil && read.author?.hasPrefix("张三") == true)
        #expect(ArticleFacts.name("列夫·托尔斯泰") == "列夫·托尔斯泰")
    }

    /// A page that arrives reloads the lists, also while the words of a person are on their way.
    @Test func aRefreshKeepsWhatWasAskedFor() async throws {
        let library = library
        try await add(library, "苹果", at: 200)
        try await add(library, "北京", at: 100)
        let connection = try await opened(library).connection, list = connection.shelf
        try #require(await until { connection.revision > 0 })
        await list.reload()
        // Queue the refresh on this same actor. Enter reload directly so its
        // request is registered before the refresh can run at the first await.
        let duringSearch = Task { @MainActor in
            #expect(list.loading && list.query.isEmpty && list.wanted.query == "苹果")
            await connection.refreshLists()
        }
        await list.reload(query: "苹果")
        await duringSearch.value
        #expect(list.query == "苹果" && list.items.map(\.title) == ["苹果"])
        await list.reload(query: "")
        let duringSort = Task { @MainActor in
            #expect(list.loading && list.order == .newest && list.wanted.order == .name)
            await connection.refreshLists()
        }
        await list.reload(order: .name)
        await duringSort.value
        #expect(list.order == .name && list.items.map(\.title) == ["北京", "苹果"])
    }

    @Test func aSearchThatWasGivenUpDoesNotComeBack() async throws {
        let library = library
        try await add(library, "苹果", at: 200)
        try await add(library, "北京", at: 100)
        let connection = try await opened(library).connection, list = connection.shelf
        await list.reload()
        let search = Task { await list.reload(query: "苹果", order: .name) }
        search.cancel()
        await search.value
        #expect(list.query.isEmpty && list.wanted.query.isEmpty && list.wanted.order == .newest && !list.loading && list.items.count == 2)
        await list.reload()
        #expect(list.query.isEmpty && list.items.map(\.title) == ["苹果", "北京"])
    }

    @Test func todayStaysByDayWhateverTheShelfIsSortedBy() async throws {
        let library = library
        try await add(library, "乙", at: Int(Date.now.timeIntervalSince1970))
        let connection = try await opened(library).connection
        await connection.shelf.reload(order: .name)
        await connection.today.reload(order: .name)
        #expect(connection.shelf.order == .name && connection.today.order == .newest && connection.today.hasDays && connection.today.items.count == 1)
    }

    @Test func aSearchDoesNotFollowTheOrderOfTheList() async throws {
        let library = library
        for number in 0..<160 { try await add(library, "文章 \(number)", "常见的词。", at: 1000 - number) }
        let list = try await opened(library).connection.shelf
        await list.reload(query: "常见", order: .oldest)
        #expect(list.items.count == 150 && list.items.first?.title == "文章 0")
    }

    @Test func wordsInAnAddressAreFoundWithoutAnExcerpt() async throws {
        let library = library
        try await add(library, "一", "见[这里](<https://example.com/hidden-name>)。")
        let list = try await opened(library).connection.shelf
        await list.reload(query: "hidden-name")
        #expect(list.items.count == 1 && list.hits.isEmpty)
    }

    @Test func aCommonWordShowsTheFirstHundredFifty() async throws {
        let library = library
        for number in 0..<160 { try await add(library, "文章 \(number)", "常见的词。", at: 1000 - number) }
        let list = try await opened(library).connection.shelf
        await list.reload(query: "常见")
        #expect(list.items.count == 150 && list.isCut && !list.hasMore && list.items.first?.title == "文章 0")
    }

    @Test func aFilterNarrowsASearch() async throws {
        let library = library, other = Feed(title: "另一个", kind: "信息", group: "", address: "https://example.net/feed", start: 5)
        try await add(library, "一", "相同的词")
        try await add(library, "二", "相同的词", of: other)
        let connection = try await opened(library).connection, list = connection.list(ShelfFilter(source: "另一个"))
        await list.reload(query: "相同")
        #expect(list.items.map(\.title) == ["二"])
    }

    @Test func notesOfThisPhoneAreFoundBesideAService() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [ReadingTests.row("a"), ReadingTests.row("b")], "next": NSNull()]
            $0.shelfPages["心得|"] = ["items": [ReadingTests.row("b")], "next": NSNull()]
        }
        let connection = try #require(await connect(service).connection)
        await connection.shelf.reload()
        connection.page(connection.shelf.items[0]).setReflection("一点心得")
        await connection.shelf.reload(query: "心得")
        #expect(connection.shelf.unlisted == 0 && connection.shelf.items.map(\.id) == ["b"] && connection.shelf.noted.map(\.id) == ["a"])
        #expect(connection.shelf.hits.values.map(\.excerpt) == ["一点心得"])
        await connection.shelf.reload(query: "")
        #expect(connection.shelf.noted.isEmpty && connection.shelf.hits.isEmpty)
    }

    // MARK: Facts

    @Test func anArticleNamesItsAuthorAndDate() async throws {
        let library = library, published = 1_796_100_000
        let id = try await add(library, "一", published: published, author: "林一")
        try await add(library, "二", author: "合成周刊")
        let connection = try await opened(library).connection
        await connection.shelf.reload()
        #expect(Set(connection.shelf.items.map(\.author)) == ["林一", nil])
        let page = connection.page(kind: .doc, id: id, title: "", updated: 0)
        await page.open()
        await page.seeking?.value
        #expect(page.document?.author == "林一" && page.document?.published == published)
        #expect(page.document?.body.contains(" · 作者：林一") == true)
        let day = Calendar.current.dateComponents([.month, .day], from: Date(timeIntervalSince1970: Double(published)))
        #expect(page.facts.contains("林一") && page.facts.last?.hasSuffix("\(day.month ?? 0)月\(day.day ?? 0)日") == true)
    }

    @Test(arguments: [("- 来源：某报\n- 作者：林一\n- 发表时间：2026-12-01 08:30\n\n正文", "林一", true), ("发表于：2026-12-01 · 时长：1:02:03 · 作者：林一\n\n正文", "林一", true),
                      ("---\nauthor: \"Lin Yi\"\npublished: 2026-12-01\n---\n正文", "Lin Yi", true), ("作者：https://example.org/me\n\n正文", nil, false), ("正文里说作者很多", nil, false)])
    func factsAreReadFromTheText(_ body: String, _ author: String?, _ dated: Bool) {
        let facts = ArticleFacts(in: body)
        #expect(facts.author == author)
        #expect(facts.published.map { Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double($0))) } == (dated ? DateComponents(year: 2026, month: 12, day: 1) : nil))
        if body.contains("时长") { #expect(facts.seconds == 3723) }
    }

    @Test(arguments: [("<dc:creator>林一</dc:creator>", "林一"), ("<author>me@example.org (Lin Yi)</author>", "Lin Yi"), ("<author>me@example.org</author>", ""), ("<itunes:author>某台</itunes:author>", "某台"),
                      ("<author><name>林一</name><uri>https://example.org</uri></author>", "林一")])
    func aFeedNamesTheAuthor(_ mark: String, _ author: String) throws {
        let feed = "<rss xmlns:dc='d' xmlns:itunes='i'><channel><title>站</title><item><title>一</title><link>https://example.org/1</link>\(mark)</item></channel></rss>"
        #expect(try #require(FeedReader.read(Data(feed.utf8), from: URL(string: "https://example.org/feed")!)).items.first?.author == author)
    }

    @Test func aPageThatNamesItsAuthorTellsTheText() async throws {
        let library = library, inbox = Inbox(folder: InboxFolder(root.appending(path: "Inbox")))
        let id = try #require(inbox.store(title: "example.org", address: "https://example.org/a", remark: "备注"))
        let entry = try await library.collect(try #require(inbox.items.first { $0.id == id }), files: [])
        _ = try await library.arrived(entry, title: "原题", text: "第一段。", facts: ArticleFacts(author: "林一", published: ArticleFacts.moment("2026-12-01")))
        #expect(try await library.whole(entry)?.body == "备注\n\n发表于：2026-12-01 · 作者：林一\n\n原网页：https://example.org/a\n\n第一段。")
        #expect(try await library.entry(entry)?.author == "林一")
        #expect(try await library.entry(entry)?.summary == "备注 第一段。")
    }

    // MARK: Many at once

    @Test func severalArticlesGoIntoTheTrashTogether() async throws {
        let library = library
        for name in ["一", "二", "三"] { try await add(library, name) }
        let connection = try await opened(library).connection
        await connection.shelf.reload()
        let gone = connection.shelf.items.filter { $0.title != "二" }
        #expect(gone.allSatisfy(connection.canArchive))
        #expect(await connection.archive(gone) == nil)
        #expect(connection.shelf.items.map(\.title) == ["二"])
        await connection.loadTrash()
        #expect(Set(connection.trash.value?.map(\.title) ?? []) == ["一", "三"])
        let missing = ["x", "y"].map { ShelfItem(kind: .doc, id: $0, title: "", rev: 1, updated: 1) }
        #expect(await connection.archive(missing + connection.shelf.items)?.hasPrefix("有2篇没有移动。") == true)
        #expect(connection.shelf.items.isEmpty)
    }

    @Test func aRowIsSharedByItsPageOrAsOwnText() async throws {
        let library = library, connection = try await opened(library).connection
        let plain = try await library.collect(InboxItem(title: "一", text: "自己写的。"), files: [])
        let theirs = try await add(library, "三", "别人写的简介", audio: "https://example.org/a.mp3")
        var item = FeedItem()
        (item.title, item.link, item.text) = ("二", "https://example.org/2", "正文")
        _ = try await library.take(item, of: feed, at: .now)
        await connection.shelf.reload()
        let rows = connection.shelf.items
        #expect(await connection.share(try #require(rows.first { $0.title == "二" })) == .page(URL(string: "https://example.org/2")!))
        #expect(await connection.share(try #require(rows.first { $0.id == plain })) == .text("一\n\n自己写的。"))
        // The notes of a podcast without a page are the publisher's.
        #expect(await connection.share(try #require(rows.first { $0.id == theirs })) == .problem("这篇没有原网页，不能分享。"))
    }

    @Test func aServiceGivesOutOnlyThePage() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [ReadingTests.row("a"), ReadingTests.row("b")], "next": NSNull()]
            $0.documents["a"] = ReadingTests.document("a", body: "原网页：https://example.org/a\n\n别人写的")
            $0.documents["b"] = ReadingTests.document("b", body: "别人写的")
        }
        let connection = try #require(await connect(service).connection)
        await connection.shelf.reload()
        #expect(await connection.share(connection.shelf.items[0]) == .page(URL(string: "https://example.org/a")!))
        #expect(await connection.share(connection.shelf.items[1]) == .problem("这篇没有原网页，不能分享。"))
    }

    @Test func aTextThatIsLostDoesNotHoldUpASearch() async throws {
        let library = library
        try await add(library, "一", "苹果", at: 200)
        let lost = try await add(library, "二", "苹果", at: 100), connection = try await opened(library).connection
        let folder = library.root.appending(path: "Documents").appending(path: lost)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasPrefix("body-") { try FileManager.default.removeItem(at: folder.appending(path: name)) }
        await connection.shelf.reload(query: "苹果")
        #expect(connection.shelf.items.map(\.title) == ["一"] && connection.shelf.problem == nil)
    }

    @Test func aPlanTellsWhatWouldBeSentAndWhatNot() async throws {
        let library = library, long = String(repeating: "很长的正文。", count: 100), show = Feed(title: "合成播客", kind: "播客", group: "", address: "https://example.org/show", start: 5)
        let fresh = try await add(library, "新的", long), done = try await add(library, "写过的", long), short = try await add(library, "短的")
        let audio = try await add(library, "节目", "简介", of: show, audio: "https://example.org/a.mp3")
        _ = try await library.finish(done, made: "## 小结\n\n好。", tldr: "好", writer: "合成模型")
        let (session, _) = try await opened(library), episodes = try #require(session.episodes)
        let plan = await episodes.plan([fresh, done, short, audio])
        #expect(plan.articles == [.init(id: fresh, title: "新的")] && (plan.done, plan.silent, plan.unfit) == (1, 1, 1))
        #expect(plan.skipped == "1篇已有小结或正在排队，1篇只有音频，要逐篇点「转写」，1篇正文太短或还没取到")
        // Nothing is on the list before the person agrees.
        #expect(episodes.jobs.isEmpty)
        await episodes.start(plan.articles)
        #expect(episodes.jobs.map(\.id) == [fresh] && episodes.job(fresh)?.isAutomatic == false)
        #expect(await episodes.plan([fresh]).articles.isEmpty)
        // Another window had it written while the question stood here.
        await episodes.start([.init(id: done, title: "写过的")])
        #expect(episodes.jobs.map(\.id) == [fresh])
    }

    // MARK: Sources

    @Test func sameSourceLabelKeepsIndependentFeedTalliesAndCatalogIdentity() async throws {
        let library = library
        let second = Feed(title: feed.title, kind: "信息", group: "另一组", address: "https://example.net/feed", start: 5)
        let firstID = try await add(library, "甲", at: 100)
        let secondID = try await add(library, "乙", at: 101, of: second)
        try await add(library, "丙", at: 102, of: second)
        let (session, local) = try await opened(library)
        let subscriptions = try #require(session.subscriptions)
        await local.shelf.reload()
        let firstItem = try #require(local.shelf.items.first { $0.id == firstID })
        let secondItem = try #require(local.shelf.items.first { $0.id == secondID })
        local.set(.read, true, of: firstItem)
        await local.refreshCatalogFeeds()
        #expect(local.catalogFeedID(for: firstItem) == feed.id)
        #expect(local.catalogFeedID(for: secondItem) == second.id)
        #expect(subscriptions.tally(feed) == .init(count: 1, unread: 0, latest: 100))
        #expect(subscriptions.tally(second) == .init(count: 2, unread: 2, latest: 102))
        #expect(subscriptions.unread(in: [feed, second, second]) == 2)
    }

    @Test func subscriptionsCountWhatIsUnread() async throws {
        let library = library, other = Feed(title: "另一个", kind: "信息", group: "", address: "https://example.net/feed", start: 5)
        for number in 0..<3 { try await add(library, "一 \(number)", at: 100 + number) }
        try await add(library, "二", at: 900, of: other)
        let (session, connection) = try await opened(library), subscriptions = try #require(session.subscriptions)
        await connection.shelf.reload()
        connection.set(.read, true, of: try #require(connection.shelf.items.first { $0.title == "一 1" }))
        await subscriptions.count()
        #expect(subscriptions.tally(feed) == .init(count: 3, unread: 2, latest: 102))
        #expect(subscriptions.sorted([feed, other], by: .newest).map(\.title) == ["另一个", "合成周刊"])
        #expect(subscriptions.sorted([other, feed], by: .unread).map(\.title) == ["合成周刊", "另一个"])
        #expect(await subscriptions.unread(of: [feed.title]).count == 2)
        // The list that opens shows the same number.
        let list = connection.list(ShelfFilter(source: feed.title))
        await list.reload()
        #expect(list.items.count == 3)
    }

    @Test func aFoldedSourceIsOneRowAndStaysSo() throws {
        let items = [("a", "甲"), ("b", "乙"), ("c", "甲"), ("d", "")].map { ShelfItem(kind: .doc, id: $0.0, title: $0.0, rev: 1, updated: 1, source: $0.1) }
        let folded = FoldedSources(folder: root, name: "a.json")
        #expect(Connection.fold(items, folded.names).count == 4)
        folded.set("甲", true)
        #expect(Connection.fold(items, folded.names).map(\.id) == ["a", "b", "d"])
        folded.set("", true)
        #expect(FoldedSources(folder: root, name: "a.json").names == ["甲"])
        FoldedSources.erase(in: root)
        #expect(FoldedSources(folder: root, name: "a.json").names.isEmpty)
    }
}
