import Foundation
import os
import SparkCore
import Testing
@testable import SparkMobile

/// The phone without any service.
@MainActor @Suite final class LocalLibraryTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-local-" + UUID().uuidString)
    private var pages = [String: Result<(title: String, text: String), any Error>]()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private var inbox: Inbox { Inbox(folder: InboxFolder(root.appending(path: "Inbox"))) }

    private func session(_ service: FakeService = FakeService(), store: any DeviceStore = MemoryStore(),
                         loadFeed: Subscriptions.Load? = nil) -> MobileSession {
        let session = MobileSession(store: store, notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { [weak self] in
                                        guard let page = self?.pages[$0.absoluteString] else { throw URLError(.notConnectedToInternet) }
                                        let (title, text) = try page.get()
                                        return .init(title: title, text: text)
                                    }, loadFeed: loadFeed, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        return session
    }

    private func opened(_ session: MobileSession) async throws -> Connection {
        session.showLibrary()
        let library = try #require(session.current)
        await library.shelf.reload()
        return library
    }

    @Test func renamingPreservesShelfDateAndStillChangesRevision() async throws {
        let session = session(), connection = try await opened(session)
        let store = try #require(session.library)
        var entry = LocalLibrary.Entry(id: "rename", title: "原题", rev: 1, created: 100, updated: 200, category: "剪藏", source: "测试")
        entry.published = 80
        try await store.make(entry, "原文")
        let editor = connection.editor(entry.id)
        await editor.open()
        editor.title = "新题"
        await editor.save()
        let renamed = try #require(try await store.entry(entry.id))
        #expect(renamed.title == "新题" && renamed.rev == 2)
        #expect(renamed.created == 100 && renamed.updated == 200 && renamed.published == 80)
        editor.body = "修改正文"
        await editor.save()
        let changed = try #require(try await store.entry(entry.id))
        #expect(changed.rev == 3 && changed.updated > 200 && changed.created == 100)
    }

    @Test func notesAreKeptFoundAndReadWithoutAService() async throws {
        let session = session(), inbox = inbox, library = try await opened(session)
        #expect(library.isLocal && library.shelf.loaded && library.shelf.items.isEmpty)
        let id = try #require(inbox.store(title: "想法", text: "# 标题\n\n关于海边书房的想法。", files: [("图.png", Data("一".utf8))]))
        #expect(await session.collect(id, from: inbox))
        #expect(inbox.items.isEmpty)
        await library.shelf.reload(query: "海边")
        let item = try #require(library.shelf.items.first)
        #expect(item.title == "想法" && item.category == "随手记" && item.summary == "关于海边书房的想法。")
        let page = library.page(item)
        await page.open()
        #expect(page.document?.body.contains("海边书房") == true && page.canEdit && page.problem == nil)
        await page.loadFiles()
        #expect(page.files["图.png"] == Data("一".utf8))
        await library.shelf.reload(query: "没有这些字")
        #expect(library.shelf.items.isEmpty && library.shelf.problem == nil)
        #expect(session.connection == nil)
    }

    @Test func threeArticlesLeftInTheMiddleAreOffered() async throws {
        let session = session(), inbox = inbox, library = try await opened(session)
        for title in ["甲", "乙", "丙", "丁", "戊"] {
            let id = try #require(inbox.store(title: title, text: "一\n\n二\n\n三"))
            #expect(await session.collect(id, from: inbox))
        }
        await library.shelf.reload()
        for title in ["甲", "乙", "丙", "丁"] {
            let page = library.page(try #require(library.shelf.items.first { $0.title == title }))
            await page.open()
            page.place = 1
            // Each was left a moment after the one before.
            try await Task.sleep(for: .milliseconds(20))
        }
        await library.refreshResumed()
        #expect(library.begun.map(\.item.title) == ["丁", "丙", "乙"] && library.resumed == library.begun.first)
        // None of them is recommended as well.
        await library.pick(others: true)
        #expect(library.picks?.contains { ["丁", "丙", "乙"].contains($0.item.title) } == false)
        library.page(try #require(library.begun.first).item).set(.read, true)
        await library.refreshResumed()
        #expect(library.begun.map(\.item.title) == ["丙", "乙", "甲"])
    }

    @Test func theNotesOfEveryArticleAreGathered() async throws {
        let session = session(), inbox = inbox, library = try await opened(session)
        for (title, text) in [("甲", "第一段文字\n\n第二段文字"), ("乙", "另一篇的文字"), ("丙", "什么也没有记")] {
            let id = try #require(inbox.store(title: title, text: text))
            #expect(await session.collect(id, from: inbox))
        }
        await library.shelf.reload()
        func page(_ title: String) async throws -> ReaderPage {
            let page = library.page(try #require(library.shelf.items.first { $0.title == title }))
            await page.open()
            return page
        }
        let first = try await page("甲"), second = try await page("乙")
        first.setReflection("读完的话")
        let mark = try #require(second.highlight(0..<3, at: [second.current[0].id]))
        second.setNote(mark, "想法")
        let all = try #require(await library.articleNotes())
        // The one with a highlight stands first, the one without any note not at all.
        #expect(all.map(\.title) == ["乙", "甲"] && all.map(\.remarks) == [1, 0] && all[1].reflection == "读完的话" && all[1].quotes.isEmpty)
        #expect(all.saying()?.mark == mark)
        #expect(all.lastSaid?.mark == mark)
        // One go over two paragraphs is one passage, with the note from its end.
        let parts = first.highlight([.init(path: [first.current[0].id], range: 0..<5), .init(path: [first.current[1].id], range: 0..<5)], in: first.section)
        #expect(parts.count == 2)
        first.setNote(parts[1], "跨段的批注")
        let both = library.notes(try #require(library.shelf.items.first { $0.title == "甲" }))
        #expect(both.quotes.map(\.words) == ["第一段文字\n第二段文字"] && both.quotes[0].note == "跨段的批注" && both.remarks == 1)
        // Two copies under two names of an article with different notes: both notes stay.
        let one = ReadingRecord(highlights: second.record.highlights)
        var other = one
        other.highlights[0].note = "另一处写的"
        let merged = ArticleNotes(second.item.key, "乙", [(second.item.key, one), (first.item.key, other)])
        #expect(merged.quotes.map(\.note) == ["想法\n\n另一处写的"])
    }

    @Test func talksOfSparkOneShowWhatTheySayInTheLists() async throws {
        let facts = "发表于：2026-01-02\n\n原网页：https://example.com/v\n\n- 时长：约 0:00\n- 播出时间：2026-01-02\n- 说明：本文由 AI 整理\n\n"
        #expect(LocalLibrary.excerpt(facts + "## 议题小结\n\n**一句话。**\n\n- 背景：别的\n\n## 整理稿\n\n正文") == "一句话。")
        #expect(LocalLibrary.excerpt(facts + "## 议题小结\n\n## 整理稿\n\n正文") == "正文")
        #expect(LocalLibrary.excerpt(facts + "## 整理稿\n\n**某人**：开场。") == "某人：开场。")
        #expect(LocalLibrary.excerpt("<!-- made-by-a-program\nkey: 1\n-->\n合成正文。") == "合成正文。")
        #expect(LocalLibrary.excerpt("<!-- spark-guide -->\n# 甲\n\n> 由 summit2md 生成于 2026-01-02\n\n共 9 个视频\n\n## 大会总结\n\n### 大会概览\n\n概览。") == "概览。")
        #expect(LocalLibrary.excerpt("> 由 summit2md 从「甲」提取生成于 2026-01-02，涵盖 2 个期数\n\n### 主题综述\n\n综述。") == "综述。")
        #expect(LocalLibrary.excerpt("<!-- spark-recording-guide -->\n# 导读\n\n共 4 个议题。\n\n<!-- spark-topic-materials -->") == "共 4 个议题。")
        #expect(LocalLibrary.excerpt("- 说明：自己写的\n\n## 一\n\n二") == "说明：自己写的 二")

        let session = session(), inbox = inbox
        _ = try await opened(session)
        let store = try #require(session.library), id = try #require(inbox.store(title: "演讲", text: facts + "## 议题小结\n\n**一句话。**"))
        #expect(await session.collect(id, from: inbox))
        let name = id.uuidString.lowercased()
        var entry = try #require(try await store.entry(name))
        (entry.origin, entry.summary) = (PhoneCopy.origin, "时长：约 0:00 播出时间：2026-01-02")
        try await store.save(entry)
        try await store.mendSummaries()
        let mended = try await store.entry(name)
        #expect(mended?.summary == "一句话。" && mended?.rev == entry.rev && mended?.updated == entry.updated)

        // A list that a cable brought beside the articles.
        let list = store.root.appending(path: PhoneCopy.Place.file)
        try JSONEncoder().encode([name: PhoneCopy.Place(source: "大会", track: "冷却", number: 12), "mac-none": .init(source: "别的")]).write(to: list)
        try await store.takePlaces()
        let placed = try await store.entry(name)
        #expect((placed?.source, placed?.track, placed?.number, placed?.role) == ("大会", "冷却", 12, nil) && placed?.summary == "一句话。" && placed?.rev == entry.rev)
        #expect(!FileManager.default.fileExists(atPath: list.path))
    }

    /// Larger than what an answer of a service may hold.
    @Test func aLargePaperOpensFromTheLibrary() async throws {
        let session = session(), inbox = inbox, library = try await opened(session), store = try #require(session.library)
        let id = try #require(inbox.store(title: "论文", text: "正文")).uuidString.lowercased(), paper = Data(count: 50 * 1024 * 1024)
        #expect(await session.collect(try #require(UUID(uuidString: id)), from: inbox))
        var entry = try #require(try await store.entry(id))
        entry.files = try await store.add([("大.pdf", paper)], to: id)
        entry.category = Paper.category
        try await store.save(entry)
        let page = library.page(kind: .doc, id: id, title: "", updated: 0)
        await page.open()
        await page.loadFiles()
        #expect(page.pictures == .ready && page.files["大.pdf"] == paper && page.paper == "大.pdf")
        #expect(try await library.client.content(id).body == "正文")
    }

    @Test func aRestartOpensTheLibraryAgain() async throws {
        let first = session(), inbox = inbox, library = try await opened(first)
        let id = try #require(inbox.store(title: "一", text: "正文"))
        #expect(await first.collect(id, from: inbox))
        library.page(kind: .doc, id: id.uuidString.lowercased(), title: "", updated: 0).set(.starred, true)
        first.saveNotes()

        let second = session()
        second.restore()
        let again = try #require(second.current)
        await again.shelf.reload()
        #expect(again.isLocal && again.shelf.items.map(\.title) == ["一"] && again.shelf.items.first?.starred == true)
        second.showService()
        let third = session()
        third.restore()
        #expect(third.current == nil)
    }

    @Test func theTextOfAPageArrivesLater() async throws {
        let session = session(), inbox = inbox, library = try await opened(session), address = "https://example.org/story"
        let id = try #require(inbox.store(title: "example.org", address: "http://example.org/story", remark: "给自己的话"))
        #expect(await session.collect(id, from: inbox))
        let clipper = try #require(library.clipper), key = ShelfItem.Key(kind: .doc, id: id.uuidString.lowercased())
        #expect(await until { clipper.states[key.id] == .waiting })
        let page = library.page(kind: .doc, id: key.id, title: "", updated: 0)
        await page.open()
        #expect(page.document?.body.contains(LocalLibrary.placeholder) == true)

        pages[address] = .success(("原题", "第一段。\n\n第二段。"))
        await clipper.run()
        #expect(clipper.states[key.id] == nil)
        #expect(page.document?.title == "原题" && page.document?.rev == 2)
        #expect(page.document?.body == "给自己的话\n\n原网页：http://example.org/story\n\n第一段。\n\n第二段。")
        #expect(page.original?.absoluteString == "http://example.org/story")
    }

    @Test func aPageThatRefusesSaysWhyAndMayBeAskedAgain() async throws {
        struct Refusal: Error {}
        let session = session(), inbox = inbox, library = try await opened(session), clipper = try #require(library.clipper)
        pages["https://example.org/a"] = .failure(Refusal())
        let id = try #require(inbox.store(title: "我的标题", address: "https://example.org/a")), name = id.uuidString.lowercased()
        #expect(await session.collect(id, from: inbox))
        #expect(await until { if case .failed = clipper.states[name] { true } else { false } })
        pages["https://example.org/a"] = .success(("原题", "正文。"))
        await clipper.run()
        // It is not asked for again by itself.
        #expect(clipper.states[name] != nil)
        await clipper.retry(name)
        #expect(await until { clipper.states[name] == nil })
        await library.shelf.reload()
        #expect(library.shelf.items.first?.title == "我的标题" && library.shelf.items.first?.rev == 2)
    }

    @Test func aShortInjectedPageDoesNotAskTheFeedLoader() async throws {
        let session = session(loadFeed: { _ in
            Issue.record("Injected article must not trigger a paper request")
            throw URLError(.unsupportedURL)
        })
        let library = try await opened(session), inbox = inbox, address = "https://example.org/short"
        let id = try #require(inbox.store(title: "example.org", address: address))
        #expect(await session.collect(id, from: inbox))
        let page = library.page(kind: .doc, id: id.uuidString.lowercased(), title: "", updated: 0)
        let clipper = try #require(library.clipper)
        #expect(await until { clipper.states[id.uuidString.lowercased()] == .waiting })
        await page.open()
        pages[address] = .success(("短篇", "短正文。"))
        await clipper.run()
        #expect(page.document?.body.contains("短正文。") == true)
        let saved = try await session.library?.whole(id.uuidString.lowercased())
        #expect(saved?.body.contains("短正文。") == true)
    }

    /// Such as a file that uses up the memory.
    @Test func aPageThatEndsSparkTwiceIsLeftAlone() async throws {
        let place = root.appending(path: "Ended"), earlier = LocalLibrary(place)
        try await earlier.collect(InboxItem(title: "a", address: "https://example.org/a"), files: [])
        let name = try #require(try await earlier.waiting().first?.id)
        #expect(await earlier.begin(name))
        #expect(await earlier.begin(name))
        // It ended in the middle of both, and the next start knows.
        let asked = OSAllocatedUnfairLock(initialState: 0), library = LocalLibrary(place)
        let clipper = Clipper(library: library, read: { _ in asked.withLock { $0 += 1 }; throw URLError(.notConnectedToInternet) }, load: { _ in throw URLError(.badURL) })
        await clipper.run()
        #expect(clipper.states[name] == .failed("读取这一篇时 Spark 两次意外关闭，先不再试。") && asked.withLock { $0 } == 0)
        // The person may still ask for it, and what ends in order counts nothing.
        for _ in 0..<4 { await clipper.retry(name) }
        #expect(asked.withLock { $0 } == 4 && clipper.states[name] == .waiting)
    }

    /// The system ends apps that nobody looks at.
    @Test func whatEndsInTheBackgroundIsNotCounted() async throws {
        let place = root.appending(path: "Away"), library = LocalLibrary(place), file = place.appending(path: "reading.json")
        try await library.collect(InboxItem(title: "a", address: "https://example.org/a"), files: [])
        let gate = AsyncStream<Void>.makeStream(), begun = OSAllocatedUnfairLock(initialState: false)
        let clipper = Clipper(library: library, read: { _ in
            begun.withLock { $0 = true }
            for await _ in gate.stream { break }
            throw URLError(.notConnectedToInternet)
        }, load: { _ in throw URLError(.badURL) })
        func count() -> Int { ((try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))) ?? [:]).values.reduce(0, +) }
        let work = Task { await clipper.run() }
        #expect(await until { begun.withLock { $0 } })
        #expect(count() == 1)
        await clipper.leave()
        #expect(count() == 0)
        await clipper.comeBack()
        #expect(count() == 1)
        gate.continuation.yield()
        await work.value
        #expect(count() == 0)
    }

    @Test func listsAndCountsFollowTheChoicesOfThisPhone() async throws {
        let session = session(), inbox = inbox, library = try await opened(session)
        for name in ["一", "二"] { #expect(await session.collect(try #require(inbox.store(title: name, text: name)), from: inbox)) }
        await library.shelf.reload()
        let page = library.page(try #require(library.shelf.items.first { $0.title == "一" }))
        await page.open()
        page.set(.starred, true)
        let starred = library.list(ShelfFilter(list: .starred))
        await starred.reload()
        await library.facets.load()
        #expect(starred.items.map(\.title) == ["一"])
        #expect(library.count(.starred, service: try #require(library.facets.value?.lists).starred) == 1)
        page.set(.starred, false)
        #expect(page.state.starred == false)
        await library.loadLocal(.starred)
        #expect(starred.items.isEmpty)
    }

    @Test func editingAndTheTrashWorkAsOnAService() async throws {
        let session = session(), inbox = inbox, library = try await opened(session)
        let id = try #require(inbox.store(title: "一", text: "旧文")), name = id.uuidString.lowercased()
        #expect(await session.collect(id, from: inbox))
        let editor = library.editor(name)
        await editor.open()
        #expect(editor.ready && editor.plan == .directSave)
        editor.body = "新文"
        await editor.save()
        #expect(editor.saved != nil && editor.problem == nil)
        let page = library.page(kind: .doc, id: name, title: "", updated: 0)
        await page.open()
        #expect(page.document?.body == "新文" && page.document?.rev == 2)
        page.setReflection("留着")

        #expect(await page.archive() == nil)
        await library.shelf.reload()
        await library.loadTrash()
        let gone = try #require(library.trash.value?.first)
        #expect(library.shelf.items.isEmpty && gone.id == name)
        #expect(await library.setArchived(false, id: name, rev: gone.rev) == nil)
        await library.shelf.reload()
        #expect(library.shelf.items.map(\.id) == [name] && library.store.record(.init(kind: .doc, id: name)).reflection == "留着")

        #expect(await library.setArchived(true, id: name, rev: gone.rev) == nil)
        #expect(await library.deleteForever(name) == nil)
        #expect(try await session.librarySize()?.count == 0)
        #expect(library.store.record(.init(kind: .doc, id: name)) == ReadingRecord())
    }

    /// Spark was ended after the article was stored and before the item left the inbox. Then the person wrote on.
    @Test func whatWasWrittenAfterwardsIsNotDropped() async throws {
        let session = session(), inbox = inbox, library = try await opened(session)
        let id = try #require(inbox.store(title: "一", text: "旧文"))
        try await session.library?.collect(try #require(inbox.items.first), files: [])
        #expect(await session.collect(id, from: inbox) && inbox.items.isEmpty)
        #expect(try await session.librarySize()?.count == 1)

        let next = try #require(inbox.store(title: "二", text: "旧文"))
        try await session.library?.collect(try #require(inbox.items.first), files: [])
        inbox.edit(next) { $0.text = "旧文，又写了一段" }
        #expect(await session.collect(next, from: inbox))
        await library.shelf.reload()
        #expect(library.shelf.items.count == 3)
        let texts = try await library.shelf.items.asyncBodies(library)
        #expect(texts.contains("旧文，又写了一段"))
    }

    @Test func theAddressInASharedTextIsFound() {
        #expect(LinkText.only(in: "一篇好文 https://example.com/a?b=1，复制后打开看看")! == ("https://example.com/a?b=1", "一篇好文 ，复制后打开看看"))
        #expect(LinkText.only(in: "（见 https://example.com/a_(b)）")?.address == "https://example.com/a_(b)")
        #expect(LinkText.only(in: "https://example.com/a")?.rest == "")
        #expect(LinkText.only(in: "两个 https://example.com/a 和 https://example.com/b") == nil)
        #expect(LinkText.only(in: "说到 example.com 这个网站") == nil)
        #expect(LinkText.only(in: String(repeating: "自己写的一段话，", count: 40) + "https://example.com/a") == nil)
        #expect(LinkText.identity("http://Example.com/a?utm_source=x&id=2#top") == LinkText.identity("https://example.com/a?id=2"))
        #expect(LinkText.identity("https://example.com/#/a") != LinkText.identity("https://example.com/#/b"))
        #expect(LinkText.identity("https://youtu.be/abcdefghijk?si=x") == LinkText.identity("https://www.youtube.com/watch?v=abcdefghijk"))
    }

    @Test func aPageThatIsThereAlreadyIsNamed() async throws {
        let library = LocalLibrary(root)
        try await library.collect(InboxItem(title: "甲", address: "https://example.com/a"), files: [])
        #expect(try await library.title(from: "http://example.com/a?utm_medium=y") == "甲")
        #expect(try await library.title(from: "https://example.com/b") == nil)
    }

    /// A text that was on its way here must not take an article out of the trash.
    @Test func anArticleThatWentIntoTheTrashMeanwhileIsNotReplaced() async throws {
        let library = LocalLibrary(root)
        try await library.collect(InboxItem(title: "甲", text: "旧"), files: [])
        let entry = try #require(try await library.all().first)
        let new = LocalLibrary.Brought(title: "甲", body: "新", category: "", source: "", updated: nil, link: nil, files: [], origin: nil)
        try await library.setArchived(entry.id, true)
        let now = try #require(try await library.entry(entry.id))
        #expect(try await library.bring(new, as: entry.id, over: now.rev, if: false) == nil)
        #expect(try await library.whole(entry.id)?.body == "旧")
        #expect(try await library.entry(entry.id)?.archived == true)
    }

    @Test func whatIsSharedForLaterIsOnThatList() async throws {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) })
        let folder = InboxFolder(root.appending(path: "Inbox"))
        session.showLibrary()
        let first = try folder.add(title: "甲", text: "一", later: true), second = try folder.add(title: "乙", text: "二"), inbox = Inbox(folder: folder)
        #expect(await session.collect(first.id, from: inbox))
        #expect(await session.collect(second.id, from: inbox))
        let store = try #require(session.local).store
        #expect(store.record(.init(kind: .doc, id: first.id.uuidString.lowercased())).later?.value == true)
        #expect(store.record(.init(kind: .doc, id: second.id.uuidString.lowercased())).later == nil)
    }

    @Test func boldLinesAreHeadings() {
        #expect(ReaderPage.subheading("**为什么要留白。**") == "为什么要留白")
        #expect(ReaderPage.subheading("**主持人：**") == nil && ReaderPage.subheading("**粗** 后面还有") == nil)
    }

    @Test func aChangedItemThatComesAgainStaysOneArticle() async throws {
        let library = LocalLibrary(root)
        var item = InboxItem(title: "一", text: "一")
        try await library.collect(item, files: [])
        item.text = "二"
        try await library.collect(item, files: [])
        try await library.collect(item, files: [])
        #expect(try await library.all().count == 2)
    }

    @Test func twoRoundsTakeAnItemOnce() async throws {
        let session = session(), inbox = inbox, library = try await opened(session)
        let id = try #require(inbox.store(title: "一", text: "一"))
        async let one = session.collect(id, from: inbox)
        async let two = session.collect(id, from: inbox)
        let done = await [one, two]
        #expect(done.contains(true) && inbox.problem == nil && inbox.items.isEmpty)
        await library.shelf.reload()
        #expect(library.shelf.items.count == 1)
    }

    @Test func aLongShelfComesInPages() async throws {
        let library = LocalLibrary(root.appending(path: "Local"))
        for index in 0..<105 { try await library.collect(InboxItem(title: "\(index)", text: "正文"), files: []) }
        let shelf = try await opened(session()).shelf
        #expect(shelf.items.count == 100 && shelf.hasMore)
        await shelf.loadMore()
        #expect(Set(shelf.items.map(\.id)).count == 105 && !shelf.hasMore)
        // Something new arrives while the person is further down.
        await shelf.reload()
        #expect(shelf.items.count == 105)
        async let more: Void = shelf.loadMore()
        async let again: Void = shelf.reload()
        _ = await (more, again)
        #expect(Set(shelf.items.map(\.id)).count == 105)
    }

    /// Only what lies on the service leaves with the access to it.
    @Test func losingAServiceTouchesNothingOfTheLibrary() async throws {
        let service = FakeService(), session = session(service), inbox = inbox, library = try await opened(session)
        let id = try #require(inbox.store(title: "一", text: "自己的正文")), key = ShelfItem.Key(kind: .doc, id: id.uuidString.lowercased())
        #expect(await session.collect(id, from: inbox))
        let page = library.page(kind: .doc, id: key.id, title: "", updated: 0)
        await page.open()
        #expect(page.highlight(0..<2, at: try #require(Passage.all(in: page.current).first).path) != nil)

        await service.set { $0.state = "allowed" }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: true)
        #expect(await until { session.connection != nil })
        // What the service has stands among the articles of this phone.
        #expect(session.current === library && library.guests != nil)
        await session.disconnect()
        #expect(session.connection == nil && session.current === library)
        #expect(library.store.record(key).highlights.first?.quote == "自己")
        await library.shelf.reload()
        #expect(library.shelf.items.map(\.key) == [key])
    }

    @Test func whatIsSharedGoesInByItselfOnlyWithoutAService() async throws {
        let service = FakeService(), session = session(service), inbox = inbox
        _ = inbox.store(title: "一", text: "一")
        await session.collectAll(from: inbox)
        #expect(inbox.waiting == 1)
        _ = try await opened(session)
        await session.collectAll(from: inbox)
        #expect(inbox.waiting == 1 && inbox.folder?.goesToLibrary == true)
        _ = inbox.store(title: "一乙", text: "一乙")
        await session.collectAll(from: inbox)
        #expect(inbox.items.map(\.title) == ["一"])

        await service.set { $0.state = "allowed" }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { session.connection != nil })
        session.showLibrary()
        // As the screens do whenever the connection changes.
        await session.collectAll(from: inbox)
        _ = inbox.store(title: "二", text: "二")
        await session.collectAll(from: inbox)
        #expect(inbox.waiting == 2 && inbox.folder?.goesToLibrary == false)
        // What waited for the service still asks when that one is gone.
        await session.disconnect()
        await session.collectAll(from: inbox)
        #expect(inbox.waiting == 2 && inbox.folder?.goesToLibrary == true)
    }

    @Test func aBrokenEntryStaysAndHidesNothingElse() async throws {
        let library = LocalLibrary(root.appending(path: "Local")), good = InboxItem(title: "好", text: "好"), bad = InboxItem(title: "坏", text: "坏")
        for item in [good, bad] { try await library.collect(item, files: []) }
        let file = root.appending(path: "Local/Documents/\(bad.id.uuidString.lowercased())/entry.json")
        try Data("{".utf8).write(to: file)
        let shelf = try await opened(session()).shelf
        #expect(shelf.items.map(\.title) == ["好"])
        #expect(FileManager.default.fileExists(atPath: file.path))
        // The same request must not write over it either.
        await #expect(throws: LocalLibrary.Problem.disk) { try await LocalLibrary(self.root.appending(path: "Local")).collect(bad, files: []) }
    }
}

private extension [ShelfItem] {
    @MainActor func asyncBodies(_ connection: Connection) async throws -> [String] {
        var all = [String]()
        for item in self { all.append(try await connection.client.content(item.id).body ?? "") }
        return all
    }
}
