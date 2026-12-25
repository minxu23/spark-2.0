import Foundation

/// Independent review and committee memos. Mirrors investment_review.py and the review rules in investment_rules.py.
public struct InvestmentTally: Codable, Equatable, Sendable {
    public let people: Int
    /// One model in several roles counts once.
    public let models: Int
    /// People and models per conclusion.
    public let stances: [String: [Int]]
    public let evidence: Int
    /// Passages from one publication are one source.
    public let sources: Int
    /// Opinions of a model that came after the round had opened. They aren't counted.
    public let late: [String]
    /// How many of those asked to object have submitted, and how many were asked. Nil when nobody was, and from older services.
    /// They are in none of the numbers above except the evidence.
    public let challenged: [Int]?
}

public struct InvestmentRound: Codable, Equatable, Sendable {
    /// sealed, open or cancelled.
    public let state: String
    public let submitted: Int
    public let total: Int
    /// Only after the round has opened.
    public let tally: InvestmentTally?
    public var open: Bool { state == "open" }
    public var sealed: Bool { state == "sealed" }
}

/// What only the service knows, because this person doesn't receive everything the project holds.
public struct InvestmentTold: Equatable, Sendable {
    public var rounds: [String: InvestmentRound]
    /// Conditions that are fulfilled. Nil when this person sees every material and can tell without help.
    public var fulfilled: Set<String>?
    /// Figures that can't be shown, also because of a material this person may not see.
    public var locked: Set<String>
    /// For each condition, the figures its author may not see.
    public var unseen: [String: Set<String>]

    public init(rounds: [String: InvestmentRound], fulfilled: Set<String>? = nil, locked: Set<String> = [], unseen: [String: Set<String>] = [:]) {
        self.rounds = rounds
        self.fulfilled = fulfilled
        self.locked = locked
        self.unseen = unseen
    }
}

public struct InvestmentMemoChanges: Codable, Equatable, Sendable {
    public struct Record: Equatable, Codable, Sendable {
        public let type: String, id: String
        /// 0 means that it wasn't there.
        public let from: Int, to: Int

        init(type: String, id: String, from: Int, to: Int) {
            self.type = type
            self.id = id
            self.from = from
            self.to = to
        }

        public init(from decoder: Decoder) throws {
            var list = try decoder.unkeyedContainer()
            type = try list.decode(String.self)
            id = try list.decode(String.self)
            from = try list.decode(Int.self)
            to = try list.decode(Int.self)
        }

        public func encode(to encoder: Encoder) throws {
            var list = encoder.unkeyedContainer()
            try list.encode(type)
            try list.encode(id)
            try list.encode(from)
            try list.encode(to)
        }
    }

    public let previous: String
    public let fields: [String]
    public let records: [Record]
    public let added: [String]
    public let removed: [String]
}

/// The parts of a memo that come from records, in the versions of the moment it was submitted.
public struct InvestmentMemoParts: Equatable, Sendable {
    public let options, outlooks, valuations, assumptions, prerequisites, tranches, gaps, dissent, replies: [InvestmentRecord]
    /// Rounds that had not opened yet.
    public let waiting: [InvestmentRecord]
    /// Rounds that were cancelled. Their opinions stay closed, but that some were submitted is told.
    public let cancelled: [InvestmentRecord]
    public let changes: InvestmentMemoChanges?
}

extension InvestmentProject {
    /// What people wrote in the first round of a review, drafts included. Opinions of a model are apart.
    public func firstOpinions(_ round: String) -> [InvestmentRecord] {
        current("opinion").filter { $0.text("round") == round && $0.data?["to"] == nil && $0.data?["model"] == nil }
    }

    func submitted(_ round: String) -> [InvestmentRecord] { firstOpinions(round).filter { $0.text("state") == "submitted" } }

    private func isPast(_ round: InvestmentRecord, _ now: Int) -> Bool {
        InvestmentClock.day(now, in: TimeZone(identifier: round.text("timezone")) ?? info.zone) > round.text("due")
    }

    /// True once everyone has submitted or the deadline has passed. Nobody can open a round earlier, the lead neither.
    public func isOpen(_ round: InvestmentRecord, at now: Int, without opinion: String? = nil) -> Bool {
        if round.data?["cancelled"] != nil { return false }
        if let told = told?.rounds[round.id] { return told.open }
        return isPast(round, now) || submitted(round.id).filter { $0.id != opinion }.count >= round.data?["reviewers"]?.array.count ?? .max
    }

    /// True when the round had not opened yet when this record was written.
    func isWaiting(_ round: InvestmentRecord, for record: InvestmentRecord) -> Bool {
        !isPast(round, record.at) && submitted(round.id).filter { $0.seq < record.seq }.count < round.data?["reviewers"]?.array.count ?? 0
    }

    /// The evidence as it was when something cited it. Changing it later doesn't change what was meant.
    public func cited(_ evidence: String, by record: InvestmentRecord) -> InvestmentRecord? {
        versions("evidence", evidence).last { $0.seq < record.seq && $0.data != nil }
    }

    /// Whether someone may see this version. Drafts belong to their author, also after the round has opened.
    func isVisible(_ record: InvestmentRecord, to viewer: String?, at now: Int) -> Bool {
        guard record.type == "opinion", record.author != viewer else { return true }
        guard record.text("state") == "submitted", let round = self.record("round", record.text("round")) else { return false }
        return isOpen(round, at: now)
    }

    /// True for an opinion of a model that was made from something withdrawn. What people wrote stays.
    public func isMuted(_ opinion: InvestmentRecord) -> Bool { !(opinion.data?.strings("materials") ?? []).allSatisfy(isReadable) }

    /// What everyone may know about a round. Until it opens that is only how many have submitted.
    public func state(of round: InvestmentRecord, at now: Int) -> InvestmentRound {
        if let told = told?.rounds[round.id] { return told }
        let open = isOpen(round, at: now)
        return InvestmentRound(state: round.data?["cancelled"] != nil ? "cancelled" : open ? "open" : "sealed", submitted: submitted(round.id).count,
                               total: round.data?["reviewers"]?.array.count ?? 0, tally: open ? tally(round.id) : nil)
    }

    private func tally(_ round: String) -> InvestmentTally {
        var opinions = current("opinion").filter { $0.text("round") == round && $0.data?["to"] == nil && $0.text("state") == "submitted" }
        let late = opinions.filter { item in item.data?["model"] != nil && record("round", round).map { !isWaiting($0, for: item) } == true }.map(\.id).sorted()
        opinions.removeAll { late.contains($0.id) }
        let heard = opinions
        // Being asked to object is no vote against.
        opinions.removeAll { $0.text("role") == InvestmentSchema.challenger }
        let asked = (record("round", round)?.data?["reviewers"]?.array ?? []).count { $0.text("role") == InvestmentSchema.challenger }
        /// One model reached through two services is still one model.
        func models(_ items: [InvestmentRecord]) -> Int {
            Set(items.compactMap { $0.data?["model"]?.string }.map { name in
                name[(name.lastIndex(of: "/").map(name.index(after:)) ?? name.startIndex)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacing(".", with: "-")
            }).count
        }
        var stances: [String: [Int]] = [:]
        for stance in InvestmentSchema.choices("opinion", "stance") {
            let here = opinions.filter { $0.text("stance") == stance }
            stances[stance] = [here.filter { $0.data?["model"] == nil }.count, models(here)]
        }
        var cited: [String: InvestmentRecord] = [:], passages: [InvestmentRecord] = []
        for item in heard {
            for (index, point) in (item.data?["points"]?.array ?? []).enumerated() {
                for id in point.strings("evidence") { cited[id] = self.cited(id, by: item) }
                if let material = point["material"] {
                    passages.append(InvestmentRecord(type: "evidence", id: "\(item.id).\(index)", rev: 0, at: 0, author: "", seq: 0, data: ["material": material]))
                }
            }
        }
        let evidence = cited.sorted { $0.key < $1.key }.map(\.value) + passages
        return InvestmentTally(people: opinions.filter { $0.data?["model"] == nil }.count, models: models(opinions), stances: stances,
                               evidence: evidence.count, sources: sources(evidence).count, late: late,
                               challenged: asked > 0 ? [heard.count - opinions.count, asked] : nil)
    }

    // MARK: Writing

    /// A round fixes the question, the materials, the reviewers and the deadline. It can only be cancelled.
    func verifyRound(_ record: InvestmentRecord, before: InvestmentRecord?, author: String) throws {
        guard author == info.lead else { throw InvestmentProblem(403, "not_responsible") }
        guard let before else {
            guard record.data?["cancelled"] == nil else { throw InvestmentSchema.bad("cancelled") }
            guard !isPast(record, record.at) else { throw InvestmentSchema.bad("due") }
            return
        }
        guard let data = record.data, data["cancelled"] != nil, data.setting("cancelled", nil) == before.data?.setting("cancelled", nil) else {
            throw InvestmentProblem(409, "append_only", records: [record.key])
        }
        guard before.data?["cancelled"] == nil, !isOpen(before, at: record.at) else { throw InvestmentProblem(409, "round_closed", records: [record.key]) }
    }

    /// First opinions are written without seeing the others, and none changes once it is submitted.
    func verifyOpinion(_ record: InvestmentRecord, old: InvestmentValue?, author: String, text: (InvestmentMaterial) -> String?) throws {
        if let earlier = versions("opinion", record.id).dropLast().last, earlier.author != author { throw InvestmentProblem(403, "not_responsible") }
        guard old?.text("state") != "submitted" else { throw InvestmentProblem(409, "append_only", records: [record.key]) }
        guard let data = record.data else { return }
        guard old == nil || old?["round"] == data["round"] else { throw InvestmentSchema.bad("round") }
        guard let round = self.record("round", data.text("round")) else { throw InvestmentSchema.bad("round") }
        guard round.data?["cancelled"] == nil else { throw InvestmentProblem(409, "round_closed", records: [round.key]) }
        if data["to"] != nil {
            guard let answered = self.record("opinion", data.text("to"))?.data, answered["round"] == data["round"],
                  answered.text("state") == "submitted", answered["to"] == nil else { throw InvestmentSchema.bad("to") }
            guard data["point"]?.integer ?? .max < answered["points"]?.array.count ?? 0 else { throw InvestmentSchema.bad("point") }
            guard isOpen(round, at: record.at) else { throw InvestmentProblem(409, "round_sealed", records: [round.key]) }
        } else if data["model"] != nil {
            guard Set(round.data?.strings("materials") ?? []).isSuperset(of: data.strings("materials")) else { throw InvestmentSchema.bad("materials") }
            for point in data["points"]?.array ?? [] where point["material"] != nil {
                guard let material = materials[point.text("material")], isReadable(material.id), let body = text(material),
                      InvestmentText(body).quote(point["position"] ?? .null) != nil else { throw InvestmentSchema.bad("points.position") }
            }
        } else {
            guard let role = round.data?["reviewers"]?.array.first(where: { $0.text("member") == author })?["role"] else {
                throw InvestmentProblem(403, "not_reviewer")
            }
            guard data["role"] == role else { throw InvestmentSchema.bad("role") }
            guard !isOpen(round, at: record.at, without: record.id) else { throw InvestmentProblem(409, "round_closed", records: [round.key]) }
            let twins = firstOpinions(round.id).filter { $0.author == author && $0.id != record.id }
            guard twins.isEmpty else { throw InvestmentProblem(409, "duplicate_opinion", records: twins.map(\.key)) }
        }
    }

    // MARK: Subjects

    /// Refuses to drop a subject that a metric or outlook still names. It can't leave the project before them.
    public func verifySubjects(_ next: InvestmentValue) throws {
        let gone = Set(InvestmentSchema.subjectIDs(info.data)).subtracting(InvestmentSchema.subjectIDs(next))
        let used = ["metric", "outlook"].flatMap(current).filter { gone.contains($0.text("subject")) }
        guard used.isEmpty else { throw InvestmentProblem(409, "subject_in_use", field: "subjects", records: used.map(\.key)) }
    }

    // MARK: Memos

    /// What a reader of two versions of a memo wants to know about. The rest is noise there.
    private static let compared: Set = ["option", "calculation", "thesis", "condition", "task", "round", "opinion", "observation", "promise", "outlook", "tranche"]
    static let written = ["title", "request", "amount", "option", "strategy", "worst", "plan", "summary"]

    public func parts(of memo: InvestmentRecord) -> InvestmentMemoParts {
        let pointed = Dictionary(grouping: snapshotRecords(of: memo).filter { $0.data != nil }, by: \.type)
        let opinions = pointed["opinion"] ?? []
        // Support that somebody contradicted afterwards is disputed as well.
        let disputed = Set(opinions.filter { ["partly", "reject"].contains($0.text("reply")) }.map { $0.text("to") })
        // Nobody can leave these out, whatever the summary says.
        let dissent = opinions.filter { item in
            item.data?["to"] == nil && (item.text("stance") != "support" || disputed.contains(item.id) || (item.data?["points"]?.array ?? []).contains { $0.text("kind") == "question" })
        }
        let heard = Set(dissent.map(\.id))
        return InvestmentMemoParts(
            options: pointed["option"] ?? [], outlooks: pointed["outlook"] ?? [], valuations: pointed["calculation"] ?? [],
            assumptions: (pointed["thesis"] ?? []).filter { $0.text("status") != "retired" },
            prerequisites: (pointed["condition"] ?? []).filter { $0.text("purpose") == "prerequisite" || $0.data?["blocking"]?.flag == true },
            tranches: (pointed["tranche"] ?? []).filter { $0.text("status") != "cancelled" },
            gaps: (pointed["task"] ?? []).filter { $0.text("state") == "open" },
            dissent: dissent, replies: opinions.filter { heard.contains($0.text("to")) },
            waiting: (pointed["round"] ?? []).filter { $0.data?["cancelled"] == nil && isWaiting($0, for: memo) },
            cancelled: (pointed["round"] ?? []).filter { $0.data?["cancelled"] != nil }, changes: changes(of: memo))
    }

    private func changes(of memo: InvestmentRecord) -> InvestmentMemoChanges? {
        guard let last = current("memo").last(where: { $0.seq < memo.seq }) else { return nil }
        func records(_ item: InvestmentRecord) -> [String: InvestmentRecord] {
            Dictionary(snapshotRecords(of: item).filter { Self.compared.contains($0.type) }.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
        }
        func materials(_ item: InvestmentRecord) -> Set<String> {
            Set((item.data?["snapshot"]?["materials"]?.array ?? []).compactMap { $0.array.first?.string }).intersection(self.materials.keys)
        }
        let before = records(last), after = records(memo)
        let moved = Set(before.keys).union(after.keys).filter { before[$0]?.rev != after[$0]?.rev }.compactMap { after[$0] ?? before[$0] }
        return InvestmentMemoChanges(
            previous: last.id, fields: Self.written.filter { last.data?[$0] != memo.data?[$0] },
            records: moved.sorted { ($0.type, $0.id) < ($1.type, $1.id) }.map {
                .init(type: $0.type, id: $0.id, from: before[$0.key]?.rev ?? 0, to: after[$0.key]?.rev ?? 0)
            }, added: materials(memo).subtracting(materials(last)).sorted(), removed: materials(last).subtracting(materials(memo)).sorted())
    }
}
