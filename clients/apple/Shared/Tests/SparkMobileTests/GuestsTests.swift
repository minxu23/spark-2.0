import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The lists of this phone with what a connected service has. The rules are in `docs/产品规格/手机版新界面.md`.
@MainActor @Suite final class GuestsTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-guests-" + UUID().uuidString)
    private let service = ArticleService()
    private let now = Int(Date().timeIntervalSince1970)
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func session(_ store: any DeviceStore = MemoryStore()) -> MobileSession {
        let session = MobileSession(store: store, notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.showLibrary()
        return session
    }

    @discardableResult private func connect(_ session: MobileSession, syncs: Bool = false, remember: Bool = false) async throws -> Connection {
        await service.base.set {
            $0.state = "allowed"
            $0.abilities = ["library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": false] as [String: Any],
                            "continuity": ["version": 1, "personal": true] as [String: Any]]
        }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: remember)
        #expect(await until { session.connection != nil })
        let connection = try #require(session.connection), local = try #require(session.local), sync = try #require(session.librarySync)
        connection.sync.pauses = (change: 0.01, place: 0.01, retry: 60, watch: 30)
        connection.store.setSyncs(true)
        sync.turn(syncs)
        #expect(await until { local.guests?.last != nil && (!syncs || sync.last != nil && !sync.isWorking) })
        #expect(session.current === local)
        return local
    }

    @discardableResult private func collect(_ session: MobileSession, _ title: String, _ text: String = "", _ address: String? = nil) async throws -> String {
        var item = InboxItem(title: title, text: text)
        item.address = address
        let id = try await #require(session.library).collect(item, files: [])
        await session.local?.refreshLists()
        return id
    }

    private func rows(_ local: Connection, _ filter: ShelfFilter = ShelfFilter()) async -> [ShelfItem] {
        await local.refreshLists()
        let list = local.list(filter)
        await list.reload()
        return list.items
    }

    private func titles(_ local: Connection, _ filter: ShelfFilter = ShelfFilter()) async -> [String] { await rows(local, filter).map(\.title).sorted() }

    private func one(_ local: Connection, _ title: String) async throws -> ShelfItem {
        let found = await rows(local).filter { $0.title == title }
        #expect(found.count == 1)
        return try #require(found.first)
    }

    /// Everything that lies in the folders of the app.
    private func holds(_ words: String) -> Bool {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.contains { $0.lastPathComponent.contains(words) || (try? String(contentsOf: $0, encoding: .utf8))?.contains(words) == true }
    }

    @Test func whatOnlyTheServiceHasStandsInTheLists() async throws {
        await service.set {
            $0.articles["mine"] = .init(title: "自己的", body: "正文", category: "论文", source: "某刊")
            $0.articles["report"] = .init(title: "服务的报告", body: "引文", category: "报告")
            $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, category: "剪藏", source: "秘密来源", owner: "friend")
        }
        let session = session()
        try await collect(session, "手机上的", "想法")
        let local = try #require(session.local)
        #expect(await titles(local) == ["手机上的"])
        try await connect(session)
        for (title, away) in [("手机上的", nil), ("自己的", .own), ("服务的报告", .report), ("别人的", .shared)] as [(String, ShelfItem.Away?)] {
            #expect(try await one(local, title).away == away)
        }
        #expect(await titles(local, ShelfFilter(list: .shared)) == ["别人的"])
        #expect(await titles(local, ShelfFilter(category: "报告")) == ["服务的报告"])
        await local.facets.load()
        let counts = try #require(local.facets.value)
        #expect(counts.total == 4 && counts.lists?.shared == 1 && counts.lists?.unread == 4)
        #expect(counts.categories.first { $0.name == "论文" }?.unread == 1)
        // Every order and every part leads to all of them.
        for order in ShelfOrder.allCases {
            await local.shelf.reload(order: order)
            #expect(local.shelf.items.count == 4)
        }
    }

    /// Opened, starred, marked, searched, folded: nothing of it may lie in the library of this phone, and nothing at all after the end.
    // A theme that a service wrote has any title. Only the mark keeps it out of what is new and unread.
    @Test func aWrittenPageOfTheServiceIsNoNews() async throws {
        await service.set {
            $0.articles["episode"] = .init(title: "第一期", body: "正文", category: "播客", source: "示例节目")
            var summary = ArticleService.Article(title: "示例节目", body: "总结", category: "播客", source: "示例节目")
            var theme = ArticleService.Article(title: "共同的问题", body: "汇总", category: "播客", source: "示例节目")
            (summary.overview, theme.overview) = (true, true)
            ($0.articles["summary"], $0.articles["theme"]) = (summary, theme)
        }
        let session = session(), local = try await connect(session)
        await local.facets.load()
        let counts = try #require(local.facets.value)
        #expect(counts.lists?.unread == 1 && counts.categories.first { $0.name == "播客" }?.unread == 1)
        #expect(await titles(local) == ["第一期"])
        #expect(await titles(local, ShelfFilter(list: .unread)) == ["第一期"])
        await local.refreshToday()
        // The page of the day leaves these out by what each row says of itself.
        #expect(local.today.items.filter { !Gatherings.remoteSummary($0) }.map(\.title) == ["第一期"])
    }

    @Test func whatOthersShareIsNeverStoredHere() async throws {
        await service.set { $0.articles["given"] = .init(title: "别人的标题", body: "别人写的望远镜\n\n第二段", shared: true, source: "秘密来源", owner: "friend") }
        let session = session(), local = try await connect(session, syncs: true)
        let row = try await one(local, "别人的标题"), page = try #require(local.page(row.key))
        await page.open()
        #expect(page.document?.body.contains("望远镜") == true)
        page.set(.starred, true)
        page.place = 1
        #expect(page.highlight(0..<3, at: try #require(Passage.all(in: page.current).first).path) != nil)
        local.set(.later, true, of: row)
        await local.setFolded("秘密来源", true)
        #expect(local.isFolded(row) && !local.folded.names.contains("秘密来源"))
        await local.search(ShelfFilter(), on: "shelf").reload(query: "望远镜")
        await session.librarySync?.run(whole: true)
        await local.refreshToday()
        #expect(local.store.all.isEmpty)
        session.saveNotes()
        let library = root.appending(path: "Local").path
        let own = FileManager.default.enumerator(atPath: library)?.compactMap { $0 as? String } ?? []
        #expect(!own.contains { name in ["别人", "望远镜", "秘密来源", "given"].contains { word in name.contains(word) || (try? String(contentsOfFile: library + "/" + name, encoding: .utf8))?.contains(word) == true } })
        #expect(!holds("别人写的") && !holds("别人的标题"))
        await session.disconnect()
        #expect(!holds("秘密来源") && !holds("望远镜"))
    }

    @Test(arguments: [false, true]) func everythingOfTheServiceLeavesWithTheConnection(expired: Bool) async throws {
        await service.set { $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, source: "秘密来源", owner: "friend") }
        let session = session(), local = try await connect(session)
        let row = try await one(local, "别人的"), page = try #require(local.page(row.key))
        #expect(!local.isGone(row))
        await page.open()
        page.place = 0
        await local.refreshToday()
        await local.loadOpened()
        await local.facets.load()
        #expect(page.document?.body == "正文" && local.opened.count == 1 && local.picks?.count == 1 && !local.today.items.isEmpty)
        if expired {
            await service.base.set { $0.closed = "device_expired" }
            await session.recheck()
            #expect(session.isExpired)
        } else { await session.disconnect() }
        // At once, and not after the next reading.
        #expect(local.shelf.items.isEmpty && local.today.items.isEmpty && local.opened.isEmpty && local.picks?.isEmpty == true && local.facets.value == nil)
        #expect(local.isGone(row) && local.page(row.key) == nil && page.document == nil && page.blocks.isEmpty)
        local.set(.starred, true, of: row)
        #expect(local.store.all.isEmpty)
        #expect(await titles(local) == [])
    }

    @Test func anotherAccountSeesNothingOfTheEarlierOne() async throws {
        await service.set { $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, owner: "friend") }
        let session = session(), local = try await connect(session)
        let row = try await one(local, "别人的"), page = try #require(local.page(row.key))
        await page.open()
        local.set(.starred, true, of: row)
        await service.set { $0.articles = ["other": .init(title: "另一个人的", body: "正文", owner: "second")] }
        await service.base.set { $0.abilities["member"] = "second" }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        let first = session.connection
        await service.base.set { $0.abilities["member"] = "second" }
        #expect(await until { session.connection !== first && local.guests?.last != nil })
        #expect(page.document == nil && local.page(row.key) == nil)
        #expect(await titles(local) == ["另一个人的"])
        #expect(await rows(local).allSatisfy { $0.starred == false && $0.away == .own })
    }

    /// The same person again: the store goes on, and the open page of the earlier connection must not.
    @Test func pairingAgainEmptiesThePagesOfBefore() async throws {
        await service.set { $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, owner: "friend") }
        let session = session(), local = try await connect(session), first = session.connection
        let page = try #require(local.page(try await one(local, "别人的").key))
        await page.open()
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { session.connection !== first && session.connection != nil && local.guests?.last != nil })
        #expect(page.document == nil && local.guests?.service === session.connection)
        #expect(await titles(local) == ["别人的"])
    }

    @Test func theSameArticleStandsThereOnce() async throws {
        await service.set {
            $0.articles["a"] = .init(title: "同步过的", body: "正文")
            $0.articles["b"] = .init(title: "同一个网页", body: "正文", shared: true, owner: "friend", link: "http://example.com/x?utm_source=y")
            $0.articles["c"] = .init(title: "第一期", body: "正文", category: "播客", link: "https://show.example/")
            $0.articles["d"] = .init(title: "第二期", body: "正文", category: "播客", link: "https://show.example")
        }
        let session = session()
        try await collect(session, "同一个网页", "摘录", "https://example.com/x")
        let local = try await connect(session, syncs: true)
        #expect(await titles(local) == ["同一个网页", "同步过的", "第一期", "第二期"].sorted())
        await local.facets.load()
        #expect(local.facets.value?.total == 4)
        #expect(try await one(local, "同步过的").away == nil)
        #expect(await titles(local, ShelfFilter(list: .shared)) == ["同一个网页"])
    }

    @Test func choicesOfBothSidesCountTogether() async throws {
        await service.set { $0.articles["a"] = .init(title: "同一个网页", body: "正文", starred: true, link: "https://example.com/x") }
        let session = session(), id = try await collect(session, "同一个网页", "摘录", "https://example.com/x")
        let local = try await connect(session), row = try await one(local, "同一个网页")
        #expect(row.starred == true && local.merged(row).starred == true)
        // Taken back on both sides, or the other one would bring it back.
        local.set(.starred, false, of: row)
        #expect(local.merged(row).starred == false)
        #expect(await until { await service.articles["a"]?.starred == false })
        await local.facets.load()
        #expect(local.facets.value?.lists?.starred == 0)
        local.set(.read, true, of: row)
        #expect(local.store.record(.init(kind: .doc, id: id)).read?.value == true)
        #expect(await until { await service.articles["a"]?.read == true })
        await local.facets.load()
        #expect(local.facets.value?.lists?.unread == 0)
    }

    /// The page of the service is on the screen, and the article of this phone gets the choice too.
    @Test func choicesInTheReaderReachBothSides() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "同一个网页", body: "正文", link: "https://example.com/x", updated: now + 100, summary: "服务上的") }
        let session = session(), id = try await collect(session, "同一个网页", "手机上的", "https://example.com/x")
        let local = try await connect(session), page = try #require(local.page(try await one(local, "同一个网页").key))
        await page.open()
        page.set(.starred, true)
        #expect(page.state.starred == true && page.state.away == nil)
        #expect(local.store.record(.init(kind: .doc, id: id)).starred?.value == true)
        #expect(await until { await service.articles["a"]?.starred == true })
    }

    @Test func differentTextsOpenAtTheLaterOne() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "同一个网页", body: "服务上的", link: "https://example.com/x", updated: now + 100, summary: "服务上的") }
        let session = session(), id = try await collect(session, "同一个网页", "手机上的", "https://example.com/x")
        let local = try await connect(session), row = try await one(local, "同一个网页")
        #expect(row.away == .version)
        let versions = local.versions(of: row.key)
        #expect(versions.map(\.title) == ["手机上的版本", "Team 上的版本"])
        #expect(versions.map(\.key) == [.init(kind: .doc, id: id), row.key])
        let page = try #require(local.page(row.key))
        await page.open()
        #expect(page.document?.body == "服务上的")
        await service.set { $0.articles["a"]!.updated = 50 }
        await local.refreshGuests()
        #expect(try await one(local, "同一个网页").away == nil)
        #expect(local.versions(of: .init(kind: .doc, id: id)).count == 2)
    }

    /// The person's own one opens, however late the shared one is.
    @Test func aSharedTextNeverTakesThePlaceOfTheOwnOne() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "同一个网页", body: "朋友的", shared: true, owner: "friend", link: "https://example.com/x", updated: now + 100, summary: "朋友的") }
        let session = session()
        try await collect(session, "同一个网页", "手机上的", "https://example.com/x")
        let local = try await connect(session), row = try await one(local, "同一个网页")
        #expect(row.away == nil && local.versions(of: row.key).map(\.title) == ["手机上的版本", "别人分享的版本"])
        await service.set { $0.articles = [:] }
        await local.refreshGuests()
        #expect(try await one(local, "同一个网页").away == nil)
        #expect(await titles(local, ShelfFilter(list: .shared)) == [])
    }

    /// Neither one that a phone wrote nor one of the Mac: it does not stand on 「今天」, and the person's own is written all the same.
    @Test func aBriefOfSomebodyElseIsNotTheOneOfToday() async throws {
        await service.set { [now] in
            $0.articles["phone"] = .init(title: "朋友的简报", body: "朋友写的 [1]。", shared: true, category: "简报", source: PhoneBrief.source, owner: "friend", updated: now, summary: "朋友写的 [1]。")
            $0.articles["mac"] = .init(title: "朋友电脑上的简报", body: "朋友电脑写的。", shared: true, category: "简报", source: "Spark", owner: "friend", updated: now, summary: "朋友电脑写的。")
        }
        let session = session(), local = try await connect(session), library = try #require(session.library), since = now - 600
        func today() async throws -> (has: Bool, edition: Edition?) {
            let there = local.guests?.snapshot
            return (try await library.hasBrief(since: Date(timeIntervalSince1970: Double(since)), local.store.states, there),
                    try await library.edition(since: since, written: since, local.store.states, there))
        }
        // They are there, in the lists.
        #expect(await titles(local, ShelfFilter(category: "简报")) == ["朋友电脑上的简报", "朋友的简报"].sorted())
        var found = try await today()
        #expect(!found.has && found.edition == nil)
        // One that another device of the person wrote still counts, although the others are newer.
        await service.set { [now] in $0.articles["own"] = .init(title: "自己的简报", body: "自己写的 [1]。", category: "简报", source: PhoneBrief.source, updated: now - 60, summary: "自己写的 [1]。") }
        await local.refreshGuests()
        found = try await today()
        #expect(found.has && found.edition?.item.title == "自己的简报" && found.edition?.words == "自己写的 [1]。", "\(String(describing: found.edition?.words))")
    }

    @Test func aNameThatAnotherAccountHasThereStandsForTheSameArticle() async throws {
        let session = session(), id = try await collect(session, "自己的", "正文")
        await service.set { $0.articles[id] = .init(title: "自己的", body: "正文", shared: true, owner: "friend", summary: "正文") }
        let local = try await connect(session)
        #expect(try await one(local, "自己的").away == nil)
        try await session.library?.setArchived(id, true)
        // What others share stays there, although the person's own copy went to the trash.
        #expect(try await one(local, "自己的").away == .shared)
    }

    @Test func aSiteThatAFeedNamesForEveryArticleSaysNothing() async throws {
        await service.set { $0.articles["a"] = .init(title: "另一篇", body: "正文", shared: true, owner: "friend", link: "https://blog.example") }
        let session = session()
        try await collect(session, "一篇", "摘录", "https://blog.example/")
        #expect(await titles(try await connect(session)).count == 2)
    }

    @Test func textsThatOnlyLookDifferentAreOne() async throws {
        let text = String(repeating: "很长的一段文字。", count: 60), session = session()
        try await collect(session, "同一个网页", text, "https://example.com/x")
        await service.set { [now] in $0.articles["a"] = .init(title: "同一个网页", body: text, link: "https://example.com/x", updated: now + 100, summary: ("原网页：https://example.com/x " + text).prefix(159) + "…") }
        let local = try await connect(session), row = try await one(local, "同一个网页")
        #expect(row.away == nil && local.versions(of: row.key).isEmpty)
    }

    @Test func aShareIsNoOtherText() async throws {
        await service.set { $0.articles["a"] = .init(title: "甲", body: "正文", updated: 5) }
        let session = session(), local = try await connect(session, syncs: true)
        session.librarySync?.turn(false)
        await service.set { [now] in
            $0.articles["a"]!.rev += 1
            ($0.articles["a"]!.textRev, $0.articles["a"]!.updated, $0.articles["a"]!.summary) = (1, now + 100, "正文")
        }
        await local.refreshGuests()
        #expect(try await one(local, "甲").away == nil)
        await service.set {
            $0.articles["a"]!.rev += 1
            $0.articles["a"]!.textRev = $0.articles["a"]!.rev
        }
        await local.refreshGuests()
        #expect(try await one(local, "甲").away == .version)
    }

    @Test func everyOtherTextCanBeReached() async throws {
        await service.set { [now] in
            $0.articles["own"] = .init(title: "同一个网页", body: "手机上的", link: "https://example.com/x", updated: now + 100, summary: "手机上的")
            $0.articles["given"] = .init(title: "同一个网页", body: "朋友的", shared: true, owner: "friend", link: "https://example.com/x", updated: 5, summary: "朋友的")
            $0.articles["one"] = .init(title: "别的网页", body: "一", shared: true, owner: "friend", link: "https://example.com/y", summary: "一")
            $0.articles["two"] = .init(title: "别的网页", body: "二", shared: true, owner: "other", link: "https://example.com/y", summary: "二")
        }
        let session = session()
        try await collect(session, "同一个网页", "手机上的", "https://example.com/x")
        let local = try await connect(session)
        #expect(await rows(local).count == 2)
        // The own copy on the service says the same, so nothing leads there.
        let own = try await one(local, "同一个网页")
        #expect(own.away == nil && local.versions(of: own.key).map(\.title) == ["手机上的版本", "别人分享的版本"])
        #expect(local.versions(of: try await one(local, "别的网页").key).map(\.title) == ["别人分享的版本", "别人分享的版本 2"])
        await service.set { $0.articles["two"]!.summary = "一" }
        await local.refreshGuests()
        #expect(local.versions(of: try await one(local, "别的网页").key).isEmpty)
    }

    @Test func whatNoListHasShownYetOpensToo() async throws {
        let session = session(), local = try await connect(session)
        var item = InboxItem(title: "很早的一篇", text: "正文")
        item.address = "https://example.com/x"
        let id = try await #require(session.library).collect(item, files: [])
        #expect(local.page(ShelfItem.Key(kind: .doc, id: id)) == nil)
        await local.pick()
        #expect(local.picks?.map(\.item.id) == [id])
        #expect(local.page(ShelfItem.Key(kind: .doc, id: id)) != nil)
    }

    /// Several of them at once, while the list is on its way.
    @Test func whatIsTakenBackDuringARefreshStays() async throws {
        await service.set { for one in 1...5 { $0.articles["a\(one)"] = .init(title: "第 \(one) 篇", body: "正文") } }
        let session = session(), local = try await connect(session), all = await rows(local), discarded = local.discarding(all)
        async let reading: Void = local.refreshGuests()
        #expect(await local.archive(all) == nil)
        #expect(await titles(local) == [])
        #expect(await local.putBack(discarded) == nil)
        await reading
        #expect(await titles(local).count == 5)
        await local.refreshGuests()
        #expect(await titles(local).count == 5)
    }

    /// The friend takes it back while it is open and stands in a search.
    @Test func aRefreshNoticesWhatWasTakenBack() async throws {
        await service.set { $0.articles["given"] = .init(title: "别人的望远镜", body: "正文", shared: true, owner: "friend") }
        let session = session(), local = try await connect(session), row = try await one(local, "别人的望远镜")
        let search = local.search(ShelfFilter(), on: "shelf"), page = try #require(local.page(row.key))
        await search.reload(query: "望远镜")
        await page.open()
        await local.loadOpened()
        try #require(search.items.count == 1 && page.document != nil)
        await service.set { $0.articles["given"] = nil }
        await local.refreshGuests()
        #expect(search.items.isEmpty && page.document == nil)
    }

    @Test func aTrashThatFailsThereLeavesBoth() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "两份", body: "服务上的", link: "https://example.com/x", updated: now + 100, summary: "服务上的") }
        let session = session(), id = try await collect(session, "两份", "手机上的", "https://example.com/x")
        let local = try await connect(session), row = try await one(local, "两份")
        await service.set { $0.away = true }
        #expect(await local.archive([row]) != nil)
        #expect(try await session.library?.entry(id)?.archived == false)
        await service.set { $0.away = false }
        await local.refreshGuests()
        #expect(await titles(local) == ["两份"])
    }

    @Test func addressesThatOnlyLookAlikeAreNotOne() async throws {
        await service.set {
            $0.articles["a"] = .init(title: "首页上的乙", body: "乙", link: "https://blog.example/?utm_source=rss")
            $0.articles["b"] = .init(title: "周刊第二条", body: "二", link: "https://example.com/weekly#b")
            $0.articles["c"] = .init(title: "改过的标题", body: "三", link: "https://example.com/post#comments")
        }
        let session = session()
        try await collect(session, "首页上的甲", "甲", "https://blog.example/?utm_source=rss")
        try await collect(session, "周刊第一条", "一", "https://example.com/weekly#a")
        try await collect(session, "标题", "三", "https://example.com/post")
        let local = try await connect(session)
        #expect(await rows(local).count == 5)
    }

    @Test func aStarStaysOnThisPhone() async throws {
        await service.set { $0.articles["a"] = .init(title: "两份", body: "同样", starred: true, link: "https://example.com/x", summary: "同样") }
        let session = session()
        try await collect(session, "两份", "同样", "https://example.com/x")
        let local = try await connect(session), row = try await one(local, "两份")
        try #require(row.starred == true)
        local.set(.starred, false, of: row)
        #expect(local.merged(row).starred == false)
        local.set(.starred, true, of: row)
        await session.disconnect()
        #expect(try await one(local, "两份").starred == true)
    }

    /// The words of a note that belongs to the account there.
    @Test func aSearchKeepsNothingOfTheEarlierAccount() async throws {
        await service.set { $0.articles["given"] = .init(title: "望远镜", body: "正文", shared: true, owner: "friend") }
        let session = session()
        try await collect(session, "手机上的望远镜", "正文")
        let local = try await connect(session), search = local.search(ShelfFilter(), on: "shelf")
        await search.reload(query: "望远镜")
        try #require(search.items.count == 2)
        await local.shelf.choose(ShelfFilter(source: "别人的来源"))
        await session.disconnect()
        #expect(local.shelf.filter == ShelfFilter())
        #expect(await until { search.items.map(\.title) == ["手机上的望远镜"] })
    }

    @Test func withoutANetworkTheKeptArticlesCanBeOpened() async throws {
        await service.set {
            $0.articles["own"] = .init(title: "自己的", body: "离线也要能读")
            $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, owner: "friend")
        }
        let store = MemoryStore(), first = session(store), local = try await connect(first, remember: true)
        first.connection?.offline.turn(true)
        for row in await rows(local) { await local.page(row.key)?.open() }
        #expect(local.savedOfGuests.isEmpty)
        await service.set { $0.away = true }
        let second = session(store)
        second.restore()
        #expect(await until { !second.restoring && second.local?.guests != nil })
        let later = try #require(second.local)
        await later.refreshGuests()
        #expect(later.savedOfGuests.map(\.title) == ["自己的"])
        let page = try #require(later.page(ShelfItem.Key(kind: .doc, id: "own", isAway: true)))
        await page.open()
        #expect(page.document?.body == "离线也要能读")
        await second.disconnect()
        #expect(later.savedOfGuests.isEmpty && later.page(ShelfItem.Key(kind: .doc, id: "own", isAway: true)) == nil)
    }

    /// Answers that are on their way while the connection ends.
    @Test func nothingComesBackAfterTheEnd() async throws {
        await service.set {
            for number in 0..<20 { $0.articles["g\(number)"] = .init(title: "别人的 \(number)", body: "说到望远镜", shared: true, owner: "friend") }
        }
        let session = session(), local = try await connect(session), list = local.search(ShelfFilter(), on: "shelf")
        for round in 0..<12 {
            await list.reload(query: "别人")
            #expect(list.items.count == 20)
            let row = try #require(local.guests?.row(.init(kind: .doc, id: "g\(round)", isAway: true))), page = try #require(local.page(row.key))
            async let opening: Void = page.open()
            async let search: Void = list.reload(query: "望远镜")
            async let more: Void = local.shelf.reload()
            async let pick: Void = local.pick(others: true)
            async let guests: Void = local.refreshGuests()
            for _ in 0..<round * 3 { await Task.yield() }
            await session.disconnect()
            _ = await (opening, search, more, pick, guests)
            #expect(await until { !list.loading && !list.searching && !local.shelf.loading })
            #expect(list.items.isEmpty && list.hits.isEmpty && local.shelf.items.isEmpty && local.picks?.isEmpty == true)
            // The page of an attachment or of the notes may still be on the screen.
            #expect(page.document == nil && page.blocks.isEmpty && page.highlight(0..<1, at: [0]) == nil)
            try await connect(session)
        }
    }

    @Test func aServiceCannotSendEndlessOrImpossibleRows() async throws {
        await service.set {
            $0.articles["late"] = .init(title: "很晚", body: "正文", updated: .max)
            $0.articles["early"] = .init(title: "很早", body: "正文", updated: -5)
            $0.articles["a b"] = .init(title: "怪名字", body: "正文")
        }
        let local = try await connect(session()), rows = await rows(local)
        #expect(rows.map(\.updated) == [253_402_300_799, 0])
        #expect(ShelfDays.of(rows, moment: local.shelf.moment).count == 2)
await service.set { $0.articles = ["given": .init(title: "别人的", body: "正文", owner: "friend", away: "version")] }
        await local.refreshGuests()
        #expect(try await one(local, "别人的").away == .shared)
        let there = try #require(local.guests?.service)
        await there.shelf.reload()
        #expect(there.shelf.items.map(\.away) == [nil])
    }

    @Test func countsOfSubscriptionsKnowTheService() async throws {
        await service.set { $0.articles["a"] = .init(title: "服务的", body: "正文", source: "某刊") }
        let session = session(), local = try await connect(session)
        local.set(.read, true, of: try await one(local, "服务的"))
        #expect(try await session.library?.tallies(local.store.states, there: local.guests?.snapshot)["某刊"] == .init(count: 1, unread: 0, latest: 100))
    }

    @Test func whatWasTakenAwayHereDoesNotComeBack() async throws {
        await service.set {
            $0.articles["a"] = .init(title: "甲", body: "正文")
            $0.articles["b"] = .init(title: "同一个网页", body: "正文", link: "https://example.com/x")
        }
        let session = session(), local = try await connect(session, syncs: true)
        session.librarySync?.turn(false)
        try await session.library?.setArchived("a", true)
        #expect(await titles(local) == ["同一个网页"])
        // The same without any syncing, known only by its address.
        let id = try await collect(session, "同一个网页", "摘录", "https://example.com/x")
        try await session.library?.setArchived("b", true)
        try await session.library?.setArchived(id, true)
        #expect(await titles(local) == [])
        // Sharing it raises the revision too, but the words stay.
        await service.set { $0.articles["a"]!.rev += 1 }
        await local.refreshGuests()
        #expect(await titles(local) == [])
        await service.set { [now] in
            $0.rewrite("a", "服务改过")
            $0.articles["a"]!.updated = now + 1000
        }
        await local.refreshGuests()
        #expect(await titles(local) == ["甲"])
        await service.set { $0.articles["a"]!.textRev = 1 }
        await local.refreshGuests()
        #expect(await titles(local) == [])
    }

    /// The person looks at the older text of this phone, and takes the article away there.
    @Test func trashingTheOlderTextInTheReaderTakesBoth() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "两份", body: "服务上的", link: "https://example.com/x", updated: now + 100, summary: "服务上的") }
        let session = session(), id = try await collect(session, "两份", "手机上的", "https://example.com/x")
        let local = try await connect(session), page = try #require(local.page(kind: .doc, id: id, title: "两份", updated: 0))
        await page.open()
        #expect(page.leaving.away == .version)
        let discarded = local.discarding([page.leaving])
        #expect(await page.archive() == nil)
        #expect(await titles(local) == [])
        #expect(await service.articles["a"]?.archived == true)
        #expect(await local.putBack(discarded) == nil)
        #expect(await titles(local) == ["两份"])
    }

    /// The list of the service is older than the text that the person reads.
    @Test func theReaderTrashesTheTextThatItShows() async throws {
        await service.set { $0.articles["a"] = .init(title: "只在服务上", body: "正文") }
        let session = session(), local = try await connect(session), row = try await one(local, "只在服务上")
        await service.set { $0.rewrite("a", "改过") }
        let page = try #require(local.page(row.key))
        await page.open()
        #expect(await page.archive() == nil)
        #expect(await service.articles["a"]?.archived == true)
    }

    /// Marks are compared with the service, which reads the text for a moment.
    @Test func markingAnArticleDoesNotBringItHere() async throws {
        let session = session(), local = try await connect(session, syncs: true)
        await service.set { $0.articles["old"] = .init(title: "很早的一篇", body: "正文", updated: 1) }
        await local.refreshGuests()
        local.set(.read, true, of: try await one(local, "很早的一篇"))
        #expect(await until { await self.service.articles["old"]?.read == true })
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await session.library?.whole("old") == nil)
    }

    @Test func anAddressInTheTrashHidesOnlyWhatIsOlder() async throws {
        await service.set {
            $0.articles["b"] = .init(title: "同一个网页", body: "正文", link: "https://example.com/x")
            $0.articles["c"] = .init(title: "别人的网页", body: "正文", shared: true, owner: "friend", link: "https://example.com/y")
        }
        let session = session()
        for address in ["https://example.com/x", "https://example.com/y"] { try await session.library?.setArchived(try await collect(session, "网页", "摘录", address), true) }
        let local = try await connect(session)
        #expect(await titles(local) == ["别人的网页"])
        await service.set { [now] in $0.articles["b"]!.updated = now + 1000 }
        await local.refreshGuests()
        #expect(await titles(local) == ["别人的网页", "同一个网页"])
    }

    @Test func theTrashTakesWhatTheRowShows() async throws {
        await service.set { [now] in
            $0.articles["a"] = .init(title: "两份", body: "服务上的", link: "https://example.com/x", updated: now + 100, summary: "服务上的")
            $0.articles["b"] = .init(title: "只在服务上", body: "正文")
            $0.articles["c"] = .init(title: "别人的", body: "正文", shared: true, owner: "friend")
        }
        let session = session(), id = try await collect(session, "两份", "手机上的", "https://example.com/x"), own = try await collect(session, "只在手机上", "正文")
        let local = try await connect(session), all = await rows(local)
        #expect(all.filter(local.canArchive).map(\.title).sorted() == ["两份", "只在手机上", "只在服务上"].sorted())
        #expect(await local.archive(all.filter(local.canArchive)) == nil)
        #expect(await titles(local) == ["别人的"])
        #expect(try await session.library?.entry(id)?.archived == true)
        #expect(try await session.library?.entry(own)?.archived == true)
        let there = await service.articles
        #expect(there["a"]?.archived == true && there["b"]?.archived == true && there["c"]?.archived == false)
    }

    /// The trash takes both, and 「撤销」 brings both back.
    @Test func whatWasTrashedByMistakeComesBackOnBothSides() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "两份", body: "服务上的", link: "https://example.com/x", updated: now + 100, summary: "服务上的") }
        let session = session(), id = try await collect(session, "两份", "手机上的", "https://example.com/x")
        let local = try await connect(session), row = try await one(local, "两份"), discarded = local.discarding([row])
        #expect(await local.archive([row]) == nil)
        #expect(await titles(local) == [])
        #expect(await local.putBack(discarded) == nil)
        #expect(try await session.library?.entry(id)?.archived == false)
        #expect(await service.articles["a"]?.archived == false)
        #expect(await titles(local) == ["两份"])
    }

    @Test func undoingAfterTheEndOfTheConnectionSaysSo() async throws {
        await service.set { $0.articles["a"] = .init(title: "只在服务上", body: "正文") }
        let session = session(), local = try await connect(session), row = try await one(local, "只在服务上"), discarded = local.discarding([row])
        #expect(await local.archive([row]) == nil)
        await session.disconnect()
        #expect(await local.putBack(discarded) == "连接已经断开。")
        #expect(await titles(local) == [])
    }

    /// From the reader too, or the text of this phone would take the free place on the list.
    @Test func theReaderTrashesBothTexts() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "两份", body: "服务上的", link: "https://example.com/x", updated: now + 100, summary: "服务上的") }
        let session = session(), id = try await collect(session, "两份", "手机上的", "https://example.com/x")
        let local = try await connect(session), row = try await one(local, "两份"), page = try #require(local.page(row.key))
        await page.open()
        #expect(local.name(of: page) == row.key)
        #expect(await page.archive() == nil)
        #expect(try await session.library?.entry(id)?.archived == true)
        #expect(await service.articles["a"]?.archived == true)
        #expect(await titles(local) == [])
    }

    @Test func aTeaserIsNotTheWholeText() async throws {
        let whole = "第一段。" + String(repeating: "后面还有很多。", count: 60)
        await service.set { $0.articles["a"] = .init(title: "同一个网页", body: whole, link: "https://example.com/x", updated: 5, summary: whole.prefix(159) + "…") }
        let session = session(), id = try await collect(session, "同一个网页", "第一段。", "https://example.com/x")
        #expect(try await connect(session).versions(of: .init(kind: .doc, id: id)).count == 2)
    }

    @Test func aNoteThatNamesAPageIsNotThatPage() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "想法", body: "想法", category: "随手记", link: "https://example.com/x", updated: now + 100, summary: "想法") }
        let session = session()
        try await collect(session, "网页", "摘录", "https://example.com/x")
        #expect(await titles(try await connect(session)) == ["想法", "网页"].sorted())
    }

    @Test func aHitStandsAtTheRowOfTheLaterText() async throws {
        await service.set { [now] in $0.articles["a"] = .init(title: "同一个网页", body: "说到望远镜", link: "https://example.com/x", updated: now + 100, summary: "说到望远镜") }
        let session = session()
        try await collect(session, "同一个网页", "手机上的望远镜", "https://example.com/x")
        let local = try await connect(session), list = local.search(ShelfFilter(), on: "shelf")
        await list.reload(query: "望远镜")
        let row = try #require(list.items.first)
        #expect(list.items.count == 1 && row.away == .version && list.hits[row.key]?.excerpt.contains("望远镜") == true)
    }

    /// The friend takes it back, and an answer that comes later does not bring it here again.
    @Test func whatWasTakenBackLeavesAtOnce() async throws {
        await service.set {
            $0.articles["given"] = .init(title: "朋友的标题", body: "望远镜", shared: true, owner: "friend", link: "https://example.com/x")
            $0.articles["mine"] = .init(title: "自己的标题", body: "望远镜", link: "https://example.com/x")
        }
        let session = session(), local = try await connect(session), guests = try #require(local.guests)
        #expect(await titles(local) == ["自己的标题"])
        guests.forget(.init(kind: .doc, id: "given"))
        #expect(!guests.meld.groups.keys.contains { $0.id == "given" })
        _ = try await guests.search("望远镜")
        #expect(guests.row(.init(kind: .doc, id: "given").away) == nil)
        #expect(await titles(local, ShelfFilter(list: .shared)) == [])
    }

    @Test func workOnSeveralNamesOnlyArticlesOfThisPhone() async throws {
        await service.set { [now] in
            $0.articles["a"] = .init(title: "两份", body: "服务上的", link: "https://example.com/x", updated: now + 100, summary: "服务上的")
            $0.articles["b"] = .init(title: "只在服务上", body: "正文")
        }
        let session = session(), id = try await collect(session, "两份", "手机上的", "https://example.com/x")
        let local = try await connect(session)
        #expect(await rows(local).compactMap(local.localID) == [id])
    }

    @Test func articleReferencesNeverSearchAPairedService() async throws {
        await service.set { $0.articles["a"] = .init(title: "服务上的望远镜", body: "远端") }
        let session = session()
        try await collect(session, "本机文章", "提到望远镜")
        let local = try await connect(session)
        let remote = try #require(session.connection)
        #expect(ShelfList.articleReferences(in: remote) == nil)
        let picker = try #require(ShelfList.articleReferences(in: local))
        await service.forgetOperations()
        await picker.reload(query: "")
        #expect(picker.items.map(\.title) == ["本机文章"])
        await picker.reload(query: "望远镜")
        #expect(picker.items.map(\.title) == ["本机文章"])
        #expect(await !service.operations.contains("shelf"))
        await local.search(ShelfFilter(), on: "shelf").reload(query: "望远镜")
        #expect(await service.operations.contains("shelf"))
    }

    @Test func aSearchAlsoFindsTextsOfTheService() async throws {
        await service.set {
            $0.articles["a"] = .init(title: "标题", body: "说到望远镜")
            $0.articles["b"] = .init(title: "另一篇", body: "说到别的")
        }
        let session = session()
        try await collect(session, "手机上的", "也说到望远镜")
        let local = try await connect(session), list = local.search(ShelfFilter(), on: "shelf")
        await list.reload(query: "望远镜")
        #expect(Set(list.items.map(\.title)) == ["手机上的", "标题"] && !list.searching)
        // Another place keeps its own words.
        #expect(local.search(ShelfFilter(), on: "today").items.isEmpty && local.shelf.query.isEmpty)
        await service.set { $0.away = true }
        await list.reload(query: "望远镜")
        #expect(list.items.map(\.title) == ["手机上的"] && list.problem?.contains("Team") == true)
    }

    @Test func anArticleThatIsOpenedComesToThePhone() async throws {
        let session = session(), local = try await connect(session, syncs: true)
        await service.set { $0.articles["old"] = .init(title: "很早的一篇", body: "正文", updated: 1) }
        await local.refreshGuests()
        let row = try await one(local, "很早的一篇")
        #expect(row.away == .own)
        await service.forgetOperations()
        await local.page(row.key)?.open()
        #expect(await until { await self.rows(local).first?.away == nil })
        #expect(try await session.library?.whole("old")?.body == "正文")
        // Only this one, and not the whole list again.
        #expect(await !service.operations.contains("shelf"))
        // The page that is open stays the same one.
        #expect(!local.isGone(row) && local.page(row.key)?.document != nil)
    }

    @Test func reportsAndArticlesOfOthersNeverComeToThePhone() async throws {
        await service.set {
            $0.articles["report"] = .init(title: "服务的报告", body: "引文", category: "报告")
            $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, owner: "friend")
        }
        let session = session(), local = try await connect(session, syncs: true)
        for row in await rows(local) { await local.page(row.key)?.open() }
        await session.librarySync?.run(whole: true)
        #expect(await until { session.librarySync?.isWorking == false })
        #expect(try await session.library?.all().isEmpty == true)
    }

    @Test func picksAndTheLastArticleComeFromBothSides() async throws {
        await service.set { [now] in
            for one in 1...4 { $0.articles["g\(one)"] = .init(title: "分享 \(one)", body: "一\n\n二\n\n三", shared: true, owner: "friend", updated: now - one) }
        }
        let session = session(), local = try await connect(session)
        await local.pick()
        let first = try #require(local.picks)
        try #require(first.map(\.reason) == ["最近分享给你", "最近分享给你", "最近分享给你"])
        await local.pick(others: true)
        #expect(local.picks != first && local.picks?.isEmpty == false)
        let row = try #require(local.picks?.first).item, page = try #require(local.page(row.key))
        await page.open()
        page.place = 1
        await local.refreshResumed()
        #expect(local.picks?.isEmpty == false && local.picks?.contains { $0.item.key == row.key } == false)
        #expect(local.resumed?.item.key == row.key && local.progress(of: row).map { abs($0 - 2 / 3) < 0.01 } == true)
        await local.loadOpened()
        #expect(local.opened.map(\.key) == [row.key] && local.opened.first?.item?.title == row.title)
        await session.disconnect()
        #expect(local.picks?.isEmpty == true && local.resumed == nil)
    }

    /// Without a network the articles of this phone are there, and the others come once the service answers.
    @Test func aStartWithoutANetworkShowsTheOthersLater() async throws {
        await service.set { $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, owner: "friend") }
        let store = MemoryStore(), first = session(store)
        try await collect(first, "手机上的", "正文")
        try await connect(first, remember: true)
        await service.set { $0.away = true }
        let second = session(store)
        second.restore()
        #expect(await until { !second.restoring && second.local != nil })
        let local = try #require(second.current)
        #expect(await titles(local) == ["手机上的"])
        await service.set { $0.away = false }
        second.reconnect()
        await local.refreshGuests()
        #expect(await until { local.guests?.last != nil })
        #expect(await titles(local) == ["别人的", "手机上的"].sorted())
    }
}

/// 「推荐」 without any model.
@Suite struct PicksTests {
    private func article(_ id: String, _ source: String, _ updated: Int, _ change: (inout LocalLibrary.State) -> Void = { _ in }) -> Picks.Article {
        var state = LocalLibrary.State()
        change(&state)
        return .init(id: id, category: "信息", source: source, updated: updated, isReady: true, state: state)
    }

    @Test func whatThePersonLikedComesFirstAndOneFromElsewhere() {
        let old = Date(timeIntervalSince1970: 100), new = Date(timeIntervalSince1970: 200)
        let chosen = Picks([
            article("l1", "常读", 5) { ($0.read, $0.opened) = (true, new) }, article("l2", "常读", 4), article("l3", "常读", 9),
            article("s1", "加星", 3) { ($0.read, $0.starred, $0.opened) = (true, true, new) }, article("s2", "加星", 1),
            article("o1", "少读", 2) { ($0.read, $0.opened) = (true, old) }, article("o2", "少读", 1), article("n", "没读过", 1),
        ]).choose()
        #expect(chosen.map(\.id) == ["s2", "o2", "n"] || chosen.map(\.id) == ["s2", "l3", "n"])
        #expect(chosen.map(\.reason).first == "给这个来源加过星标" && chosen.last?.reason == "还没有读过这个来源")
    }

    @Test func fewArticlesAreShownByTime() {
        #expect(Picks([article("a", "一", 1), article("b", "一", 2)]).choose().map(\.id) == ["b", "a"])
        #expect(Picks([]).choose().isEmpty)
    }
}
