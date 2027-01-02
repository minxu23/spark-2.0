import Foundation
import Observation
import SparkCore

/// What one project holds, sorted for the pages that show it.
public struct ResearchContents: Sendable {
    /// Evidence for or against something.
    public struct Proof: Identifiable, Sendable {
        public let link, evidence: InvestmentRecord
        /// Nil when the person may not see it.
        public let material: ResearchMaterial?
        public var id: String { link.id }
        public var relation: String { link.text("relation") }
        public var position: InvestmentValue? { evidence.data?["position"] }
    }

    public struct Figure: Identifiable, Sendable {
        public let metric: InvestmentRecord
        /// The latest ones first.
        public let values: [InvestmentRecord]
        public var id: String { metric.id }
    }

    /// Something with a date.
    public struct Day: Identifiable, Sendable {
        public let date, title, kind: String
        public let record: InvestmentRecord
        public let isDue: Bool
        public var id: String { record.key }
    }

    /// The two versions of a record that the phone and the Mac each changed.
    public struct Clash: Identifiable, Sendable {
        public let versions: [InvestmentRecord]
        /// Set when one side changed it more often. Then the first version is the one that no longer shows.
        public var overtaken: ResearchOvertaken?
        public var id: String { versions[0].key }
    }

    /// Those that the person can settle here.
    public let clashes: [Clash]
    public let project: ResearchProject
    /// The day at the place of the project.
    public let today: String
    /// Those that wait for a review first, then the ones changed last.
    public let judgements: [InvestmentRecord]
    /// The judgement that somebody reviewed last. The first version says only that it was written.
    public let confirmed: InvestmentRecord?
    /// What came or changed since then.
    public let news: [String]
    /// Those that are open.
    public let tasks: [InvestmentRecord]
    public let diary: [InvestmentRecord]
    public let reports: [InvestmentRecord]
    public let figures: [Figure]
    public let days: [Day]
    public let people: [String: String]
    let records: [String: InvestmentRecord]
    private let materials: [String: ResearchMaterial]
    private let proofs: [String: [Proof]]
    private let locked: Set<String>

    init(_ page: ResearchPage, _ records: [String: InvestmentRecord]) {
        let today = page.today ?? ""
        clashes = (page.conflicts ?? []).compactMap { versions in
            ["thesis", "evidence", "link", "task", "metric", "observation"].contains(versions.first?.type ?? "") ? Clash(versions: versions) : nil
        } + (page.overtaken ?? []).map { Clash(versions: [$0.lost, $0.current], overtaken: $0) }
        (project, self.today, self.records, locked) = (page.project, today, records, Set(page.locked ?? []))
        let all = Dictionary((page.materials ?? []).map { ($0.id, $0) }) { $1 }
        materials = all
        people = Dictionary((page.members ?? []).filter { $0.active != false }.map { ($0.member, $0.name ?? "") }) { $1 }
        let current = Dictionary(grouping: records.values.filter { $0.data != nil }, by: \.type)
        func latest(_ type: String) -> [InvestmentRecord] { (current[type] ?? []).sorted { $0.seq > $1.seq } }

        let theses = latest("thesis")
        func order(_ thesis: InvestmentRecord) -> Int { Self.isDue(thesis, today) ? 0 : Self.isActive(thesis) ? 1 : 2 }
        judgements = (0...2).flatMap { rank in theses.filter { order($0) == rank } }
        let confirmed = theses.first { $0.rev > 1 }
        self.confirmed = confirmed
        news = confirmed.map { one in
            ResearchWords.types.compactMap { type in
                let count = (current[type.id] ?? []).count(where: { $0.seq > one.seq })
                return count == 0 ? nil : "\(count)项\(type.name)"
            }
        } ?? []
        let tasks = latest("task").filter { $0.text("state") == "open" }.sorted { (Self.day($0, "due"), $0.seq) < (Self.day($1, "due"), $1.seq) }
        self.tasks = tasks
        diary = latest("decision").filter { $0.text("kind") == "diary" }
        reports = latest("report").sorted { ($0.text("asOf"), $0.seq) > ($1.text("asOf"), $1.seq) }
        let values = Dictionary(grouping: latest("observation").filter { $0.text("kind") == "actual" }) { $0.text("metric") }
        figures = latest("metric").reversed().map { metric in
            Figure(metric: metric, values: (values[metric.id] ?? []).sorted { ($0.data?["period"]?.text("end") ?? "", $0.seq) > ($1.data?["period"]?.text("end") ?? "", $1.seq) })
        }

        let late = Set((page.due ?? []).map { $0.type + ":" + $0.id })
        func day(_ record: InvestmentRecord, _ date: String, _ title: String, _ kind: String) -> Day? {
            record.text(date).isEmpty ? nil : Day(date: record.text(date), title: record.text(title), kind: kind, record: record, isDue: late.contains(record.key))
        }
        let events = latest("event").filter { !["cancelled", "occurred"].contains($0.text("status")) }.compactMap { day($0, "date", "title", "事件，" + ResearchWords.event($0.text("status"))) }
        days = (events + theses.filter(Self.isActive).compactMap { day($0, "nextReview", "statement", "复核判断") } + tasks.compactMap { day($0, "due", "question", "待办") })
            .sorted { ($0.date, $0.record.seq) < ($1.date, $1.record.seq) }

        proofs = Dictionary(grouping: latest("link").compactMap { link -> (String, Proof)? in
            guard let target = link.data?["target"], let evidence = records["evidence:" + link.text("evidence")], evidence.data != nil else { return nil }
            return (target.text("type") + ":" + target.text("id"), Proof(link: link, evidence: evidence, material: all[evidence.text("material")]))
        }, by: \.0).mapValues { $0.map(\.1) }
    }

    private static func day(_ record: InvestmentRecord, _ field: String) -> String { record.text(field).isEmpty ? "9999" : record.text(field) }
    private static func isActive(_ thesis: InvestmentRecord) -> Bool { !ResearchWords.isSettled(thesis.text("status")) }
    private static func isDue(_ thesis: InvestmentRecord, _ today: String) -> Bool { isActive(thesis) && !thesis.text("nextReview").isEmpty && thesis.text("nextReview") <= today }

    public func isActive(_ thesis: InvestmentRecord) -> Bool { Self.isActive(thesis) }
    public func isDue(_ thesis: InvestmentRecord) -> Bool { Self.isDue(thesis, today) }
    public func record(_ type: String, _ id: String) -> InvestmentRecord? { records[type + ":" + id].flatMap { $0.data == nil ? nil : $0 } }
    public func proofs(of thesis: String) -> [Proof] { proofs["thesis:" + thesis] ?? [] }
    public func material(_ id: String) -> ResearchMaterial? { materials[id] }
    func material(digest: String) -> ResearchMaterial? { materials.values.filter { $0.readable && $0.digest == digest }.min { $0.id < $1.id } }
    var readable: Set<String> { Set(materials.values.filter(\.readable).map(\.id)) }

    /// What one of two versions says, in the lines that the person compares.
    public func words(of version: InvestmentRecord) -> [String] {
        guard version.data != nil else { return ["删掉了这一条"] }
        let lines: [String]
        switch version.type {
        case "thesis":
            lines = [version.text("statement"), ResearchWords.status(version.text("status")), version.text("nextReview").isEmpty ? "" : "下次复核" + version.text("nextReview"), version.text("reason")]
        case "task":
            lines = [version.text("question"), version.text("state") == "closed" ? "已完成" : "未完成", version.text("due"), version.text("closing")]
        case "observation": lines = [value(version), period(version)]
        case "metric": lines = [version.text("name"), version.text("unit")]
        case "link": lines = [ResearchWords.relation(version.text("relation"))]
        default: lines = [ResearchWords.place(version.data?["position"])]
        }
        return lines.filter { !$0.isEmpty }
    }

    public func name(_ member: String) -> String { people[member].flatMap { $0.isEmpty ? nil : $0 } ?? "已离开的参与人" }
    /// Others read what is put into the project.
    public var isShared: Bool { people.count > 1 }

    public func isLocked(_ figure: InvestmentRecord) -> Bool { locked.contains(figure.id) }
    /// The value as it may be shown.
    public func value(_ figure: InvestmentRecord) -> String {
        if isLocked(figure) { return "依据的材料你无权查看" }
        if !figure.text("missing").isEmpty { return ResearchWords.missing(figure.text("missing")) }
        let unit = record("metric", figure.text("metric"))?.text("unit") ?? ""
        return figure.text("value") + (unit == "%" || unit.first?.isASCII != true ? unit : " " + unit)
    }
    public func period(_ figure: InvestmentRecord) -> String { ResearchPeriod(figure.data?["period"])?.title ?? "" }

    /// The figure that the project has for this period already. A second one would be refused, so it is corrected.
    public func figure(_ metric: InvestmentRecord, _ period: ResearchPeriod) -> InvestmentRecord? {
        func says(_ record: InvestmentRecord, _ field: String) -> String { record.text(field).isEmpty ? metric.text(field) : record.text(field) }
        return figures.first { $0.id == metric.id }?.values.first {
            ResearchPeriod($0.data?["period"]) == period && says($0, "scope") == metric.text("scope") && says($0, "span") == metric.text("span")
        }
    }

    /// Only the lead and whoever is responsible may review a judgement or close a task that blocks.
    public func mayReview(_ record: InvestmentRecord, as member: String) -> Bool { project.isOpen && (project.lead == member || record.text("owner") == member) }
    public func mayClose(_ task: InvestmentRecord, as member: String) -> Bool { task.data?["blocking"]?.flag == true ? mayReview(task, as: member) : project.isOpen }
}

/// One project that is open.
@MainActor @Observable public final class ResearchFile: Identifiable {
    public nonisolated let id: String
    public private(set) var contents: ResearchContents?
    public private(set) var loading = false
    public private(set) var problem: String?
    /// It is not there for this person any more.
    public private(set) var isGone = false
    /// The last read was refused, so nothing of the project is to be shown.
    public private(set) var isHidden = false

    @ObservationIgnored private(set) weak var research: Research?
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var view: String?
    /// The number of the last change that came.
    @ObservationIgnored private var seen = 0
    @ObservationIgnored private var texts = [(id: String, text: ResearchText)]()
    /// On their way. Several proofs may quote one text.
    @ObservationIgnored private var fetches = [String: Task<(text: ResearchText?, problem: String?), Never>]()
    // One after the other, so whoever waited has the latest, and no change overtakes another.
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<String?, Never>?

    init(_ id: String, of research: Research) { (self.id, self.research) = (id, research) }

    public func mayReview(_ record: InvestmentRecord) -> Bool { contents?.mayReview(record, as: research?.me(id) ?? "") == true }
    public func mayClose(_ task: InvestmentRecord) -> Bool { contents?.mayClose(task, as: research?.me(id) ?? "") == true }

    // MARK: Reading

    /// Reads what came since the last time.
    public func load() async {
        let before = reading
        let task = Task {
            await before?.value
            await read()
        }
        reading = task
        await task.value
    }

    private func read() async {
        guard let connection = research?.live(id) else { return }
        let mine = round
        (loading, problem) = (true, nil)
        do {
            var records = contents?.records ?? [:], since = seen, shown = view, after: Int?, tries = 0
            var last: ResearchPage
            while true {
                let answer = try await connection.client.research(id, since: since, after: after, view: since > 0 ? shown : nil)
                guard mine == round, research?.live(id) != nil else { return }
                last = answer.page
                if after != nil, last.reset == true || last.view != shown {
                    // What this person may see changed in the middle.
                    tries += 1
                    guard tries <= 3 else { throw ReadingProblem.lost }
                    (records, since, after) = ([:], 0, nil)
                    continue
                }
                if last.reset == true { (records, since) = ([:], 0) }
                shown = last.view
                for record in answer.records where records[record.key].map({ $0.rev <= record.rev }) ?? true { records[record.key] = record }
                guard let next = last.next else { break }
                guard next > after ?? since else { throw ReadingProblem.unreadable }
                after = next
            }
            let (page, all) = (last, records)
            let new = await Task.detached { ResearchContents(page, all) }.value
            guard mine == round, research?.live(id) != nil else { return }
            (view, seen) = (shown, all.values.map(\.seq).max() ?? 0)
            texts.removeAll { !new.readable.contains($0.id) }
            (contents, loading, isGone, isHidden) = (new, false, false, false)
        } catch {
            guard mine == round, research?.live(id) != nil else { return }
            let problem = error as? ReadingProblem
            if problem?.hidesContent == true { close(); isHidden = true }
            if case .refused(404, _) = problem { isGone = true }
            (loading, self.problem) = (false, Research.message(error))
            await connection.session?.check(error, from: connection)
        }
    }

    func close(isGone: Bool = false, problem reason: String? = nil) {
        round += 1
        (seen, view, texts, fetches, lost) = (0, nil, [], [:], [:])
        (contents, loading, self.isGone) = (nil, false, isGone)
        problem = isGone ? "这个项目不可用，它可能已归档，或你已不再参与。" : reason
    }

    /// The text of a material as it was put into the project.
    public func text(_ material: String) async -> (text: ResearchText?, problem: String?) {
        if let known = texts.first(where: { $0.id == material }) { return (known.text, nil) }
        if let fetch = fetches[material] { return await fetch.value }
        let fetch = Task { await fetch(material) }
        fetches[material] = fetch
        defer { if fetches[material] == fetch { fetches[material] = nil } }
        return await fetch.value
    }

    private func fetch(_ material: String) async -> (text: ResearchText?, problem: String?) {
        guard let connection = research?.live(id) else { return (nil, Research.gone) }
        let mine = round
        do {
            let text = try await connection.client.researchText(id, material: material)
            // It was taken away while it was on its way.
            guard mine == round, research?.live(id) != nil else { return (nil, Research.gone) }
            guard contents?.material(material)?.readable != false else { return (nil, "原文已撤回。") }
            texts.removeAll { $0.id == material }
            texts = [(material, text)] + texts.prefix(5)
            return (text, nil)
        } catch {
            await connection.session?.check(error, from: connection)
            if case .refused(404, _) = error as? ReadingProblem { return (nil, "这份材料不可用，或你无权查看。") }
            return (nil, Research.message(error))
        }
    }

    /// The words that a proof stands for. Empty when they cannot be read, and never a similar passage instead.
    public func quote(_ proof: ResearchContents.Proof) async -> String {
        guard let material = proof.material else { return "" }
        guard material.readable else { return material.excerpts?[proof.evidence.id] ?? "" }
        guard let position = proof.position, let text = await text(material.id).text else { return "" }
        return await Task.detached { InvestmentText(body: text.body, summary: text.summary).quote(position) ?? "" }.value
    }

    // MARK: Changes

    private struct Sending: Sendable {
        let request: String
        let changes: [ResearchChange]
        let material: InvestmentValue?
    }

    /// Sent without an answer, by what was wanted. The same content goes out again as it was, and the service stores it once.
    @ObservationIgnored private var lost = [String: Sending]()

    /// Returns what went wrong. It goes on when the page that asked has closed.
    private func write(_ what: String..., material: InvestmentValue? = nil, changes: [ResearchChange]) async -> String? {
        let what = what.joined(separator: "\0"), new = Sending(request: UUID().uuidString, changes: changes, material: material), before = writing
        let task = Task { () -> String? in
            _ = await before?.value
            return await send(what, new)
        }
        writing = task
        return await task.value
    }

    private func send(_ what: String, _ new: Sending) async -> String? {
        guard let connection = research?.live(id) else { return Research.gone }
        // Somebody changed it since, and the person has seen that. So this is another wish with the same words.
        let earlier = lost[what].flatMap { one in zip(new.changes, one.changes).allSatisfy { $0.base <= $1.base + 1 } ? one : nil }
        let sending = earlier ?? new
        lost[what] = sending
        do {
            try await connection.writer.writeResearch(id, request: sending.request, changes: sending.changes, material: sending.material)
            lost[what] = nil
        } catch {
            if !Research.isUncertain(error) { lost[what] = nil }
            await connection.session?.check(error, from: connection)
            if case .refused(let status, let reason) = error as? ReadingProblem {
                // Whether the project is still open to this person, the service says again.
                if status == 409 || [403, 404].contains(status) && !["not_responsible", "read_only", "not_owner"].contains(reason) { await load() }
            }
            return Research.message(error)
        }
        await load()
        // The lists name what is due.
        if Research.isOnPhone(id) { await research?.readPhone() } else { await research?.load() }
        return nil
    }

    private static func words(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// What is wrong with words that somebody typed.
    private static func fault(_ text: String, _ name: String, _ limit: Int) -> String? {
        if !SparkText.hasVisibleText(text) { return "请填写\(name)。" }
        return words(text).unicodeScalars.count > limit ? "\(name)最多\(limit)字。" : nil
    }

    /// Keeps the status, the next day and the reason of a review together. Everything else stays as this version has it.
    public func review(_ thesis: InvestmentRecord, status: String, next: String?, reason: String) async -> String? {
        if let fault = Self.fault(reason, "理由", 2000) { return fault }
        guard let data = thesis.data else { return "这条判断已被删除。" }
        let next = ResearchWords.isSettled(status) ? nil : next
        // The reminder that led here is not the reason of this review.
        let new = data.setting("signal", nil).setting("status", .text(status)).setting("reason", .text(Self.words(reason))).setting("nextReview", next.map { .text($0) })
        return await write("review", thesis.id, status, next ?? "", Self.words(reason), changes: [ResearchChange(type: "thesis", id: thesis.id, base: thesis.rev, data: new)])
    }

    public func addJudgement(_ statement: String, next: String?) async -> String? {
        if let fault = Self.fault(statement, "判断", 2000) { return fault }
        let data: InvestmentValue = ["statement": .text(Self.words(statement)), "status": "pending", "owner": .text(research?.me(id) ?? "")]
        return await write("thesis", next ?? "", Self.words(statement), changes: [ResearchChange(type: "thesis", data: data.setting("nextReview", next.map { .text($0) }))])
    }

    public func addTask(_ question: String, due: String?) async -> String? {
        if let fault = Self.fault(question, "待办", 2000) { return fault }
        let data: InvestmentValue = ["question": .text(Self.words(question)), "owner": .text(research?.me(id) ?? ""), "blocking": false, "state": "open"]
        return await write("task", due ?? "", Self.words(question), changes: [ResearchChange(type: "task", data: data.setting("due", due.map { .text($0) }))])
    }

    /// Keeps this one of two versions, as the Mac does. The other stays in the log.
    public func settle(_ version: InvestmentRecord, of clash: ResearchContents.Clash) async -> String? {
        guard let over = clash.overtaken else { return await write(version, base: version.rev) }
        // What shows now stays, and nothing has to be written.
        if version != over.current, let problem = await write(version, base: over.current.rev) { return problem }
        do { try await research?.session?.library?.studies.settled(id, record: clash.id) } catch { return Research.message(error) }
        await load()
        return nil
    }

    private func write(_ version: InvestmentRecord, base: Int) async -> String? {
        let note = InvestmentValue.text("手机和Mac都改过，对照后保留这一版。")
        var data = version.data
        if version.type == "thesis" { data = data?.setting("reason", note) }
        if version.type == "observation" { data = data?.setting("correction", note) }
        // Both versions say the same number. Which one was chosen tells them apart.
        let chosen = (try? JSONEncoder().encode(version)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return await write("settle", version.key, chosen, changes: [ResearchChange(type: version.type, id: version.id, base: base, data: data ?? .null)])
    }

    public func closeTask(_ task: InvestmentRecord, result: String) async -> String? {
        if let fault = Self.fault(result, "处理结果", 2000) { return fault }
        guard let data = task.data else { return "这条待办已被删除。" }
        let new = data.setting("state", "closed").setting("closing", .text(Self.words(result)))
        return await write("close", task.id, Self.words(result), changes: [ResearchChange(type: "task", id: task.id, base: task.rev, data: new)])
    }

    public func addDiary(_ reason: String, action: String) async -> String? {
        if let fault = Self.fault(reason, "内容", 8000) { return fault }
        return await write("diary", action, Self.words(reason), changes: [ResearchChange(type: "decision", data: ["kind": "diary", "action": .text(action), "reason": .text(Self.words(reason))])])
    }

    /// What somebody typed into the page for figures.
    public struct Entry: Sendable {
        /// Nil for a new one, which `name` and `unit` describe.
        public var metric: InvestmentRecord?
        public var name = "", unit = "", value = ""
        public var period: ResearchPeriod
        public var isChecked = false
        /// The figure that the page showed for this period, and why it is wrong.
        public var old: InvestmentRecord?
        public var correction = ""

        public init(period: ResearchPeriod) { self.period = period }
    }

    /// Stores a figure, together with its metric when that is new.
    public func add(_ entry: Entry) async -> String? {
        guard let contents else { return problem ?? Research.gone }
        let name = Self.words(entry.name), unit = Self.words(entry.unit), correction = Self.words(entry.correction)
        var number = entry.value.filter { !$0.isWhitespace && $0 != "," && $0 != "，" }.replacingOccurrences(of: "−", with: "-")
        if number.hasPrefix("+") { number.removeFirst() }
        if entry.metric == nil {
            guard Research.isLine(name, 120) else { return "请填写指标名称，最多120字。" }
            guard Research.isLine(unit, 40) else { return "请填写单位，例如 % 或 亿元。" }
            // After a lost answer the metric may be there already, because this page made it.
            if !lost.keys.contains(where: { $0.hasPrefix("figure\0\0\(name)\0") }), contents.figures.contains(where: { $0.metric.text("name") == name }) { return "已有同名的指标，请直接选择它。" }
        }
        guard number.wholeMatch(of: /-?(0|[1-9][0-9]{0,23})(\.[0-9]{1,12})?/) != nil else { return "数值只填数字，单位写在单位一栏。" }
        let old = entry.old
        if let old {
            if contents.isLocked(old) { return "依据的材料你无权查看，不能更正这个数值。" }
            if let fault = Self.fault(correction, "更正原因", 2000) { return fault }
        }
        let made = entry.metric == nil ? ResearchChange(type: "metric", data: ["name": .text(name), "unit": .text(unit), "scope": "consolidated", "span": "single"]) : nil
        var data = (old?.data ?? [:]).setting("missing", nil).setting("feed", nil)
        data = data.setting("metric", .text(entry.metric?.id ?? made?.id ?? "")).setting("period", old?.data?["period"] ?? entry.period.field).setting("kind", "actual")
            .setting("value", .text(number)).setting("confirmed", .bool(entry.isChecked))
        if old != nil { data = data.setting("correction", .text(correction)) }
        let change = old.map { ResearchChange(type: "observation", id: $0.id, base: $0.rev, data: data) } ?? ResearchChange(type: "observation", data: data)
        return await write("figure", entry.metric?.id ?? "", name, unit, number, entry.period.title, String(entry.isChecked), correction, old?.id ?? "", changes: [made, change].compactMap { $0 })
    }

    /// Quotes a passage of an own article for or against a judgement. The service copies the article into the project itself,
    /// so all who take part can read it from then on. `isTold` says that the person knows of them.
    ///
    /// A project of this phone keeps the text itself. `own` is the text on the screen, when it is not one of the phone's library.
    public func addEvidence(_ excerpt: ResearchExcerpt, from source: ShelfItem.Key, own: ReaderDocument? = nil, for thesis: String, relation: String, isTold: Bool) async -> String? {
        await Task { await gather(excerpt, source, own, thesis, relation, isTold) }.value
    }

    private func gather(_ excerpt: ResearchExcerpt, _ source: ShelfItem.Key, _ own: ReaderDocument?, _ thesis: String, _ relation: String, _ isTold: Bool) async -> String? {
        let what = ["evidence", source.name, excerpt.id.uuidString, thesis, relation]
        // Without the latest state the same article would be put in again.
        await load()
        guard let connection = research?.live(id) else { return Research.gone }
        guard let contents, problem == nil else { return problem ?? Research.gone }
        guard contents.project.isOpen else { return "你在这个项目里只能查看。" }
        // Somebody joined while the form was open. Then it says so now, and the person decides again.
        guard isTold || !contents.isShared else { return "项目刚有其他参与人加入，他们可以阅读这篇文章的全文。请确认后再加入。" }
        guard contents.record("thesis", thesis) != nil else { return "这条判断已被删除，请重新选择。" }
        // It may be there already, so it goes out as it was. Who takes part was checked above, because it may also not be there.
        if let sending = lost[what.joined(separator: "\0")] {
            return await write(what[0], what[1], what[2], what[3], what[4], material: sending.material, changes: sending.changes)
        }
        let document: ReaderDocument
        if let own { document = own } else {
            do { document = try await connection.client.reader(kind: source.kind, id: source.id) } catch {
                await connection.session?.check(error, from: connection)
                return MobileSession.message(error)
            }
        }
        guard research?.live(id) != nil else { return Research.gone }
        let (found, digest) = await Task.detached {
            let text = InvestmentText(body: document.body, summary: document.summary)
            return (excerpt.place(in: text), text.digest)
        }.value
        guard let place = found else { return "服务上的这一篇和手机上的不一样，找不到这一段。请等同步完成后再试。" }
        let known = contents.material(digest: digest)
        if let known, let twin = contents.proofs(of: thesis).first(where: { $0.material?.id == known.id && $0.position == place }) {
            return twin.relation == relation ? "这一处已经加入过。" : "这一处已作为「\(ResearchWords.relation(twin.relation))」加入过。"
        }
        let material = known?.id ?? UUID().uuidString
        // The kind of source is not asked for on the phone. An article is somebody else's account.
        let evidence = ResearchChange(type: "evidence", data: ["material": .text(material), "position": place, "nature": "third"])
        let link = ResearchChange(type: "link", data: ["evidence": .text(evidence.id), "target": ["type": "thesis", "id": .text(thesis)], "relation": .text(relation)])
        // A service copies the article itself. The phone is handed the text.
        let content: InvestmentValue = Research.isOnPhone(id)
            ? ["id": .text(material), "title": .text(document.title), "text": .text(document.body), "summary": .text(document.summary),
               "resource": .text("\(source.kind.rawValue):\(source.id)"), "rev": .int(document.rev)]
            : ["id": .text(material), "source": ["kind": .text(source.kind.rawValue), "id": .text(source.id), "rev": .int(document.rev)]]
        let new: InvestmentValue? = known != nil ? nil : content
        return await write(what[0], what[1], what[2], what[3], what[4], material: new, changes: [evidence, link])
    }
}
