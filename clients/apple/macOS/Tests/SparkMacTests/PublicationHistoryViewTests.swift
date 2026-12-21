import Foundation
import Testing
@testable import SparkMac

struct PublicationHistoryViewTests {
    @Test func requiresAllFieldsAndRightsBeforePreview() throws {
        var draft = PublicationDraft()
        draft.confirmsRights = true
        #expect(draft.preview() == nil)

        draft.kind = .clip
        draft.title = "合成剪藏"
        draft.text = "第一行\n第二行"
        draft.nickname = "示例读者"
        draft.confirmsRights = false
        #expect(draft.preview() == nil)

        draft.confirmsRights = true
        let preview = try #require(draft.preview())
        draft.text = "后来修改的正文"
        let revised = try #require(draft.preview())
        #expect(preview.kind.rawValue == "clip")
        #expect(preview.title == "合成剪藏")
        #expect(preview.text == "第一行\n第二行")
        #expect(preview.nickname == "示例读者")
        #expect(preview.request != revised.request)

        draft.nickname = "  \n"
        #expect(draft.preview() == nil)
        draft.nickname = "示例读者"
        draft.title = "跨\n行标题"
        #expect(draft.preview() == nil)
        draft.title = "合成剪藏"
        draft.nickname = String(repeating: "甲", count: 65)
        #expect(draft.preview() == nil)
    }

    @Test func emptyPageAndRefreshReplaceEarlierResults() throws {
        var history = PublicationHistoryState()
        #expect(!history.loaded)
        let initialID = history.begin(); let initial = try #require(initialID)
        history.apply(.init(items: [], next: nil), before: nil, operation: initial)
        history.finish(initial)
        #expect(history.loaded)
        #expect(history.items.isEmpty)

        let refreshID = history.begin(); let refresh = try #require(refreshID)
        history.apply(.init(items: [record("new", seq: 30)], next: 30), before: nil, operation: refresh)
        history.finish(refresh)
        #expect(history.items.map(\.id) == ["new"])
        #expect(history.next == 30)

        let moreID = history.begin(); let more = try #require(moreID)
        let blocked = history.begin(); #expect(blocked == nil)
        history.apply(.init(items: [record("older", seq: 20)], next: nil), before: 30, operation: more)
        history.finish(more)
        #expect(history.items.map(\.id) == ["new", "older"])
        #expect(history.next == nil)

        let latestID = history.begin(); let latest = try #require(latestID)
        history.apply(.init(items: [record("latest", seq: 31)], next: 31), before: nil, operation: latest)
        history.finish(latest)
        #expect(history.items.map(\.id) == ["latest"])
        #expect(history.next == 31)
    }

    @Test func serviceSwitchDiscardsLateReadsAndWithdrawalReceipts() throws {
        var history = PublicationHistoryState()
        let oldReadID = history.begin(); let oldRead = try #require(oldReadID)
        history.apply(.init(items: [record("old", seq: 30)], next: 30), before: nil, operation: oldRead)
        history.finish(oldRead)
        let obsoleteID = history.begin(); let obsolete = try #require(obsoleteID)

        history.reset()
        #expect(history.items.isEmpty)
        #expect(history.next == nil)
        #expect(!history.loaded)

        let currentID = history.begin(); let current = try #require(currentID)
        let newRecord = record("same-id", seq: 15)
        history.apply(.init(items: [newRecord], next: nil), before: nil, operation: current)
        history.apply(.init(items: [record("old-more", seq: 20)], next: 20), before: 30, operation: obsolete)
        history.markWithdrawn(newRecord.id, operation: obsolete)
        history.finish(obsolete)
        #expect(history.operation == current)
        #expect(history.items.map(\.id) == ["same-id"])
        #expect(history.next == nil)
        #expect(!history.isWithdrawn(newRecord))
    }

    @Test func withdrawalChangesOnlyTheConfirmedRecord() throws {
        var history = PublicationHistoryState()
        let first = record("first", seq: 30)
        let second = record("second", seq: 20)
        let alreadyWithdrawn = record("withdrawn", seq: 10, withdrawn: 1_767_000_100)
        let readID = history.begin(); let read = try #require(readID)
        history.apply(.init(items: [first, second, alreadyWithdrawn], next: nil), before: nil, operation: read)
        history.finish(read)

        #expect(history.isWithdrawn(alreadyWithdrawn))
        let withdrawalID = history.begin(); let withdrawal = try #require(withdrawalID)
        history.markWithdrawn(first.id, operation: withdrawal)
        history.finish(withdrawal)
        #expect(history.isWithdrawn(first))
        #expect(!history.isWithdrawn(second))
        #expect(history.items.map(\.id) == ["first", "second", "withdrawn"])
    }

    @Test func historyCrossesFromCurrentRecordsIntoDescendingLegacyPages() throws {
        let firstPage = try JSONDecoder().decode(PublicationPage.self, from: Data("""
        {"items":[
          {"id":"current","kind":"clip","title":"合成剪藏","text":"正文","nickname":"读者",
           "created":1767000000,"withdrawn":0,"seq":1}
        ],"next":1}
        """.utf8))
        let secondPage = try JSONDecoder().decode(PublicationPage.self, from: Data("""
        {"items":[
          {"id":"legacy-note","kind":"annotation","title":"合成批注","text":"正文","nickname":"读者",
           "created":1767000000,"withdrawn":0,"seq":-1,"legacyKind":"note"},
          {"id":"legacy-reflection","kind":"annotation","title":"合成读后感","text":"正文","nickname":"读者",
           "created":1767000000,"withdrawn":1767000100,"seq":-2,"legacyKind":"reflection"}
        ],"next":-2}
        """.utf8))
        let recommendation = record("legacy-recommendation", seq: -3, legacyKind: "recommendation")
        let finalPage = PublicationPage(items: [recommendation], next: nil)
        var history = PublicationHistoryState()
        for page in [firstPage, secondPage, finalPage] {
            let before = history.next
            #expect(page.isValid(before: before, allowsHistory: true))
            let started = history.begin()
            let operation = try #require(started)
            history.apply(page, before: before, operation: operation)
            history.finish(operation)
        }

        #expect(history.items.map(\.seq) == [1, -1, -2, -3])
        #expect(history.next == nil)
        let current = try #require(history.items.first)
        #expect(current.legacyKind == nil)
        #expect(history.canWithdraw(current))
        let snapshots = history.items.dropFirst()
        #expect(snapshots.allSatisfy { $0.isLegacy && !history.canWithdraw($0) })
        #expect(snapshots.map { PublicationDraft.Kind.label(for: $0) } == ["旧版公开批注", "旧版读后感", "旧版广场推荐"])
        #expect(snapshots.filter { history.isWithdrawn($0) }.map(\.id) == ["legacy-reflection"])
        #expect(firstPage.isValid(before: nil, allowsHistory: false))
        #expect(!secondPage.isValid(before: 1, allowsHistory: false))
    }

    @Test func historyRejectsInvalidSequencesAndPlazaRejectsLegacyWithoutMetadata() {
        let snapshot = record("legacy", seq: -2)
        let snapshots = PublicationPage(items: [snapshot], next: -2)
        #expect(snapshots.isValid(before: -1, allowsHistory: true))
        #expect(!snapshots.isValid(before: nil, allowsHistory: false))
        #expect(!snapshots.isValid(before: -2, allowsHistory: true))
        #expect(!snapshots.isValid(before: -3, allowsHistory: true))
        #expect(!snapshots.isValid(before: 0, allowsHistory: true))

        let reversed = PublicationPage(items: [snapshot, record("newer", seq: -1)], next: nil)
        let badCursor = PublicationPage(items: [snapshot], next: -3)
        let zeroSequence = PublicationPage(items: [record("zero", seq: 0)], next: nil)
        let conflictingKind = PublicationPage(items: [record("current", seq: 1, legacyKind: "note")], next: nil)
        for page in [reversed, badCursor, zeroSequence, conflictingKind] {
            #expect(!page.isValid(before: nil, allowsHistory: true))
        }
    }

    private func record(_ id: String, seq: Int, withdrawn: Int = 0, legacyKind: String? = nil) -> PublicationRecord {
        PublicationRecord(id: id, kind: "annotation", title: "合成批注", text: "合成正文",
                          nickname: "示例读者", created: 1_767_000_000, withdrawn: withdrawn, seq: seq,
                          legacyKind: legacyKind)
    }
}
