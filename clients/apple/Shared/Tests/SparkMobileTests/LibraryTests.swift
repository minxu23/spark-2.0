import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The shelf, the brief and the reviews of a service with `capabilities.library`.
@MainActor @Suite final class LibraryTests {
    private var held = [MobileSession]()

    private func connection(_ service: FakeService, modern: Bool = true) async throws -> Connection {
        if modern {
            await service.set {
                $0.abilities = ["library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": true],
                                "continuity": ["version": 1, "recent": true, "personal": true, "exactMarks": false, "review": true, "handoff": true],
                                "taskExecution": true]
            }
        }
        let session = await connect(service)
        held.append(session)
        return try #require(session.connection)
    }

    private nonisolated static func row(_ id: String, category: String = "论文") -> [String: Any] {
        ["kind": "doc", "id": id, "title": id, "rev": 1, "updated": 9, "owner": "owner", "shared": false, "category": category,
         "source": "合成来源", "summary": "开头", "read": false, "starred": true, "later": false, "notes": 2]
    }

    private func sent(_ service: FakeService, _ operation: String) async -> [[String: Any]] {
        await service.calls.filter { $0.operation == operation }.map { (try! JSONSerialization.jsonObject(with: $0.body)) as! [String: Any] }
    }

    @Test func olderServiceShowsNoFiltersAndReceivesNone() async throws {
        let service = FakeService()
        await service.set { $0.shelfPages["|"] = ["items": [["kind": "doc", "id": "a", "title": "a", "rev": 1, "updated": 9]], "next": NSNull()] }
        let connection = try await self.connection(service, modern: false)
        #expect(!connection.hasFilters && !connection.hasLists && !connection.hasBrief && !connection.hasReviews && !connection.hasTasks)
        await connection.refreshToday()
        #expect(connection.today.items.first?.category == nil && connection.today.problem == nil)
        #expect(Set(await sent(service, "shelf")[0].keys) == ["query", "today", "after"])
        #expect(await service.operations.filter { ["brief", "shelf_facets", "continuity_list"].contains($0) }.isEmpty)
    }

    @Test(arguments: [0, 2]) func unknownVersionSwitchesEverythingOff(version: Int) async throws {
        let service = FakeService()
        await service.set { $0.abilities = ["library": ["version": version, "filters": true, "lists": true, "brief": true]] }
        let connection = try await self.connection(service, modern: false)
        #expect(!connection.hasFilters && !connection.hasLists && !connection.hasBrief)
    }

    @Test func choicesAreSentAndReplaceTheRows() async throws {
        let service = FakeService()
        await service.set { $0.shelfPages["|"] = ["items": [Self.row("a")], "next": NSNull()] }
        let connection = try await self.connection(service)
        let papers = connection.list(ShelfFilter(category: "论文"))
        #expect(connection.list(ShelfFilter(category: "论文")) === papers && connection.list(ShelfFilter()) === connection.shelf)
        await papers.reload()
        #expect(papers.items.first?.notes == 2 && papers.items.first?.source == "合成来源")
        await papers.choose(ShelfFilter(category: "论文", source: "合成来源", owned: .mine, list: .unread))
        let last = try #require(await sent(service, "shelf").last)
        #expect(last["category"] as? String == "论文" && last["source"] as? String == "合成来源")
        #expect(last["owned"] as? String == "mine" && last["list"] as? String == "unread")
        await service.set { $0.shelfPages = [:] }
        await papers.choose(papers.base)
        // Rows of the earlier choice must not stand under the new one, even when the service fails.
        #expect(papers.items.isEmpty && papers.problem != nil)
    }

    @Test func todayReadsTheBriefAndWhereReadingStopped() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.row("a")], "next": NSNull()]
            $0.answers["brief"] = ["today": 1, "total": 4, "unread": 3, "items": [Self.row("b")], "edition": Self.row("c", category: "简报")]
            $0.answers["shelf_facets"] = ["total": 4, "mine": 4, "categories": [["name": "论文", "count": 4]], "sources": [Any]()]
            $0.answers["continuity_list"] = ["items": [["activityID": "1", "type": "reading", "target": ["kind": "doc", "id": "d"], "title": "丁",
                                                        "stateVersion": 1, "sourceRev": 1, "confirmedAt": 5, "deviceLabel": NSNull()]], "next": NSNull()]
            $0.documents["b"] = nil
        }
        let connection = try await self.connection(service)
        await connection.refreshToday()
        #expect(await sent(service, "brief").first?["today"] as? Int == ShelfList.midnight())
        #expect(connection.facets.value?.lists == nil && connection.facets.value?.total == 4)
        for id in ["a", "b", "c", "d"] { #expect(connection.page(.init(kind: .doc, id: id)) != nil, "\(id)") }
        #expect(connection.page(.init(kind: .doc, id: "d"))?.item.title == "丁")
        // A withdrawn article leaves the brief too.
        await connection.page(.init(kind: .doc, id: "b"))?.open()
        #expect(connection.brief.value?.items.isEmpty == true && connection.brief.value?.edition?.id == "c")
    }

    private nonisolated static func quote(_ paragraph: Int, _ text: String) -> ReviewSource {
        ReviewSource(kind: .doc, id: "a", rev: 1, section: .body, paragraph: paragraph, quote: text)
    }

    @Test func quotesFindTheirPassage() async throws {
        let service = FakeService()
        await service.set {
            $0.documents["a"] = ["kind": "doc", "id": "a", "title": "甲", "rev": 2, "updated": 9, "body": "新加的一段\n\n第一段\n\n第二段", "summary": "",
                                 "section": "body", "paragraph": 0, "marks": [Any](), "version": 0]
        }
        let connection = try await self.connection(service)
        let page = connection.page(kind: .doc, id: "a", title: "", updated: 0)
        page.jump(to: Self.quote(1, "第二段"))
        await page.open()
        #expect(page.place == 2 && !page.lostQuote)
        page.jump(to: Self.quote(1, "第一段"))
        #expect(page.place == 1)
        page.jump(to: Self.quote(1, "删掉的一段"))
        await page.open()
        #expect(page.place == 1 && page.lostQuote)
        // Opened from a list, the page no longer speaks about a quote.
        await page.open()
        #expect(!page.lostQuote)
        // The quote is newer than the text that this phone read before.
        await service.set {
            $0.documents["a"]?["rev"] = 3
            $0.documents["a"]?["body"] = "新加的一段\n\n第一段\n\n第二段\n\n更新的一段"
        }
        page.jump(to: Self.quote(3, "更新的一段"))
        #expect(!page.lostQuote)
        await page.open()
        #expect(page.place == 3 && !page.lostQuote)
    }

    @Test func recentActivitiesFollowEveryPage() async throws {
        let service = FakeService()
        await service.set {
            func entry(_ id: String) -> [String: Any] {
                ["activityID": id, "type": "review", "target": ["kind": "session", "id": id], "title": id, "stateVersion": 1, "confirmedAt": 5]
            }
            $0.pages["continuity_list"] = ["": ["items": [Any](), "next": "1"], "1": ["items": [entry("a"), entry("b")], "next": "2"],
                                           "2": ["items": [entry("b"), entry("c")], "next": NSNull()]]
        }
        let connection = try await self.connection(service)
        await connection.sessions.load()
        #expect(connection.sessions.value?.map(\.id) == ["a", "b", "c"] && connection.sessions.problem == nil)
        #expect(await sent(service, "continuity_list").map { $0["after"] as? String } == ["", "1", "2"])
    }

    @Test func reviewsAndTasksAreOnlyRead() async throws {
        let service = FakeService()
        await service.set {
            $0.answers["review_get"] = ["version": 1, "confirmedAt": 5,
                                        "sources": [["kind": "doc", "id": "a", "rev": 1, "section": "body", "paragraph": 0, "quote": "第一段"]],
                                        "content": ["title": "成本", "messages": [["id": "1", "role": "user", "text": "为什么", "sourceIndices": [0]]]]]
            $0.answers["jobs"] = ["items": [
                ["id": "j", "state": "done", "stage": "summarize", "revision": 1, "created": 1, "updated": NSNull(), "video": "v", "allowAudio": false,
                 "request": "r", "execution": ["location": "team", "waitReason": "", "actions": ["status", "reader"]]],
                ["id": "k", "state": "failed", "stage": "collect", "revision": 1, "created": 1, "updated": 2, "title": "节目", "video": "v",
                 "request": "s", "execution": ["location": "team", "waitReason": "no_captions", "actions": ["status", "retry"]]]
            ]]
        }
        let connection = try await self.connection(service)
        let review = connection.review("s")
        await review.load()
        #expect(review.value?.content.messages.first?.text == "为什么" && connection.review("s") === review)
        await connection.tasks.load()
        #expect(connection.tasks.value?.map(\.canRead) == [true, false])
        #expect(Set(await service.operations) == ["redeem", "pair_status", "capabilities", "review_get", "jobs"])
    }

    @Test func losingAccessClearsWhatWasRead() async throws {
        let service = FakeService()
        await service.set { $0.answers["shelf_facets"] = ["total": 1, "mine": 1, "categories": [Any](), "sources": [Any]()] }
        let connection = try await self.connection(service)
        await connection.facets.load()
        #expect(connection.facets.value != nil)
        await service.set { $0.revoked = $0.known }
        await connection.facets.load()
        #expect(connection.facets.value == nil && connection.ended && held[0].connection == nil)
    }

    @Test func installationShowsItsLastDay() {
        let profile = Data([0x30, 0x82, 0xff]) + Data("""
            <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>ExpirationDate</key><date>2026-12-30T10:00:00Z</date></dict></plist>
            """.utf8) + Data([0, 0xff])
        let expiry = Installation.expiry(profile: profile)
        #expect(expiry == Date(timeIntervalSince1970: 1_798_624_800))
        #expect(Installation.endsSoon(expiry, at: Date(timeIntervalSince1970: 1_798_500_000)))
        #expect(!Installation.endsSoon(expiry, at: Date(timeIntervalSince1970: 1_798_300_000)) && !Installation.endsSoon(nil))
        #expect(Installation.expiry(profile: Data("无".utf8)) == nil)
    }
}
