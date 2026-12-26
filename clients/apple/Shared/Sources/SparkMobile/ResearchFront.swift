import Foundation
import SparkCore

/// A project as the first page of 「复盘」 shows it.
public struct ResearchOutline: Identifiable, Sendable {
    public let project: ResearchProject
    /// Nil until the project was read. Then what stands here is known from the list alone.
    public let judgements: Int?
    /// The judgement that comes up next.
    public let next: InvestmentRecord?
    /// Empty when no day is set.
    public let day: String
    public let isDue: Bool
    /// The evidence that came since the last review.
    public let fresh: Int
    public var id: String { project.id }
}

/// A project in the card of the recent research: its name, one of its judgements and what is to say about it.
public struct ResearchRecent: Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        /// Another judgement than the one on the blue is due.
        case due
        /// Evidence came since the last review of the project.
        case fresh(Int)
        /// The day of the next review.
        case day(String)
        case none
    }
    public let project: ResearchProject
    /// Nil where there is no other judgement to show. Then the two numbers say what the project has.
    public let statement: String?
    /// Both nil until the project was read.
    public let judgements, evidence: Int?
    public let state: State
    public var id: String { project.id }
}

/// A judgement with a day, for the list of all projects: whatever is due, and what is reviewed later.
public struct ResearchWaiting: Identifiable, Sendable {
    /// What the evidence of the last thirty days says.
    public enum Trend: Equatable, Sendable {
        case stronger, weaker
        /// As much for it as against it.
        case split
        /// There is evidence, but none of late.
        case steady
        case unproven
    }
    public let project: ResearchProject
    public let thesis, statement, day: String
    public let isDue, isToday: Bool
    /// Nil until the project was read.
    public let trend: Trend?
    public var id: String { project.id + " " + thesis }
}

/// A project in the list of all of them.
public struct ResearchListed: Identifiable, Sendable {
    public let project: ResearchProject
    /// The question to be answered, else one of the judgements. Empty where there is neither.
    public let question: String
    /// Nil until the project was read.
    public let judgements, evidence: Int?
    /// The evidence that came since the last review.
    public let fresh: Int
    /// The next review. Empty when no day is set.
    public let day: String
    public let isDue, isToday: Bool
    public var id: String { project.id }
}

/// The one judgement that stands above everything else.
public struct ResearchLead: Sendable {
    public let project: ResearchProject
    public let thesis, statement, day: String
    public let isDue: Bool
    /// Nil until the project was read.
    public let supports, opposes: Int?
    /// In the order in which the evidence came: whether it supports the judgement. What is only context is left out.
    public let evidence: [Bool]
    /// What of it came since the last review of this judgement.
    public let fresh: Int
}

extension ResearchContents {
    /// The active judgement that is reviewed next. Those without a day come last.
    var next: InvestmentRecord? {
        judgements.filter(isActive).min { (Self.sortable($0), -$0.seq) < (Self.sortable($1), -$1.seq) }
    }

    /// Nobody reviewed anything yet, so nothing came since.
    var fresh: Int { confirmed.map { one in records.values.count { $0.type == "evidence" && $0.data != nil && $0.seq > one.seq } } ?? 0 }

    /// What was found for or against one judgement since its own last review.
    func fresh(for thesis: InvestmentRecord) -> Int { thesis.rev > 1 ? proofs(of: thesis.id).count { $0.relation != "context" && $0.link.seq > thesis.seq } : 0 }

    /// The active judgement with new evidence that is reviewed next.
    var stirred: InvestmentRecord? {
        judgements.filter { isActive($0) && fresh(for: $0) > 0 }.min { (Self.sortable($0), -$0.seq) < (Self.sortable($1), -$1.seq) }
    }

    static func sortable(_ thesis: InvestmentRecord) -> String { thesis.text("nextReview").isEmpty ? "9999" : thesis.text("nextReview") }
}

extension Research {
    /// How many projects are read for the first page. The others are only listed.
    static let most = 3

    /// The projects that are read for the first page: the one that is due first, then the ones that changed last.
    var chosen: [ResearchProject] {
        let all = projects ?? [], due = reviews.first.flatMap { one in all.first { $0.id == one.id } }
        return Array(((due.map { [$0] } ?? []) + all.filter { $0.id != due?.id }).prefix(Self.most))
    }

    /// The two projects that changed last, as the list has them, each with a judgement that is not the one on the blue.
    public var recent: [ResearchRecent] {
        let lead = lead
        return (projects ?? []).prefix(2).map { project in
            guard let contents = file(project.id).contents else {
                return ResearchRecent(project: project, statement: nil, judgements: nil, evidence: nil, state: .none)
            }
            let others = contents.judgements.filter { contents.isActive($0) && !(project.id == lead?.project.id && $0.id == lead?.thesis) }
            func first(_ some: [InvestmentRecord]) -> InvestmentRecord? {
                some.min { (ResearchContents.sortable($0), -$0.seq) < (ResearchContents.sortable($1), -$1.seq) }
            }
            let due = first(others.filter(contents.isDue)), shown = due ?? first(others)
            let day = shown?.text("nextReview") ?? ""
            let state: ResearchRecent.State = due != nil ? .due : contents.fresh > 0 ? .fresh(contents.fresh) : day.isEmpty ? .none : .day(day)
            return ResearchRecent(project: project, statement: shown?.text("statement"), judgements: contents.judgements.count,
                                  evidence: contents.judgements.reduce(0) { $0 + contents.proofs(of: $1.id).count }, state: state)
        }
    }

    /// Changes when other projects have to be read, or one of them changed.
    public var frontStamp: String { chosen.map { "\($0.id) \($0.updated)" }.joined(separator: "\n") }

    /// Why the first page does not have everything.
    public var frontProblem: String? { problem ?? chosen.lazy.compactMap { self.file($0.id).problem }.first }

    public func loadFront() async {
        for project in chosen {
            guard !Task.isCancelled else { return }
            await file(project.id).load()
        }
    }

    /// In the order of the next review. What was not read yet, or could not be, comes after those, as it stands in the list.
    public var outlines: [ResearchOutline] {
        let all = chosen.map { project -> ResearchOutline in
            let contents = file(project.id).contents, next = contents?.next, due = reviews.first { $0.id == project.id }
            // The list of today knows of it before the project was read.
            return ResearchOutline(project: project, judgements: contents?.judgements.count, next: next, day: next?.text("nextReview") ?? due?.first.date ?? "",
                                   isDue: due != nil, fresh: contents?.fresh ?? 0)
        }
        return all.enumerated().sorted { one, other in
            func key(_ item: (offset: Int, element: ResearchOutline)) -> (Int, String, Int) { (item.element.isDue ? 0 : 1, item.element.day.isEmpty ? "9999" : item.element.day, item.offset) }
            return key(one) < key(other)
        }.map(\.element)
    }

    /// The judgements with a day, the earliest first. Until a project is read, only what waits in it is known, from the list of today.
    public var waiting: [ResearchWaiting] { waiting(now: .now) }

    func waiting(now: Date) -> [ResearchWaiting] {
        let here = Self.day(now, in: .current)
        let all = (projects ?? []).flatMap { project -> [ResearchWaiting] in
            let file = file(project.id)
            guard let contents = file.contents else {
                // The list of today is older than a refusal.
                if file.isGone || file.isHidden { return [] }
                return (reviews.first { $0.id == project.id }?.all ?? []).map {
                    ResearchWaiting(project: project, thesis: $0.id, statement: $0.label ?? "", day: $0.date, isDue: true, isToday: $0.date == here, trend: nil)
                }
            }
            return contents.judgements.filter { contents.isActive($0) && !$0.text("nextReview").isEmpty }.map { one in
                let day = one.text("nextReview")
                return ResearchWaiting(project: project, thesis: one.id, statement: one.text("statement"), day: day, isDue: contents.isDue(one),
                                       isToday: day == contents.today, trend: Self.trend(contents.proofs(of: one.id), now: now))
            }
        }
        return all.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
    }

    static func trend(_ proofs: [ResearchContents.Proof], now: Date) -> ResearchWaiting.Trend {
        let since = Int(now.timeIntervalSince1970) - 30 * 86_400
        let late = proofs.filter { $0.relation != "context" && $0.link.at >= since }
        let supports = late.count { $0.relation == "supports" }, opposes = late.count - supports
        if late.isEmpty { return proofs.isEmpty ? .unproven : .steady }
        return supports > opposes ? .stronger : opposes > supports ? .weaker : .split
    }

    private static func day(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// All projects, as the list has them.
    public var listed: [ResearchListed] {
        let here = Self.day(.now, in: .current)
        return (projects ?? []).map { project in
            let asked = project.data.text("question"), due = reviews.first { $0.id == project.id }
            guard let contents = file(project.id).contents else {
                let isToday = due?.all.contains { $0.date == here } == true
                return ResearchListed(project: project, question: asked.isEmpty ? project.topic : asked, judgements: nil, evidence: nil, fresh: 0,
                                      day: isToday ? here : due?.first.date ?? "", isDue: due != nil, isToday: isToday)
            }
            let next = contents.next
            // What is due today is named before what has waited longer.
            let isToday = contents.judgements.contains { contents.isActive($0) && $0.text("nextReview") == contents.today }
            return ResearchListed(project: project, question: asked.isEmpty ? (next ?? contents.judgements.first)?.text("statement") ?? "" : asked, judgements: contents.judgements.count,
                                  evidence: contents.judgements.reduce(0) { $0 + contents.proofs(of: $1.id).count }, fresh: contents.fresh,
                                  day: isToday ? contents.today : next?.text("nextReview") ?? "", isDue: next.map(contents.isDue) == true, isToday: isToday)
        }
    }

    /// Changes when a project has to be read again.
    public var listStamp: String { (projects ?? []).map { "\($0.id) \($0.updated)" }.joined(separator: "\n") }

    /// Some project is still to be read, so the list of judgements may grow.
    public var isReadingList: Bool { (projects ?? []).contains { file($0.id).contents == nil && file($0.id).problem == nil } }

    /// Why the list of all projects does not have everything.
    public var listProblem: String? { problem ?? (projects ?? []).lazy.compactMap { self.file($0.id).problem }.first }

    /// Reads every project, one after the other.
    public func loadListed() async {
        for project in projects ?? [] {
            guard !Task.isCancelled else { return }
            await file(project.id).load()
        }
    }

    /// What is due first, else what has new evidence, else what is reviewed next. Nil while there is no judgement, or none is known.
    public var lead: ResearchLead? {
        if let due = reviews.first, let project = projects?.first(where: { $0.id == due.id }) {
            let contents = file(project.id).contents, one = contents?.record("thesis", due.first.id)
            return top(project, contents, id: due.first.id, statement: one?.text("statement") ?? due.first.label ?? "", day: due.first.date, isDue: true)
        }
        let known = outlines.filter { $0.next != nil }
        let new = known.lazy.compactMap { one in self.file(one.id).contents?.stirred.map { (project: one.project, next: $0) } }.first
        guard let (project, next) = new ?? known.first.flatMap({ one in one.next.map { (project: one.project, next: $0) } }) else { return nil }
        return top(project, file(project.id).contents, id: next.id, statement: next.text("statement"), day: next.text("nextReview"), isDue: false)
    }

    private func top(_ project: ResearchProject, _ contents: ResearchContents?, id: String, statement: String, day: String, isDue: Bool) -> ResearchLead {
        let proofs = (contents?.proofs(of: id) ?? []).filter { $0.relation != "context" }.sorted { $0.link.seq < $1.link.seq }.map { $0.relation == "supports" }
        let isRead = contents != nil
        return ResearchLead(project: project, thesis: id, statement: statement, day: day, isDue: isDue, supports: isRead ? proofs.count { $0 } : nil, opposes: isRead ? proofs.count { !$0 } : nil,
                            evidence: proofs, fresh: contents.flatMap { all in all.record("thesis", id).map(all.fresh(for:)) } ?? 0)
    }

    /// All judgements of the first page were read, and there is none.
    public var hasNoJudgement: Bool { projects != nil && reviews.isEmpty && chosen.allSatisfy { file($0.id).contents.map { $0.next == nil } == true } }
}

/// The threads that stand for the evidence: each support draws them together, each contradiction spreads them. Only a picture; the numbers beside it count.
public struct EvidenceThreads: Sendable {
    public struct Knot: Sendable { public let x, y: Double; public let supports: Bool }
    /// The threads do not depend on what the evidence is, so the picture keeps its place when more comes.
    public static let count = 26
    static let most = 6

    public let width, height: Double
    public let knots: [Knot]
    private let spread, seed: Double

    public init(_ evidence: [Bool], width: Double, height: Double, seed: Double = 2) {
        let last = Array(evidence.suffix(Self.most))
        (self.width, self.height, self.spread, self.seed) = (width, height, height * 0.36, seed)
        knots = last.enumerated().map { index, supports in
            let x = Double(index + 1) / Double(last.count + 1) * width
            return Knot(x: x, y: Self.middle(x, width, height, seed), supports: supports)
        }
    }

    private static func middle(_ x: Double, _ width: Double, _ height: Double, _ seed: Double) -> Double { height / 2 + sin(x / width * 3.6 + seed * 1.9) * height * 0.07 }
    private static func ease(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }

    private var unit: Double { width / 390 }

    private func wide(_ x: Double) -> Double {
        var wide = spread, pinch = 1.0
        for knot in knots {
            wide *= 1 + ((knot.supports ? 0.45 : 2.5) - 1) * Self.ease((x - knot.x + 70 * unit) / (88 * unit))
            if knot.supports { pinch *= 1 - 0.72 * exp(-pow((x - knot.x) / (26 * unit), 2)) }
        }
        return min(wide, height * 0.42) * pinch
    }

    private func turn(_ x: Double) -> Double { knots.reduce(x / width * 2.3) { $0 + 1.5 * Self.ease((x - $1.x + 55 * unit) / (110 * unit)) } }

    /// How strong a thread is drawn, from 0 to 1.
    public func strength(of thread: Int) -> Double { 0.62 * (0.45 + 0.55 * abs(sin(phase(thread) * 1.7))) }
    private func phase(_ thread: Int) -> Double { Double(thread) / Double(Self.count) * 2 * .pi + seed }

    /// The points of all threads, one after the other.
    public func threads(step: Double = 4) -> [[(x: Double, y: Double)]] {
        guard width > 0, height > 0 else { return [] }
        // What all of them share at one place.
        let places = stride(from: -6, through: width + 6, by: step).map { x in (x, Self.middle(x, width, height, seed), wide(x), turn(x)) }
        return (0..<Self.count).map { thread in
            let start = phase(thread), own = (Double(thread) * 7919 + seed * 31).truncatingRemainder(dividingBy: 17) / 17 - 0.5
            return places.map { x, middle, wide, turn in
                (x, middle + wide * (cos(start + turn) * (1 + own * 0.34) + own * 0.4 * sin(x / 58 / unit + Double(thread))))
            }
        }
    }
}
