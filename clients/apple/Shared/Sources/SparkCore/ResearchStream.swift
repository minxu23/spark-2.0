import Foundation
import Observation

/// Read-only projection. Never feeds a preview back to an author or a signing decision.
/// The numbered passages live only in memory. Resume replays validated checkpoint
/// answers to reconstruct the stream without persisting a second copy of the library.
@MainActor @Observable public final class ResearchStream {
    public struct Assignment: Sendable {
        public let title, task: String
        public let evidence: [Int]
    }
    public enum Phase: String, Codable, Sendable {
        case sources, reading, outline, chapters, review, finalCheck, paused, finished
    }
    @ObservationIgnored private var began = ContinuousClock.now
    public private(set) var milestones = ResearchTrace.Milestones()
    private var elapsed: Int { Self.elapsedMS(since:began) }
    static func elapsedMS(since start:ContinuousClock.Instant) -> Int {
        let c = start.duration(to:.now).components
        return Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
    }
    public private(set) var phase: Phase = .sources
    public private(set) var passages = [Int:ResearchCorpus.Passage]()
    public private(set) var selected = [Int]()
    public private(set) var findings = ""
    public private(set) var counter = ""
    public private(set) var plan = [Assignment]()
    public private(set) var chapters = [ResearchVersions.Section]()
    public private(set) var draft: ResearchVersions.Version?
    public private(set) var candidate: ResearchVersions.Version?
    public private(set) var result: ResearchVersions.Version?
    public private(set) var changes = [ResearchVersions.Change]()
    public private(set) var pending = [String]()
    public private(set) var reviewed = Set<String>()
    public struct Waiting: Identifiable, Sendable {
        public let id: Int
        public let stage, detail: String
        public let start: Date
    }
    public private(set) var waiting: [Waiting] = []
    func begin(_ id:Int, stage:String, detail:String) {
        waiting.append(Waiting(id:id, stage:stage, detail:detail, start:Date()))
    }
    func end(_ id:Int) { waiting.removeAll { $0.id == id } }
    public var readable: Bool { !passages.isEmpty }
    public internal(set) var taskKey: String?
    public internal(set) var topicKey: String?
    var restored: ResearchVersions.Version?
    public var latestComplete: ResearchVersions.Version? { result ?? candidate ?? draft ?? restored }
    public var event: BrainTaskEvent? { BrainTaskEvent(self) }
    public init() {}

    func start(_ originals: [Int:ResearchCorpus.Passage], resumed:Bool) {
        waiting = []
        began = .now
        milestones = .init(resumed:resumed)
        phase = .sources
        passages = originals
        selected = []; findings = ""; counter = ""; plan = []; chapters = []
        draft = nil; candidate = nil; result = nil; changes = []; pending = []; reviewed = []
    }
    func select(_ ids: [Int]) {
        var seen = Set<Int>()
        selected = ids.filter { seen.insert($0).inserted }
        phase = .reading
    }
    func notes(_ text: String, counterexample: Bool = false) {
        if milestones.firstNotesMS == nil { milestones.firstNotesMS = elapsed }
        if counterexample { counter = text } else { findings = text }
    }
    func outline(_ jobs: [Assignment]) { plan = jobs; phase = .outline }
    func written(_ parts: [ResearchVersions.Section]) {
        if milestones.firstChapterMS == nil { milestones.firstChapterMS = elapsed }
        chapters = parts
        phase = .chapters
    }
    func bodyComplete() { milestones.bodyMS = elapsed }
    func completeDraft() { milestones.completeDraftMS = elapsed }
    func readDraft(_ version: ResearchVersions.Version) {
        if draft == nil { draft = version; milestones.draftMS = elapsed }
        candidate = version
        phase = .review
    }
    func checked(_ keys: [String]) { reviewed.formUnion(keys) }
    func propose(_ rows: [ResearchVersions.Item], reasons: [String:String]) {
        guard let draft else { return }
        for row in rows {
            guard let before = draft.items.first(where: { $0.id == row.id }), before != row else { continue }
            changes.removeAll { $0.id == row.id }
            changes.append(.init(id: row.id, before: before, after: row, reason: reasons[row.id] ?? "", outcome: .proposed))
        }
    }
    func revised(_ parts: [ResearchVersions.Section], journal: ResearchVersions) {
        guard let draft else { return }
        changes = journal.compare(from: draft.sections.flatMap(\.items), to: parts.flatMap(\.items), signed: false)
    }
    func signing(_ journal: ResearchVersions) {
        phase = .finalCheck
        changes = journal.changes
    }
    func reviewComplete() { milestones.mainReviewMS = elapsed }
    func stop() { phase = .paused }
    func finish(_ report: ResearchPipeline.Report) {
        guard let journal = report.versions else { return }
        milestones.completedMS = elapsed
        result = journal.current
        if result?.status == .published, journal.signingComplete == true { milestones.publishedMS = milestones.completedMS }
        pending = report.unresolved
        changes = journal.changes
        phase = .finished
    }
}

extension ResearchVersions {
    public struct Change: Sendable, Identifiable {
        public enum Outcome: Sendable { case proposed, reviewed, adopted, removed, withheld }
        public let id: String
        public let before, after: Item?
        public let reason: String
        public let outcome: Outcome
        public var evidenceOnly: Bool {
            guard let before, let after else { return false }
            return before.text == after.text && before.kind == after.kind && before.evidence != after.evidence
        }
    }

    /// Compare to the first complete manuscript, never just to the last proof.
    /// S/I numbers are positions, not permanent IDs. Only match a lead on the
    /// same unique dependency set; a reordered list is not a reversal.
    public var changes: [Change] {
        guard let firstDraft, let current, versions.count > 1 else { return [] }
        return compare(from: firstDraft.items, to: current.items, signed: current.status == .published)
    }

    func compare(from old: [Item], to new: [Item], signed: Bool) -> [Change] {
        func matches(_ a: Item, _ b: Item) -> Bool {
            if a.section != 0 || b.section != 0 { return a.id == b.id }
            return a.id.first == b.id.first && a.dependencies == b.dependencies
        }
        var remaining = new
        var values = [Change]()
        for before in old {
            let index = remaining.firstIndex { matches(before, $0) && $0.text == before.text }
                ?? remaining.firstIndex { matches(before, $0) && ($0.id == before.id ||
                    (new.filter { matches(before,$0) }.count == 1 && old.filter { matches(before,$0) }.count == 1)) }
            let after = index.map { remaining.remove(at: $0) }
            if let after, before.kind == after.kind, before.text == after.text,
               Set(before.evidence) == Set(after.evidence) { continue }
            let affected = Set([before.id] + before.dependencies)
            let related = issues.filter { affected.contains($0.target.id) }
            let reason = related.map { [$0.objection, $0.decision.reason, $0.result].joined(separator: "\n") }.joined(separator: "\n")
            let omitted = after == nil
            let withdrawn = signed && related.last?.decision.action == .remove && before.section != 0
            let outcome: Change.Outcome = omitted ? (withdrawn ? .removed : .withheld) :
                (signed ? .adopted : (related.last?.closed == true ? .reviewed : .proposed))
            values.append(.init(id: before.id, before: before, after: after, reason: reason, outcome: outcome))
        }
        for item in remaining {
            values.append(.init(id: "+" + item.id, before: nil, after: item, reason: "", outcome: signed ? .adopted : .proposed))
        }
        return values
    }
}
