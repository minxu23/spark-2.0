import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// What a phone keeps for itself: places, highlights, notes and choices.
@MainActor @Suite final class NotesTests {
    private var held = [MobileSession]()
    private let folder = FileManager.default.temporaryDirectory.appending(path: "spark-notes-" + UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func connection(_ service: FakeService) async throws -> Connection {
        let session = MobileSession(store: MemoryStore(), notes: folder, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        await service.set { $0.state = "allowed" }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        _ = await until { session.connection != nil }
        return try #require(session.connection)
    }

    private nonisolated static func document(_ id: String, rev: Int = 1, body: String, owner: String = "owner", section: String = "body",
                                             paragraph: Int = 0, version: Int = 0) -> [String: Any] {
        ["kind": "doc", "id": id, "title": "标题 " + id, "rev": rev, "updated": 9, "body": body, "summary": "", "section": section,
         "paragraph": paragraph, "marks": [], "version": version, "owner": owner, "shared": false]
    }

    private var stored: String {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    @Test func placeAndNotesSurviveARestartAndAnEdit() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段\n\n第二段很长\n\n第三段") }
        let first = try await connection(service)
        let page = first.page(.sample("a"))
        await page.open()
        page.place = 2
        let id = try #require(page.highlight(3..<5, at: [1]))
        #expect(page.highlight(3..<5, at: [1]) == id)
        page.setNote(id, "想法")
        page.setReflection("读后感")
        first.store.flush()

        await service.set { $0.documents["a"] = Self.document("a", rev: 2, body: "新加的\n\n第一段\n\n第二段很长\n\n第三段") }
        let again = try await connection(service).page(.sample("a"))
        await again.open()
        #expect(again.place == 3)
        #expect(again.record.highlights.map(\.note) == ["想法"] && again.record.reflection == "读后感")
        #expect(again.spots[id] == Spot(path: [2], range: 3..<5, quote: "很长"))
        #expect(again.highlights(at: [2]).count == 1 && again.highlights(at: [1]).isEmpty)
        #expect(await service.operations.allSatisfy { ["redeem", "pair_status", "capabilities", "reader", "pair_leave"].contains($0) })
    }

    @Test func wordsOfSeveralParagraphsReadAsOne() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "First words here\n\n> 第一段译文\n\nSecond words here\n\n> 第二段译文\n\nThird words here\n\n> 第三段译文\n\n## 题\n\n第四段\n\n> 别人的话\n\n第五段") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        let blocks = page.current.map(\.id), parts = [RunMap.Part(path: [blocks[0]], range: 6..<16), .init(path: [blocks[2]], range: 0..<17), .init(path: [blocks[4]], range: 0..<5)]
        let ids = page.highlight(parts)
        // Each paragraph has its own, so other devices need to know nothing new. A translation between them does not part them.
        #expect(ids.count == 3 && page.record.highlights.map(\.paragraph) == [0, 2, 4] && page.highlight(parts) == ids)
        #expect(page.marked.map(\.ids) == [ids] && page.marked[0].quote == "words here\nSecond words here\nThird" && page.marked[0].last.id == ids[2])
        page.setNote(ids[2], "想法")
        #expect(page.marked.count == 1 && page.marked[0].note == "想法" && page.notesText.contains("> words here\n> Second words here\n> Third\n\n想法"))

        // One that ends before the end of its paragraph, or stands behind a heading, is another one.
        let other = try #require(page.highlight(0..<3, at: [blocks[7]]))
        #expect(page.marked.map(\.ids) == [ids, [other]])
        // A note ends what was marked in one go.
        page.setNote(ids[0], "先前的")
        #expect(page.marked.map(\.ids) == [[ids[0]], [ids[1], ids[2]], [other]])
        page.setNote(ids[0], "")
        // A quote that is no translation parts them.
        let last = try #require(page.highlight(0..<3, at: [blocks[9]]))
        #expect(page.marked.map(\.ids) == [ids, [other], [last]])
        page.removeHighlight(last)

        let old = page.removeHighlights(ids)
        #expect(old.count == 3 && page.record.highlights.map(\.id) == [other])
        for highlight in old { page.putBack(highlight) }
        #expect(page.marked.map(\.ids) == [ids, [other]] && page.marked[0].note == "想法")
        #expect(page.highlight([]).isEmpty && page.highlight([RunMap.Part(path: [99], range: 0..<1)]).isEmpty)
    }

    @Test func onlyWhatOneSelectionReachesReadsAsOne() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段文字\n\n第二段文字\n\n\u{200B}\n\n第三段文字\n\n## 标题\n\n| 甲 | 乙 |\n| - | - |\n| 丙 | 丁 |") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        func whole(_ words: String) throws -> RunMap.Part {
            let passage = try #require(Passage.all(in: page.current).first { ArticleText.plain($0.source) == words }, "\(words) \(Passage.all(in: page.current).map(\.source))")
            return .init(path: passage.path, range: 0..<words.unicodeScalars.count)
        }
        // An older one inside, and a paragraph that holds no words, do not part them.
        let middle = try whole("第二段文字"), old = try #require(page.highlight(2..<3, at: middle.path))
        let ids = page.highlight([try whole("第一段文字"), middle, try whole("第三段文字")])
        #expect(ids.count == 3 && Set(page.marked.map(\.ids)) == [ids, [old]])
        // Nobody can select from a heading into a table, or from one of its cells into the next.
        let others = try ["标题", "丙", "丁"].map { try #require(page.highlight([try whole($0)]).first) }
        #expect(Set(page.marked.map(\.ids)) == Set([ids, [old]] + others.map { [$0] }))
    }

    /// What was marked in one go over two paragraphs stays one passage when its note is written from 「读书笔记」.
    @Test func aNoteFromTheListKeepsAPassageTogether() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段文字\n\n第二段文字") }
        let connection = try await connection(service)
        let page = connection.page(.sample("a"))
        await page.open()
        let blocks = page.current
        let ids = page.highlight([RunMap.Part(path: [blocks[0].id], range: 0..<5), .init(path: [blocks[1].id], range: 0..<5)])
        for words in ["想法", "改过的想法"] {
            let quote = try #require(connection.notes(.sample("a")).quotes.first)
            page.setNote(quote.noted, words)
            let after = connection.notes(.sample("a")).quotes
            #expect(after.map(\.words) == ["第一段文字\n第二段文字"] && after.map(\.note) == [words])
            #expect(after.first?.mark == ids.first && after.first?.noted == ids.last && page.marked.map(\.ids) == [ids])
        }
    }

    @Test func theNotesOfAnArticleAreReadWithoutIt() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段文字\n\n第二段文字") }
        let connection = try await connection(service)
        let page = connection.page(.sample("a"))
        await page.open()
        let blocks = page.current
        let second = try #require(page.highlight(0..<3, at: [blocks[1].id])), first = try #require(page.highlight(0..<2, at: [blocks[0].id]))
        page.setNote(first, "想法")
        page.setReflection("> 引文\n批注 **原样**")
        let notes = connection.notes(.sample("a"))
        #expect(notes.reflection == "> 引文\n批注 **原样**")
        #expect(notes.quotes.map(\.mark) == [first, second] && notes.quotes[0].note == "想法")
        #expect(notes.remarks == 1 && notes.latest != nil)
        // Only a highlight with a note can stand at the top, also when it was the one shown last.
        #expect([notes].saying()?.mark == first && [notes].saying(after: first)?.mark == first)
        page.setNote(second, "又一个想法")
        // Marked before the other one, and written about after it.
        #expect([connection.notes(.sample("a"))].lastSaid?.mark == second)
        #expect([connection.notes(.sample("a"))].saying(after: first)?.mark == second)
    }

    /// The sheet of a new one opens before its note is written.
    @Test func aNewOneDoesNotTakeInWhatWasMarkedBehindIt() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段文字\n\n第二段文字") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        let paths = Passage.all(in: page.current).map(\.path), old = try #require(page.highlight(0..<3, at: paths[1]))
        page.setNote(old, "先前的")
        let new = try #require(page.highlight(3..<5, at: paths[0]))
        #expect(page.marked.map(\.ids) == [[new, old]] && page.marked(endingWith: new)?.ids == [new] && page.marked(endingWith: new)?.quote == "文字")
        #expect(page.marked(endingWith: old)?.ids == [new, old])
    }

    /// What was marked just now ends where an older one ends. Taking it away leaves the older one.
    @Test func takingBackANewOneLeavesTheOldOne() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段文字\n\n第二段文字") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        let paths = Passage.all(in: page.current).map(\.path), old = try #require(page.highlight(3..<5, at: paths[0]))
        let new = try #require(page.highlight(0..<3, at: paths[1]))
        #expect(page.marked.map(\.ids) == [[old, new]])
        let made = try #require(page.marked(madeAs: [new]))
        #expect(made.ids == [new] && made.quote == "第二段")
        page.removeHighlights(made.ids)
        #expect(page.record.highlights.map(\.id) == [old])
        // It was taken away on another device meanwhile.
        #expect(page.marked(madeAs: [new]) == nil)
    }

    @Test func aPageOfAPDFIsNoPlaceInTheText() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段\n\n第二段") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        page.files = ["a.pdf": Data("合成".utf8)]
        let before = page.record.moved
        page.setPage(4, of: "a.pdf")
        #expect(page.page(of: "a.pdf") == 4 && page.record.moved == before)
    }

    @Test func translationsAloneReadAsOne() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "First words here\n\n> 第一段译文\n\nSecond words here\n\n> 第二段译文\n\nThird words here\n\n> 第三段译文") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        let parts = Passage.all(in: page.current).filter { ArticleText.plain($0.source).contains("译文") }.map { RunMap.Part(path: $0.path, range: 0..<5) }
        let ids = page.highlight(parts)
        #expect(ids.count == 3 && page.marked.map(\.ids) == [ids])
    }

    /// SwiftUI can show the same page twice in a row and cancel the task of the first.
    @Test func aScreenThatGoesAwayLeavesNoEndlessWait() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "第一段"); $0.slow = ["reader"] }
        let page = try await connection(service).page(.sample("a"))
        let first = Task { await page.open() }
        _ = await until { page.loading }
        first.cancel()
        await page.open()
        #expect(page.document?.body == "第一段")
        #expect(!page.loading && page.problem == nil)
        #expect(await service.operations.count { $0 == "reader" } == 1)
    }

    @Test func wordsThatAreGoneLeaveTheNote() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "甲乙丙丁") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        let id = try #require(page.highlight(1..<3, at: [0]))
        page.setNote(id, "想法")
        await service.set { $0.documents["a"] = Self.document("a", rev: 2, body: "全都改了") }
        await page.open()
        #expect(page.spots.isEmpty && page.record.highlights.first?.note == "想法" && page.record.highlights.first?.quote == "乙丙")
        // Two equal places are not guessed.
        await service.set { $0.documents["a"] = Self.document("a", rev: 3, body: "乙丙乙丙") }
        await page.open()
        #expect(page.spots.isEmpty)
        page.removeHighlight(id)
        #expect(page.record.highlights.isEmpty)
    }

    @Test func otherPeoplesWordsNeverReachTheDisk() async throws {
        let service = FakeService()
        await service.set {
            $0.documents["theirs"] = Self.document("theirs", body: "别人写的机密内容", owner: "someone")
            $0.documents["mine"] = Self.document("mine", body: "自己写的内容")
        }
        let connection = try await self.connection(service)
        for id in ["theirs", "mine"] {
            let page = connection.page(.sample(id))
            await page.open()
            #expect(page.highlight(0..<4, at: [0]) != nil)
        }
        #expect(connection.page(.sample("theirs")).spots.values.first?.quote == "别人写的")
        connection.store.flush()
        #expect(stored.contains("自己写的") && !stored.contains("别人写的") && !stored.contains("标题"))
        await held[0].disconnect()
        #expect(!stored.contains("自己写的") && stored.contains("doc\\/mine"))
    }

    @Test func theDeviceThatMovedLastDecidesThePlace() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "一\n\n二\n\n三", paragraph: 1, version: 4) }
        let first = try await connection(service)
        let page = first.page(.sample("a"))
        await page.open()
        #expect(page.place == 1)
        page.place = 2
        first.store.flush()
        let second = try await connection(service).page(.sample("a"))
        await second.open()
        #expect(second.place == 2)
        await service.set { $0.documents["a"] = Self.document("a", body: "一\n\n二\n\n三", paragraph: 1, version: 5) }
        let third = try await connection(service).page(.sample("a"))
        await third.open()
        #expect(third.place == 1)
    }

    @Test func anOpenPageFollowsTheDeviceThatMovedLast() async throws {
        let service = FakeService()
        func answer(_ version: Int, confirmed: Int) async {
            await service.set {
                $0.documents["a"] = Self.document("a", body: "一\n\n二\n\n三", paragraph: 1, version: version)
                $0.pages["continuity_list"] = ["": ["items": [["activityID": "r", "type": "reading", "target": ["kind": "doc", "id": "a"], "title": "a",
                                                               "stateVersion": version, "confirmedAt": confirmed] as [String: Any]], "next": NSNull()]]
            }
        }
        await service.set {
            $0.abilities = ["continuity": ["version": 1, "recent": true, "personal": true, "exactMarks": false, "review": true, "handoff": true]]
        }
        await answer(1, confirmed: 1)
        let connection = try await self.connection(service), page = connection.page(.sample("a"))
        await page.open()
        page.place = 2
        // Moved elsewhere before this phone went on: the number is higher, the time is not.
        await answer(2, confirmed: 5)
        await page.open()
        #expect(page.place == 2)
        let jumps = page.jumps
        await answer(3, confirmed: Int(Date().timeIntervalSince1970) + 60)
        await page.open()
        #expect(page.place == 1 && page.jumps == jumps + 1)
    }

    @Test func readIsTakenBackForGood() async throws {
        let service = FakeService()
        await service.set {
            $0.documents["a"] = Self.document("a", body: "一")
            $0.documents["b"] = Self.document("b", body: "一\n\n二", section: "summary").merging(["summary": "小结"]) { $1 }
        }
        let connection = try await self.connection(service), page = connection.page(.sample("a"))
        await page.open()
        page.reachedEnd()
        page.set(.read, false)
        page.reachedEnd()
        #expect(page.state.read == false && !connection.isHidden(.sample("a"), on: .unread))
        page.set(.read, true)
        #expect(connection.isHidden(.sample("a"), on: .unread))
        let other = connection.page(.sample("b"))
        await other.open()
        #expect(other.section == .summary && other.sections.last == .body)
        other.reachedEnd()
        #expect(other.state.read == true)
    }

    @Test func theNextUnfinishedArticleIsOffered() async throws {
        let service = FakeService()
        await service.set { for id in ["a", "b", "c"] { $0.documents[id] = Self.document(id, body: "一\n\n二") } }
        let connection = try await self.connection(service)
        for (id, place) in [("a", 1), ("b", 1), ("c", 1)] {
            let page = connection.page(.sample(id))
            await page.open()
            page.place = place
        }
        connection.page(.sample("c")).place = 0
        await service.set { $0.documents["b"] = nil }
        await connection.refreshResumed()
        #expect(connection.resumed?.item.id == "a")
    }

    @Test func aChoiceTheServiceKnowsIsCountedOnce() async throws {
        let service = FakeService()
        func list(starred: Bool) async {
            await service.set {
                $0.shelfPages["|"] = ["items": [["kind": "doc", "id": "b", "title": "b", "rev": 1, "updated": 9, "starred": starred]], "next": NSNull()]
            }
        }
        await list(starred: false)
        let connection = try await self.connection(service)
        await connection.shelf.reload()
        connection.page(connection.shelf.items[0]).set(.starred, true)
        #expect(connection.count(.starred, service: 0) == 1)
        await list(starred: true)
        await connection.shelf.reload()
        #expect(connection.count(.starred, service: 1) == 1)
    }

    @Test func quotesOfAnEarlierSpaceLeave() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "自己写的内容") }
        let earlier = ReadingStore(folder: folder, identity: .init(service: "cloud", workspace: "x", member: "y"))
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        let id = try #require(page.highlight(0..<4, at: [0]))
        page.setNote(id, "想法")
        earlier.change(.init(kind: .doc, id: "z")) { $0.highlights = page.record.highlights }
        earlier.flush()
        #expect(stored.contains("自己写的"))
        // Pairing here again keeps this person's quotes only.
        let again = try await connection(service)
        #expect(!stored.contains("自己写的") && stored.contains("想法"))
        #expect(again.store.isEmpty)
        held[0].saveNotes()
        #expect(stored.contains("自己写的"))
        ReadingStore.dropQuotes(in: folder)
        #expect(!stored.contains("自己写的") && stored.contains("想法"))
    }

    @Test func aNoteIsCutWhereTheServiceCounts() {
        let family = "👨‍👩‍👧‍👦"
        #expect(Highlight.fitting(String(repeating: family, count: 2000), after: "").unicodeScalars.count == 2000 && Highlight.fitting("短", after: "") == "短")
    }

    /// The same cases as on Android.
    @Test func onlyWhatIsPutInIsCut() {
        func fit(_ new: String, _ old: String, _ limit: Int) -> String { Highlight.fitting(new, after: old, limit: limit) }
        #expect(fit("一二😀😀😀三四", "一二三四", 5) == "一二😀三四")
        #expect(fit("一二三新四", "一二三四", 3) == "一二三四")
        #expect(fit("一三四", "一二三四", 2) == "一三四")
        #expect(fit("aaab", "ab", 3) == "aab")
        #expect(fit("一二三", "", 2) == "一二")
        // Words that take the place of others.
        // One that is too long already, from two devices.
        #expect(fit("一二新三四", "一二三四", 2) == "一二三四")
        #expect(fit("一新新新四", "一二三四", 4) == "一新新四")
    }

    @Test func aFullNoteKeepsItsEnd() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "一段很长的话。") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        let full = String(repeating: "甲", count: 1000) + String(repeating: "乙", count: 1000)
        let id = try #require(page.highlight(0..<2, at: [0]))
        page.beginNote(id)
        page.setNote(id, full)
        page.setNote(id, String(repeating: "甲", count: 1000) + "新" + String(repeating: "乙", count: 1000))
        #expect(page.record.highlights.first?.note == full)
        page.setNote(id, String(full.dropFirst(2)))
        page.setNote(id, "新新新" + full.dropFirst(2))
        #expect(page.record.highlights.first?.note == "新新" + full.dropFirst(2))
    }

    @Test func choicesStandBeforeTheService() async throws {
        let service = FakeService()
        await service.set {
            $0.documents["a"] = Self.document("a", body: "一\n\n二")
            $0.shelfPages["|"] = ["items": [["kind": "doc", "id": "b", "title": "b", "rev": 1, "updated": 9, "starred": true, "read": false]], "next": NSNull()]
        }
        let connection = try await self.connection(service)
        await connection.shelf.reload()
        let listed = connection.shelf.items[0]
        connection.page(listed).set(.starred, false)
        #expect(connection.isHidden(listed, on: .starred) && connection.merged(listed).starred == false)
        connection.page(listed).set(.starred, true)
        #expect(connection.merged(listed) == listed && connection.store.isEmpty)
        let page = connection.page(.sample("a"))
        await page.open()
        page.set(.later, true)
        page.reachedEnd()
        #expect(page.state.later == true && page.state.read == true)
        page.set(.read, false)
        #expect(page.state.read != true)
        await connection.loadLocal(.later)
        await connection.loadLocal(.starred)
        #expect(connection.local[.later]?.map(\.title) == ["标题 a"] && connection.local[.starred] == [])
        #expect(connection.count(.later, service: 3) == 4 && connection.count(.starred, service: 3) == 3)
        page.place = 1
        await connection.refreshResumed()
        #expect(connection.resumed?.item.id == "a")
        page.set(.read, true)
        await connection.refreshResumed()
        #expect(connection.resumed == nil)
    }

    @Test func notesAreExportedAsText() async throws {
        let service = FakeService()
        await service.set {
            $0.documents["a"] = Self.document("a", body: "甲乙丙丁")
            $0.documents["b"] = Self.document("b", body: "戊己", owner: "someone")
        }
        let connection = try await self.connection(service)
        for id in ["a", "b"] {
            let page = connection.page(.sample(id))
            await page.open()
            page.setNote(try #require(page.highlight(0..<2, at: [0])), "想法 " + id)
        }
        connection.page(.sample("a")).setReflection("读后感")
        let text = await connection.exportNotes()
        #expect(text == "# 标题 a\n\n读后感\n\n> 甲乙\n\n想法 a\n\n# 标题 b\n\n想法 b\n")
        let page = connection.page(.sample("a"))
        await page.open()
        #expect(page.notesText == "# 标题 a\n\n读后感\n\n> 甲乙\n\n想法 a\n")
    }

    @Test func anUnreadableFileIsNeverReplaced() async throws {
        let service = FakeService()
        let identity = ReadingStore.Identity(service: "team", workspace: "synthetic", member: "owner")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: identity.file), newer = Data(#"{"version":2}"#.utf8)
        try newer.write(to: file)
        await service.set { $0.documents["a"] = Self.document("a", body: "一\n\n二") }
        let connection = try await self.connection(service)
        let page = connection.page(.sample("a"))
        await page.open()
        page.place = 1
        page.set(.starred, true)
        #expect(page.highlight(0..<1, at: [0]) == nil && page.spots.isEmpty)
        connection.store.flush()
        #expect(connection.store.problem != nil && page.place == 1)
        #expect(try Data(contentsOf: file) == newer)
        connection.store.erase()
        #expect(connection.store.problem == nil)
        // Only the mark of the erasure is left, for what was compared with these notes before.
        let left = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect((left["records"] as? [String: Any])?.isEmpty == true && left["erasure"] is String && left["version"] as? Int == 1)
    }

    @Test func peopleAndSpacesAreKeptApart() {
        let one = ReadingStore.Identity(service: "team", workspace: "a", member: "b").file
        #expect(one != ReadingStore.Identity(service: "cloud", workspace: "a", member: "b").file)
        #expect(one != ReadingStore.Identity(service: "team", workspace: "a", member: "c").file)
    }

    @Test func outlineFootnotesAndJumps() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "# 甲\n\n正文[^1]\n\n## **乙**\n\n尾\n\n[^1]: 说明") }
        let page = try await connection(service).page(.sample("a"))
        await page.open()
        #expect(page.chapters(in: .both).map(\.title) == ["甲", "乙"] && page.chapters(in: .both).map(\.level) == [1, 2])
        #expect(page.footnote("1") == "说明" && page.footnote("2") == nil)
        let before = page.jumps
        page.go(to: .body, block: page.chapters(in: .both)[1].id)
        #expect(page.place == 2 && page.jumps == before + 1)
        // Its headings leave with an article that was withdrawn.
        await service.set { $0.documents["a"] = nil }
        await page.open()
        #expect(page.document == nil && page.chapters(in: .both).isEmpty)
    }

    @Test func theOriginalPageIsNamedByTheText() async throws {
        func original(_ body: String, video: String? = nil) throws -> String? {
            var value = Self.document("a", body: body)
            value["video"] = video
            let document = try JSONDecoder().decode(ReaderDocument.self, from: JSONSerialization.data(withJSONObject: value))
            return ReaderPage.original(of: document)?.absoluteString
        }
        #expect(try original("---\nurl: \"https://a.example/1\"\n---\n正文") == "https://a.example/1")
        #expect(try original("链接：https://a.example/2\n\n正文") == "https://a.example/2")
        #expect(try original("备注\n\n原网页：https://a.example/3\n\n这里只存了链接，没有抓取正文。") == "https://a.example/3")
        #expect(try original("原网页：https://a.example/3\n\n正文\n\n原网页：https://evil.example/login") == "https://a.example/3")
        #expect(try original("正文里提到链接：https://a.example/4 而已") == nil)
        #expect(try original("url: file:///etc") == nil)
        #expect(try original("第一段\n\nlink: https://a.example/5\n\n第二段") == nil)
        #expect(try original("# 旧文\n\n- 原文链接：<https://a.example/7>\n\n正文") == "https://a.example/7")
        #expect(try original("正文\n\n[阅读原文](https://a.example/8)") == "https://a.example/8")
        #expect(try original("正文见[阅读原文](https://a.example/9)。") == nil)
        #expect(try original("---\ntitle: 甲\n---\n链接：https://a.example/6\n正文") == "https://a.example/6")
        #expect(try original("正文", video: "abcdefghijk") == "https://www.youtube.com/watch?v=abcdefghijk")
        #expect(try original("正文", video: "../x") == nil)
    }
}

@Suite struct TextTests {
    @Test func drawnFormulasTakeOnePlace() {
        var map = TextMap()
        map.add("甲😀")
        map.addPicture(of: "x^2")
        map.add("乙")
        #expect(map.view(0..<2) == NSRange(location: 0, length: 3))
        #expect(map.view(2..<5) == NSRange(location: 3, length: 1))
        #expect(map.view(5..<6) == NSRange(location: 4, length: 1) && map.view(5..<7) == nil)
        #expect(map.text(NSRange(location: 1, length: 3)) == 1..<5)
        #expect(map.text(NSRange(location: 3, length: 1)) == 2..<5 && map.text(NSRange(location: 4, length: 1)) == 5..<6)
        #expect(map.all == 0..<6 && TextMap().all.isEmpty)
        #expect(map.text(NSRange(location: 4, length: 0)) == nil && map.text(NSRange(location: 4, length: 2)) == nil)
    }

    @Test func sealsFindEveryPlace() {
        let seal = PassageSeal("乙丙")
        #expect(seal.places(in: Array("甲乙丙丁乙丙".unicodeScalars)) == [1, 4])
        #expect(seal.places(in: Array("乙".unicodeScalars)).isEmpty && PassageSeal("").places(in: Array("甲".unicodeScalars)).isEmpty)
    }

    @Test func sealsDoNotSpellOutShortPassages() throws {
        let stored = String(decoding: try JSONEncoder().encode(PassageSeal("写")), as: UTF8.self)
        #expect(!stored.contains(String(("写" as UnicodeScalar).value)))
        // Two passages may share the hint, the digest still tells them apart.
        let seals = (0x4E00..<0x4E00 + 600).compactMap(UnicodeScalar.init).map { PassageSeal(String($0)) }
        #expect(Set(seals.map(\.hint)).count > 200 && Set(seals.map(\.digest)).count == 600)
    }

    @Test func listItemsAndCellsAreToldApart() {
        let blocks = ArticleBlock.parse("- 同\n- 同\n\n| 甲 | 乙 |\n|---|---|\n| 同 | 丙 |\n\n> 引\n>\n> 文")
        let passages = Passage.all(in: blocks)
        #expect(passages.map(\.path) == [[0], [1], [2, 0, 0], [2, 0, 1], [3, 0], [3, 1]])
        let highlight = Highlight(id: UUID(), section: .body, paragraph: 0, leaf: 1, start: 0, seal: PassageSeal("同"), quote: nil, note: "",
                                  created: .now, updated: .now)
        #expect(Highlight.locate([highlight], in: blocks)[highlight.id]?.path == [1])
    }

    @Test @MainActor func textStartsInWenKaiAndAChoiceStays() throws {
        let name = "spark-face-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(Appearance(defaults: defaults).style.body == ReadingStyle.textFont)
        #expect(ReadingStyle().heading == ReadingStyle.systemFont)
        // Chosen after the change.
        Appearance(defaults: defaults).style.body = ReadingStyle.systemFont
        #expect(Appearance(defaults: defaults).style.body == ReadingStyle.systemFont)
        // Written down before it: the system face was the default, and any other one was chosen.
        for (before, after) in [("system", ReadingStyle.textFont), ("STSongti-SC-Regular", "STSongti-SC-Regular")] {
            defaults.removePersistentDomain(forName: name)
            defaults.set(Data(#"{"body":"\#(before)","size":21}"#.utf8), forKey: "reading.style")
            let style = Appearance(defaults: defaults).style
            #expect(style.body == after && style.size == 21)
            #expect(Appearance(defaults: defaults).style == style)
        }
    }

    @Test @MainActor func styleIsKeptAndRepaired() throws {
        let name = "spark-style-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let appearance = Appearance(defaults: defaults)
        appearance.style.size = 24
        appearance.style.body = "已删除的字体"
        appearance.palette = .pine
        #expect(appearance.shade == .system)
        appearance.shade = .dark
        let again = Appearance(defaults: defaults)
        #expect(again.style == appearance.style && again.palette == .pine && again.shade == .dark)
        defaults.set(Data(#"{"size":999,"line":"x","sheet":"later","justified":true}"#.utf8), forKey: "reading.style")
        let repaired = Appearance(defaults: defaults).style
        #expect(repaired.size == 24 && repaired.line == 1.8 && repaired.sheet == .theme && repaired.justified)
    }

    @Test @MainActor func textSizeAndDefaultFaceSurviveMigration() throws {
        let name = "spark-face-" + UUID().uuidString, defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(Appearance(defaults: defaults).style.body == ReadingStyle.textFont)
        #expect(ReadingStyle().heading == ReadingStyle.systemFont)
        #expect(ReadingStyle().size == 18 && ReadingStyle().line == 1.8)
        let previous = try JSONDecoder().decode(ReadingStyle.self, from: Data(#"{"size":19,"line":1.88}"#.utf8))
        #expect(previous.size == 19 && previous.line == 1.88)
        // Chosen after the change.
        Appearance(defaults: defaults).style.body = ReadingStyle.systemFont
        #expect(Appearance(defaults: defaults).style.body == ReadingStyle.systemFont)
        // Written down before it: the system face was the default, and any other one was chosen.
        for (before, after) in [("system", ReadingStyle.textFont), ("STSongti-SC-Regular", "STSongti-SC-Regular")] {
            defaults.removePersistentDomain(forName: name)
            defaults.set(Data(#"{"body":"\#(before)","size":21}"#.utf8), forKey: "reading.style")
            let style = Appearance(defaults: defaults).style
            #expect(style.body == after && style.size == 21)
            #expect(Appearance(defaults: defaults).style == style)
        }
    }

    @Test func oldGapAndFontLimits() throws {
        let legacy = try JSONDecoder().decode(ReadingStyle.self, from: Data(#"{"gaps":"large","size":7}"#.utf8))
        #expect(legacy.paragraphGap == ReadingStyle.Level.large.gap && legacy.size == 10)
        let large = try JSONDecoder().decode(ReadingStyle.self, from: Data(#"{"size":30}"#.utf8))
        #expect(large.size == 30)
        #expect(ReadingStyle.sizes == 10...24)
        var changed = legacy
        changed.body = "user-font"
        changed.customGap = 1.15
        let data = try JSONEncoder().encode(changed)
        #expect(try JSONDecoder().decode(ReadingStyle.self, from: data) == changed)
    }
}
