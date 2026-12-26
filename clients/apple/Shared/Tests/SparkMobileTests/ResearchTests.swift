import Foundation
import os
@testable import SparkCore
import Testing
@testable import SparkMobile

/// A service with one project, whose answers a test changes as it goes.
private final class Projects: Sendable {
    typealias Reply = FakeService.Reply
    private struct State: @unchecked Sendable {
        var get: ([String: Any]) -> Reply = { _ in .refusal(404, "not_found") }
        var write: ([String: Any]) -> Reply = { _ in .value(["id": "p", "rev": 9]) }
        var projects = ["p"]
        var asked = [(String, [String: Any])]()
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    func get(_ answer: @escaping ([String: Any]) -> Reply) { state.withLockUnchecked { $0.get = answer } }
    func write(_ answer: @escaping ([String: Any]) -> Reply) { state.withLockUnchecked { $0.write = answer } }
    func list(_ names: [String]) { state.withLockUnchecked { $0.projects = names } }
    func asked(_ operation: String) -> [[String: Any]] { state.withLockUnchecked { $0.asked.filter { $0.0 == operation }.map(\.1) } }

    static func project(_ id: String, access: String = "lead", lead: String = "owner") -> [String: Any] {
        ["id": id, "kind": "security", "state": "active", "lead": lead, "rev": 1, "seq": 1, "created": 1, "updated": 2, "data": ["name": "项目", "timezone": "UTC"], "access": access, "readonly": false]
    }

    func answer(_ operation: String, _ input: [String: Any]) -> Reply? {
        guard operation.hasPrefix("investment_") else { return nil }
        let now = state.withLockUnchecked { $0.asked.append((operation, input)); return $0 }
        switch operation {
        case "investment_list": return .value(["items": now.projects.map { Self.project($0) }, "next": NSNull()])
        case "investment_today":
            let due = [["key": "k", "date": "2026-01-02", "type": "thesis", "id": "t", "label": "判断"], ["key": "e", "date": "2026-01-01", "type": "event", "id": "e", "label": "事件"]]
            return .value(["items": now.projects.map { ["id": $0, "name": "项目", "due": due] as [String: Any] }, "next": NSNull()])
        case "investment_get": return now.get(input)
        case "investment_write": return now.write(input)
        case "investment_create": return .value(["id": "new"])
        case "investment_material_read": return .value(["id": input["material"]!, "title": "材料", "body": "一\n\n二二二", "summary": ""])
        default: return .refusal(400, "unknown_operation")
        }
    }
}

private func record(_ type: String, _ id: String, _ seq: Int, rev: Int = 1, _ data: [String: Any]) -> [String: Any] {
    ["type": type, "id": id, "rev": rev, "at": seq, "author": "owner", "seq": seq, "data": data]
}

private func thesis(_ seq: Int, _ rev: Int, _ status: String = "pending", owner: String = "owner") -> [String: Any] {
    record("thesis", "t", seq, rev: rev, ["statement": "判断", "status": status, "owner": owner, "nextReview": "2026-01-02", "signal": "s", "conditions": ["c"]])
}

private func answer(_ records: [[String: Any]], view: String = "", next: Int? = nil, reset: Bool? = nil, materials: [[String: Any]] = [], others: [String] = [], project: [String: Any] = Projects.project("p")) -> FakeService.Reply {
    var value: [String: Any] = ["project": project, "records": records, "next": next as Any? ?? NSNull(), "view": view, "members": [["member": "owner", "name": "我", "active": true]] + others.map { ["member": $0, "name": $0, "active": true] },
                                "materials": materials, "today": "2026-02-01", "due": [], "locked": ["o"]]
    if let reset { value["reset"] = reset }
    return .value(value)
}

/// Research projects on the phone.
@MainActor struct ResearchTests {
    private let projects = Projects()
    private let service = FakeService()
    /// A test that goes on with the project alone would otherwise let the session end, and the connection with it.
    private let kept = Kept()

    private final class Kept { var session: MobileSession? }

    private func session(phone: Bool = true) async -> MobileSession {
        let projects = projects
        await service.set {
            $0.abilities = ["investment": ["available": false, "phone": phone]]
            $0.answering = { projects.answer($0, $1) }
        }
        let session = await connect(service)
        kept.session = session
        return session
    }

    private func file() async throws -> (MobileSession, Research, ResearchFile) {
        let session = await session(), research = try #require(session.connection?.research)
        return (session, research, research.file("p"))
    }

    @Test func anOlderServiceOffersNone() async {
        #expect(await connect(FakeService()).connection?.research == nil)
        #expect(await session(phone: false).connection?.research == nil)
    }

    @Test func oneLineForEachProjectAndOnlyForJudgements() async throws {
        let (_, research, _) = try await file()
        await research.load()
        #expect(research.reviews.map(\.first.id) == ["t"] && research.reviews.map(\.count) == [1])
        #expect(research.dueCount == 1)
        #expect(research.projects?.map(\.name) == ["项目"])
    }

    @Test func theListHasEveryJudgementWithADay() async throws {
        let (_, research, _) = try await file()
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        await research.load()
        // Before the project is read, the list of today says what waits.
        #expect(research.waiting(now: now).map(\.thesis) == ["t"] && research.waiting(now: now).map(\.trend) == [nil])
        #expect(research.isReadingList && research.listed.map(\.judgements) == [nil])
        projects.get { _ in
            func judged(_ id: String, _ seq: Int, _ day: String, _ status: String = "pending") -> [String: Any] {
                record("thesis", id, seq, ["statement": id, "status": status, "owner": "owner", "nextReview": day])
            }
            return answer([judged("late", 1, "2026-01-05"), judged("today", 2, "2026-02-01"), judged("later", 3, "2026-03-01"), judged("undated", 4, ""),
                           judged("done", 5, "2026-01-01", "refuted"), record("evidence", "x", 6, ["material": "m"]),
                           record("link", "l", Int(now.timeIntervalSince1970), ["evidence": "x", "relation": "opposes", "target": ["type": "thesis", "id": "today"]]),
                           record("link", "old", 7, ["evidence": "x", "relation": "supports", "target": ["type": "thesis", "id": "late"]])])
        }
        await research.loadListed()
        let waiting = research.waiting(now: now)
        #expect(waiting.map(\.thesis) == ["late", "today", "later"])
        #expect(waiting.map(\.isDue) == [true, true, false] && waiting.map(\.isToday) == [false, true, false])
        #expect(waiting.map(\.trend) == [.steady, .weaker, .unproven])
        let listed = try #require(research.listed.first)
        #expect(listed.judgements == 5 && listed.evidence == 2 && listed.question == "late" && listed.day == "2026-02-01" && listed.isDue && listed.isToday)
        #expect(!research.isReadingList && research.listProblem == nil)
    }

    @Test func nothingWaitsInAProjectThatRefuses() async throws {
        let (_, research, file) = try await file()
        await research.load()
        #expect(research.waiting.count == 1)
        projects.get { _ in .refusal(404, "not_found") }
        await file.load()
        #expect(research.waiting.isEmpty && research.listed.count == 1)
    }

    @Test func onlyNewVersionsAreAskedFor() async throws {
        let (_, _, file) = try await file()
        projects.get {
            $0["after"] != nil ? answer([record("event", "e", 6, ["title": "事", "date": "2026-03-01", "status": "expected"])])
                : answer([thesis(5, 1), record("memo", "x", 4, ["snapshot": "很长"])], next: 5)
        }
        await file.load()
        let first = try #require(file.contents)
        #expect(first.judgements.map(\.id) == ["t"] && first.isDue(first.judgements[0]))
        #expect(first.record("memo", "x")?.text("snapshot") == "")
        #expect(first.days.map(\.record.id) == ["t", "e"])
        projects.get { _ in answer([thesis(8, 2, "refuted")]) }
        await file.load()
        let asked = try #require(projects.asked("investment_get").last)
        #expect(asked["since"] as? Int == 6 && asked["view"] as? String == "")
        #expect(file.contents?.judgements.map(\.rev) == [2] && file.contents?.days.map(\.record.id) == ["e"])
    }

    @Test func whatIsHiddenNowGoesFromTheMemory() async throws {
        let (_, _, file) = try await file(), report = record("report", "r", 6, ["title": "报告", "asOf": "2026-01-01"])
        projects.get { _ in answer([thesis(5, 1), report]) }
        await file.load()
        #expect(file.contents?.reports.count == 1)
        projects.get { _ in answer([thesis(5, 1)], view: "v2", reset: true) }
        await file.load()
        #expect(file.contents?.reports.count == 0 && file.contents?.judgements.count == 1)
        // It changes while the pages come in, so they are read again from the beginning.
        let count = OSAllocatedUnfairLock(initialState: 0)
        projects.get { _ in
            switch count.withLock({ $0 += 1; return $0 }) {
            case 1: answer([record("report", "r", 9, ["title": "旧", "asOf": "2026-01-01"])], view: "v2", next: 9)
            case 2: answer([], view: "v3")
            default: answer([thesis(5, 1)], view: "v3")
            }
        }
        await file.load()
        #expect(count.withLock { $0 } == 3 && projects.asked("investment_get").last?["since"] as? Int == 0)
        #expect(file.contents?.reports.count == 0)
    }

    @Test func nothingStaysAfterTheAccessEnds() async throws {
        let (session, research, file) = try await file()
        projects.get { _ in answer([thesis(5, 1)]) }
        await research.load()
        await file.load()
        #expect(await file.text("m").text?.body.first == "一")
        projects.get { _ in .refusal(404, "not_found") }
        await file.load()
        #expect(file.isGone && file.contents == nil)
        // The project came back, and then the person was taken out of it.
        projects.get { _ in answer([thesis(5, 1)]) }
        await file.load()
        #expect(!file.isGone && file.contents?.judgements.count == 1)
        projects.list([])
        await research.load()
        #expect(file.isGone && file.contents == nil)
        projects.list(["p"])
        await research.load()
        await file.load()
        #expect(file.contents != nil)
        await session.disconnect()
        #expect(research.projects == nil && research.reviews.isEmpty && file.contents == nil && file.problem != nil)
        await file.load()
        #expect(file.contents == nil)
        #expect(await file.text("m").problem == Research.gone)
        #expect(await file.addTask("问", due: nil) == Research.gone)
    }

    @Test func aLostAnswerSendsTheSameAgain() async throws {
        let (_, _, file) = try await file()
        projects.get { _ in answer([thesis(5, 1)]) }
        await file.load()
        projects.write { _ in .lost }
        #expect(await file.addTask("问", due: nil) != nil)
        projects.write { _ in .value(["id": "p", "rev": 9]) }
        #expect(await file.addTask("问 ", due: nil) == nil)
        let sent = projects.asked("investment_write")
        #expect(sent.count == 2 && NSDictionary(dictionary: sent[0]).isEqual(to: sent[1]))
        // A second one with the same words is another wish.
        #expect(await file.addTask("问", due: nil) == nil)
        #expect(projects.asked("investment_write").last?["request"] as? String != sent[0]["request"] as? String)
    }

    @Test func aReviewStartsFromTheLatestVersion() async throws {
        let (_, _, file) = try await file()
        projects.get { _ in answer([thesis(5, 1)]) }
        await file.load()
        // What was refused was not stored. The latest version comes at once.
        projects.write { _ in .refusal(409, "revision_conflict") }
        projects.get { _ in answer([thesis(7, 2, "partial")]) }
        #expect(await file.review(try #require(file.contents?.judgements[0]), status: "supported", next: nil, reason: "因为")?.contains("别处") == true)
        #expect(file.contents?.judgements[0].rev == 2)
        projects.write { _ in .value(["id": "p", "rev": 9]) }
        #expect(await file.review(try #require(file.contents?.judgements[0]), status: "supported", next: "2026-05-01", reason: "因为") == nil)
        let change = try #require((projects.asked("investment_write").last?["changes"] as? [[String: Any]])?.first)
        #expect(change["base"] as? Int == 2)
        // Everything else stays, only the reminder is not the reason of this review.
        #expect(Set((change["data"] as? [String: Any] ?? [:]).keys) == ["statement", "status", "owner", "nextReview", "conditions", "reason"])
        #expect(await file.review(try #require(file.contents?.judgements[0]), status: "refuted", next: "2026-05-01", reason: "因为") == nil)
        let last = try #require((projects.asked("investment_write").last?["changes"] as? [[String: Any]])?.first?["data"] as? [String: Any])
        #expect(last["nextReview"] == nil)
    }

    /// The first answer was lost, but the review was stored. The page shows the new version already when the person tries again.
    @Test func aStoredReviewIsNotMadeTwice() async throws {
        let (_, _, file) = try await file()
        projects.get { _ in answer([thesis(5, 1)]) }
        await file.load()
        projects.write { _ in .lost }
        #expect(await file.review(try #require(file.contents?.judgements[0]), status: "supported", next: nil, reason: "因为") != nil)
        projects.get { _ in answer([thesis(6, 2, "supported")]) }
        await file.load()
        projects.write { _ in .value(["id": "p", "rev": 9]) }
        #expect(await file.review(try #require(file.contents?.judgements[0]), status: "supported", next: nil, reason: "因为") == nil)
        var sent = projects.asked("investment_write")
        #expect(NSDictionary(dictionary: sent[0]).isEqual(to: sent[1]))
        // Lost once more, and others changed it several times since. Then the same words are a new review.
        projects.write { _ in .lost }
        #expect(await file.review(try #require(file.contents?.judgements[0]), status: "partial", next: nil, reason: "又") != nil)
        projects.get { _ in answer([thesis(9, 5, "challenged")]) }
        await file.load()
        #expect(await file.review(try #require(file.contents?.judgements[0]), status: "partial", next: nil, reason: "又") != nil)
        sent = projects.asked("investment_write")
        #expect((sent[3]["changes"] as? [[String: Any]])?.first?["base"] as? Int == 5)
    }

    @Test func aRefusedChangeAsksWhetherTheProjectIsStillOpen() async throws {
        let (_, _, file) = try await file()
        projects.get { _ in answer([thesis(5, 1)]) }
        await file.load()
        // Only this change is not theirs, so the project stays.
        projects.write { _ in .refusal(403, "not_responsible") }
        #expect(await file.addTask("问", due: nil)?.contains("责任人") == true)
        #expect(file.contents?.judgements.count == 1)
        // The person takes part no more.
        projects.write { _ in .refusal(404, "not_found") }
        projects.get { _ in .refusal(404, "not_found") }
        #expect(await file.addTask("问", due: nil) != nil)
        #expect(file.contents == nil && file.isGone)
    }

    @Test func rightsFollowTheProject() async throws {
        let (_, _, file) = try await file()
        let tasks = [record("task", "a", 6, ["question": "甲", "owner": "other", "blocking": true, "state": "open"]), record("task", "b", 7, ["question": "乙", "owner": "other", "blocking": false, "state": "open"])]
        projects.get { _ in answer([thesis(5, 1, owner: "other")] + tasks, project: Projects.project("p", access: "edit", lead: "other")) }
        await file.load()
        var now = try #require(file.contents)
        #expect(!file.mayReview(now.judgements[0]) && now.tasks.map(file.mayClose) == [false, true])
        projects.get { _ in answer([], project: Projects.project("p", access: "read")) }
        await file.load()
        now = try #require(file.contents)
        #expect(!now.project.isOpen && !file.mayReview(now.judgements[0]) && now.tasks.map(file.mayClose) == [false, false])
    }

    @Test func twoWishesAtOnceKeepTheirRequests() async throws {
        let (_, _, file) = try await file()
        projects.get { _ in answer([thesis(5, 1)]) }
        await file.load()
        projects.write { "\((($0["changes"] as? [[String: Any]])?.first?["data"] as? [String: Any])?["question"] ?? "")" == "甲" ? .lost : .value(["id": "p", "rev": 9]) }
        async let one = file.addTask("甲", due: nil)
        async let two = file.addTask("乙", due: nil)
        let (first, second) = await (one, two)
        #expect(first != nil && second == nil)
    }

    @Test func aLockedFigureShowsNothing() async throws {
        let (_, _, file) = try await file()
        projects.get { _ in
            answer([record("metric", "m", 1, ["name": "占比", "unit": "%", "scope": "consolidated", "span": "single"]),
                    record("observation", "o", 2, ["metric": "m", "kind": "actual", "value": "7", "confirmed": true, "period": ["type": "year", "year": 2025, "n": 1, "end": "2025-12-31"]]),
                    record("observation", "n", 3, ["metric": "m", "kind": "actual", "value": "6", "confirmed": false, "feed": ["x": 1], "period": ["type": "year", "year": 2024, "n": 1, "end": "2024-12-31"]])])
        }
        await file.load()
        let now = try #require(file.contents), figure = now.figures[0], year = ResearchPeriod(type: "year", year: 2025, number: 1)
        #expect(figure.values.map(now.value) == ["依据的材料你无权查看", "6%"] && figure.values.map(now.period) == ["2025年", "2024年"])
        var entry = ResearchFile.Entry(period: year)
        (entry.metric, entry.value, entry.old, entry.correction) = (figure.metric, "8", now.figure(figure.metric, year), "改")
        #expect(await file.add(entry)?.contains("无权查看") == true)
        entry = ResearchFile.Entry(period: year)
        (entry.name, entry.unit, entry.value) = ("新", "%", "007")
        #expect(await file.add(entry) != nil)
        (entry.name, entry.value) = ("占比", "7")
        #expect(await file.add(entry)?.contains("同名") == true)
        #expect(projects.asked("investment_write").isEmpty)
        let before = year.stepped(-1)
        entry = ResearchFile.Entry(period: before)
        (entry.metric, entry.value, entry.old) = (figure.metric, "+1,234.5", now.figure(figure.metric, before))
        #expect(await file.add(entry)?.contains("更正原因") == true)
        entry.correction = "笔误"
        #expect(await file.add(entry) == nil)
        let change = try #require((projects.asked("investment_write").last?["changes"] as? [[String: Any]])?.first), data = try #require(change["data"] as? [String: Any])
        #expect(change["id"] as? String == "n" && data["value"] as? String == "1234.5" && data["correction"] as? String == "笔误" && data["feed"] == nil)
    }

    // MARK: Words of an article

    private nonisolated static let body = "😀一二一\n\n重复\n\n重复\n\n有 **重点** 的"

    private func connected(owner: String = "owner") async throws -> (ResearchFile, Research, ReaderPage) {
        await service.set {
            $0.documents["d"] = ["kind": "doc", "id": "d", "title": "文章", "rev": 3, "updated": 1, "body": Self.body, "summary": "", "section": "body", "paragraph": 0, "marks": [], "version": 0, "owner": owner]
        }
        let (session, research, file) = try await file()
        let page = try #require(session.connection).page(kind: .doc, id: "d", title: "文章", updated: 1)
        await page.open()
        return (file, research, page)
    }

    private func excerpt(_ page: ReaderPage, _ blocks: ClosedRange<Int>, _ range: Range<Int>? = nil) throws -> ResearchExcerpt {
        let parts = page.current[blocks].map { block -> RunMap.Part in
            guard case .paragraph(let text) = block.kind else { return RunMap.Part(path: [block.id], range: 0..<1) }
            return RunMap.Part(path: [block.id], range: range ?? 0..<ArticleText.plain(text).unicodeScalars.count)
        }
        return try #require(page.excerpt(parts, in: .body))
    }

    @Test func placesAreCountedAsOnTheService() async throws {
        let (_, _, page) = try await connected(), text = InvestmentText(body: Self.body)
        #expect(try excerpt(page, 0...0, 2..<3).words == "二")
        #expect(text.quote(try #require(try excerpt(page, 0...0, 2..<3).place(in: text))) == "二")
        // The same words twice in the paragraph are told apart, and so are two paragraphs in the same text.
        #expect(try excerpt(page, 0...0, 3..<4).place(in: text)?["start"]?.integer == 3)
        #expect(try excerpt(page, 2...2).place(in: text)?["paragraph"]?.integer == 2)
        #expect(text.quote(try #require(try excerpt(page, 2...3).place(in: text))) == "重复\n\n有 **重点** 的")
        // Another text of the article: only what stands there once can be found.
        let other = InvestmentText(body: "新的开头\n\n" + Self.body)
        #expect(other.quote(try #require(try excerpt(page, 0...0, 2..<3).place(in: other))) == "二")
        #expect(try excerpt(page, 2...2).place(in: other) == nil)
        #expect(try excerpt(page, 0...0).place(in: InvestmentText(body: "别的")) == nil)
        #expect(try excerpt(page, 0...0).place(in: InvestmentText(body: "别的", summary: "😀一二一"))?.text("section") == "summary")
        // Written in other letters, which the service counts otherwise. So the whole paragraph is quoted.
        let decomposed = InvestmentText(body: "e\u{301}a"), place = ResearchExcerpt(words: "a", section: .body, paragraphs: ["\u{e9}a"], range: 0...0, exact: 1..<2).place(in: decomposed)
        #expect(place != nil && place?["start"] == nil)
        let passages = ResearchPassages(ResearchText(id: "m", title: "", body: Self.body, summary: ""), at: ["section": "body", "paragraph": 9])
        #expect(passages.parts.count == 4 && passages.quoted == nil)
        #expect(ResearchWords.place(["page": 2]) == "第2页" && ResearchWords.place(["section": "body", "paragraph": 2, "through": 3]) == "正文第3至4段")
    }

    @Test func anArticleGoesIntoAProjectOnce() async throws {
        let (file, research, page) = try await connected()
        let source = try #require(research.source(of: page)), chosen = try excerpt(page, 0...0, 2..<3)
        projects.get { _ in answer([thesis(5, 1)]) }
        #expect(await file.addEvidence(chosen, from: source, for: "t", relation: "supports", isTold: false) == nil)
        let first = try #require(projects.asked("investment_write").last), material = try #require(first["material"] as? [String: Any])
        #expect(Set(material.keys) == ["id", "source"] && (material["source"] as? [String: Any])?["rev"] as? Int == 3)
        let changes = try #require(first["changes"] as? [[String: Any]])
        #expect(changes.map { $0["type"] as? String } == ["evidence", "link"])
        // From now on the project has the text, and it is named by its number there.
        let known = ["id": "m", "digest": InvestmentText(body: Self.body).digest, "title": "文章", "readable": true] as [String: Any]
        let data = try #require(changes[0]["data"] as? [String: Any]).merging(["material": "m"]) { $1 }
        projects.get { _ in answer([thesis(5, 1), record("evidence", "x", 6, data), record("link", "l", 7, ["evidence": "x", "target": ["type": "thesis", "id": "t"], "relation": "supports"])], materials: [known]) }
        #expect(await file.addEvidence(chosen, from: source, for: "t", relation: "supports", isTold: false) == "这一处已经加入过。")
        #expect(await file.addEvidence(chosen, from: source, for: "t", relation: "opposes", isTold: false)?.contains("支持") == true)
        #expect(await file.addEvidence(try excerpt(page, 1...1), from: source, for: "t", relation: "opposes", isTold: false) == nil)
        let second = try #require(projects.asked("investment_write").last)
        #expect(second["material"] == nil && ((second["changes"] as? [[String: Any]])?.first?["data"] as? [String: Any])?["material"] as? String == "m")
        #expect(projects.asked("investment_write").count == 2)
        // A judgement that is gone, and a project that is only for reading.
        #expect(await file.addEvidence(chosen, from: source, for: "none", relation: "supports", isTold: false)?.contains("判断") == true)
        projects.get { _ in answer([], project: Projects.project("p", access: "read")) }
        #expect(await file.addEvidence(chosen, from: source, for: "t", relation: "context", isTold: false)?.contains("只能查看") == true)
    }

    /// Whoever takes part can read the whole article, so nobody may learn of them only afterwards.
    @Test func whoJoinedMeanwhileIsNamedFirst() async throws {
        let (file, research, page) = try await connected(), source = try #require(research.source(of: page)), chosen = try excerpt(page, 0...0)
        projects.get { _ in answer([thesis(5, 1)], others: ["b"]) }
        #expect(await file.addEvidence(chosen, from: source, for: "t", relation: "supports", isTold: false)?.contains("参与人") == true)
        #expect(projects.asked("investment_write").isEmpty && file.contents?.isShared == true)
        #expect(await file.addEvidence(chosen, from: source, for: "t", relation: "supports", isTold: true) == nil)
    }

    /// Due first, then by the next review. Only three projects are read.
    @Test func theFirstPageReadsThreeProjects() async throws {
        let (_, research, _) = try await file()
        projects.list(["a", "b", "c", "d"])
        let proofs = [record("evidence", "x", 7, ["material": "m"]), record("link", "l", 8, ["evidence": "x", "target": ["type": "thesis", "id": "t"], "relation": "supports"]),
                      record("evidence", "y", 9, ["material": "m"]), record("link", "k", 10, ["evidence": "y", "target": ["type": "thesis", "id": "t"], "relation": "opposes"])]
        projects.get { input in answer([thesis(6, 2)] + proofs, project: Projects.project(input["id"] as? String ?? "")) }
        await research.load()
        // Before anything was read, the judgement that is due is known already, but no numbers.
        #expect(research.lead?.isDue == true && research.lead?.statement == "判断" && research.lead?.supports == nil)
        #expect(research.outlines.count == 3 && research.outlines.allSatisfy { $0.judgements == nil && $0.day == "2026-01-02" })
        await research.loadFront()
        // The one that is due first, then the two that changed last.
        #expect(Set(projects.asked("investment_get").compactMap { $0["id"] as? String }) == ["a", "c", "d"])
        let lead = try #require(research.lead)
        #expect(lead.supports == 1 && lead.opposes == 1 && lead.evidence == [true, false] && lead.fresh == 2)
        #expect(research.outlines.allSatisfy { $0.judgements == 1 && $0.fresh == 2 } && !research.hasNoJudgement)
    }

    /// The card shows the two projects that changed last, and never the judgement that stands on the blue.
    @Test func theRecentProjectsAreThoseThatChangedLast() async throws {
        let (_, research, _) = try await file()
        projects.list(["a", "b"])
        let calm = record("thesis", "u", 7, rev: 2, ["statement": "另一个", "status": "pending", "owner": "owner", "nextReview": "2099-01-01"])
        projects.get { input in
            let id = input["id"] as? String ?? ""
            return answer(id == "b" ? [thesis(6, 2)] : [thesis(6, 2), calm], project: Projects.project(id))
        }
        await research.load()
        #expect(research.recent.map(\.project.id) == ["b", "a"] && research.recent.allSatisfy { $0.statement == nil && $0.judgements == nil })
        await research.loadFront()
        let lead = try #require(research.lead), recent = research.recent
        #expect(lead.project.id == "a" && lead.thesis == "t")
        // Where the only judgement of the other project is due, it is shown as such.
        #expect(recent[0].statement == "判断" && recent[0].state == .due)
        #expect(recent[1].statement == "另一个" && recent[1].state == .day("2099-01-01"))
    }

    /// Where the judgement on the blue is the only one, the numbers say what its project has.
    @Test func theOnlyJudgementIsNotShownTwice() async throws {
        let (_, research, _) = try await file()
        projects.list(["a"])
        projects.get { _ in answer([thesis(6, 2), record("evidence", "x", 7, ["material": "m"]), record("link", "l", 8, ["evidence": "x", "target": ["type": "thesis", "id": "t"], "relation": "supports"])], project: Projects.project("a")) }
        await research.load()
        await research.loadFront()
        let one = try #require(research.recent.first)
        #expect(one.statement == nil && one.judgements == 1 && one.evidence == 1 && one.state == .fresh(1))
    }

    /// What is new stands beside the judgement it belongs to.
    @Test func newEvidenceBelongsToItsJudgement() async throws {
        let (_, _, file) = try await file()
        let calm = record("thesis", "u", 7, rev: 2, ["statement": "另一个", "status": "pending", "owner": "owner", "nextReview": "2026-01-01"])
        projects.get { _ in answer([thesis(6, 2), calm, record("evidence", "x", 8, ["material": "m"]), record("link", "l", 9, ["evidence": "x", "target": ["type": "thesis", "id": "t"], "relation": "supports"])]) }
        await file.load()
        let all = try #require(file.contents), one = try #require(all.record("thesis", "t")), other = try #require(all.record("thesis", "u"))
        #expect(all.fresh(for: one) == 1 && all.fresh(for: other) == 0 && all.stirred?.id == "t" && all.next?.id == "u")
    }

    @Test func theThreadsStayInsideTheirPicture() {
        for evidence in [[], [true], [false, false, false, true, true, false, false, true]] {
            let picture = EvidenceThreads(evidence, width: 390, height: 92), all = picture.threads()
            #expect(picture.knots.count == min(6, evidence.count) && all.count == EvidenceThreads.count)
            #expect(all.allSatisfy { $0.allSatisfy { $0.y.isFinite && $0.y > -30 && $0.y < 122 } })
        }
        #expect(EvidenceThreads([true], width: 0, height: 0).threads().isEmpty)
    }

    @Test func aStoredTextReadsWithoutItsSigns() {
        #expect(ResearchPassages.plain("> **一**句引用\n") == "一句引用")
        #expect(ResearchPassages.plain("```python\ndef a():\n    return 1\n```") == "def a():\n    return 1")
        #expect(ResearchPassages.plain("| 平台 | 状态 |\n|---|---|\n| iPhone | **可用** |") == "平台，状态\niPhone，可用")
    }

    /// Otherwise an open page would wait for ever.
    @Test func anOpenProjectSaysWhyItIsEmpty() async throws {
        let (_, research, file) = try await file()
        projects.get { _ in answer([thesis(5, 1)]) }
        await file.load()
        await service.set { $0.answering = { _, _ in .refusal(403, "read_only") } }
        await research.load()
        #expect(file.contents == nil && file.problem != nil && research.projects == nil && research.problem != nil)
    }

    @Test func onlyOwnArticlesCanGoIn() async throws {
        let (_, research, page) = try await connected(owner: "other")
        #expect(page.document != nil && research.source(of: page) == nil)
    }

    @Test func periods() {
        #expect(["year", "half", "quarter", "month"].map { ResearchPeriod.last($0, before: "2026-02-10").title } == ["2025年", "2025年下半年", "2025年第4季度", "2026年1月"])
        #expect(ResearchPeriod(type: "month", year: 2026, number: 1).stepped(1).field.text("end") == "2026-02-28")
        #expect(ResearchPeriod(type: "month", year: 2028, number: 2).field.text("end") == "2028-02-29")
        #expect(ResearchPeriod(type: "quarter", year: 2025, number: 1).stepped(-1) == ResearchPeriod(type: "quarter", year: 2024, number: 4))
    }
}
