import Foundation

/// A disposable reading view over one library's currently readable archives. No generated
/// summary, timeline item or graph edge is added to the research corpus.
public struct BrainTopicPage: Sendable {
    public struct Edition: Identifiable, Sendable {
        public let id: UUID
        public let date: Date
        public let status: ResearchVersions.Status
        public let confirmed: Bool
        public let claims: Int
        public var tally: ResearchVersions.Tally? = nil
    }
    public struct Link: Identifiable, Sendable {
        public let id: UUID
        public let question: String
        public let sameObservation, sharedSample: Set<String>
    }
    public struct Entry: Identifiable, Sendable {
        public var id: String { claim.id }
        public let claim: ResearchArchive.Claim
        public let affected: Bool
        public let groups: [[Int]]
        public let unknown: [Int]
        public let invalid: [Int]
        public let shared: [[Int]]
        public let parts: [ResearchTrace.Support]
        public let coverageComplete: Bool
        public var confidence: ResearchVersions.ConfidenceGrade? = nil
        public var counterAnchors: [ResearchVersions.SentenceAnchor]? = nil
        /// A lost set is a reason to check, not proof that the assertion is false.
        public func unsupported(removing removed:Set<Int>) -> [Int] {
            let unavailable = removed.union(invalid)
            return parts.filter { part in
                !part.alternatives.contains { unavailable.isDisjoint(with:$0) }
            }.map(\.part)
        }
        public var pivotal: [[Int]] {
            let blocked = Set(unsupported(removing:[]))
            var seen = Set<[Int]>()
            return (groups + shared + unknown.map { [$0] }).filter {
                seen.insert($0).inserted && !Set(unsupported(removing:Set($0))).subtracting(blocked).isEmpty
            }
        }
    }
    public let id: UUID
    public let baseline: UUID?
    public let timeline: [Edition]
    public let entries: [Entry]
    public let questions: [String]
    public let links: [Link]
    public let impacted: Set<String>
    public let counterpoints: [ResearchPipeline.Resolution]

    /// Follow explicit parentage, never infer identity from question text or claim numbers.
    /// A branch is its own topic. A missing, revoked or cyclic parent breaks the chain.
    public static func root(of item: ResearchArchive, in index:[UUID:ResearchArchive]) -> UUID? {
        var cursor = item, seen = Set<UUID>()
        while let parent = cursor.inputs?.parent, cursor.inputs?.branchReview == nil {
            guard seen.insert(cursor.id).inserted, let next = index[parent],
                  next.inputs?.tracking == true else { return nil }
            cursor = next
        }
        return cursor.id
    }

    public init?(viewing id: UUID, confirmed: UUID?, readable: [ResearchArchive],
                 allowedReviews: Set<UUID> = []) {
        let eligible = readable.filter {
            $0.inputs?.tracking == true && $0.evidence?.sources.isEmpty == false &&
                $0.evidence?.sources.contains(where:\.restricted) == false
        }
        guard Set(eligible.map(\.id)).count == eligible.count else { return nil }
        let index = Dictionary(uniqueKeysWithValues:eligible.map { ($0.id,$0) })
        guard let item = index[id], let initial = item.evidence,
              let root = Self.root(of:item,in:index),
              Set(item.claims.map(\.id)).count == item.claims.count else { return nil }
        self.id = id
        let family = eligible.filter { Self.root(of:$0,in:index) == root }
        let current = family.first { $0.id == confirmed && $0.versions?.current?.status == .published }?.id
        self.baseline = current
        self.timeline = family.sorted {
            $0.created == $1.created ? $0.id.uuidString < $1.id.uuidString : $0.created > $1.created
        }.map {
            Edition(id:$0.id,date:$0.created,status:$0.versions?.current?.status ?? .draft,
                    confirmed:$0.id == current,claims:$0.claims.count,tally:$0.versions?.current?.tally)
        }
        let history = eligible.flatMap { $0.originReviews ?? [] }
        let ledger = BrainOriginLedger(history)
        let graph = initial.applying(history)
        let reviewChanges = item.reviews.filter { allowedReviews.contains($0.id) }
        let changes: [ResearchArchive.Amendment] = reviewChanges.flatMap { review in
            review.readings?.flatMap { $0 } ?? review.changes
        }
        let affected = Set(changes.filter { $0.effect == .weakens || $0.effect == .overturns }.map(\.claim))
        let grouped = Dictionary(grouping:graph.anchors,by:\.claim)
        let currentItems = item.versions?.current?.sections.flatMap(\.items) ?? []
        var invalidated = affected, entries = [Entry]()
        var origins = Set<String>(), samples = Set<String>()
        for claim in item.claims {
            let rows = grouped[claim.id] ?? []
            let byID = Dictionary(grouping:rows,by:\.evidence)
            var groups = [String:[Int]](), shared = [String:[Int]]()
            var unknown = [Int](), invalid = [Int]()
            for n in claim.citations {
                guard let candidates = byID[n], candidates.count == 1, let a = candidates.first,
                      a.source > 0, a.source <= graph.sources.count,
                      ledger.available(a,in:graph) else { invalid.append(n); continue }
                guard let origin = a.observation else { unknown.append(n); continue }
                groups[origin,default:[]].append(n)
                origins.insert(origin)
                if let sample = a.sharedSample {
                    shared[sample,default:[]].append(n)
                    samples.insert(sample)
                }
            }
            let match = currentItems.first { $0.id == claim.id && $0.line == claim.text }
            let proof = match.flatMap { unit in
                ResearchTrace.checkedSupport(item.trace?.support ?? [],for:unit) { n in
                    guard claim.citations.contains(n), byID[n]?.count == 1 else { return nil }
                    return byID[n]?.first?.digest
                }
            }
            if !invalid.isEmpty || graph.unlocated.contains(claim.id) { invalidated.insert(claim.id) }
            func ordered(_ dict:[String:[Int]]) -> [[Int]] {
                dict.values.map { $0.sorted() }.sorted { $0.lexicographicallyPrecedes($1) }
            }
            entries.append(Entry(claim:claim,affected:false,groups:ordered(groups),unknown:unknown,
                                 invalid:invalid,shared:ordered(shared).filter { $0.count > 1 },
                                 parts:proof ?? [],coverageComplete:proof != nil,
                                 confidence:match?.confidence,counterAnchors:match?.counterAnchors))
        }
        let impacted = item.versions?.current?.affected(by:invalidated) ?? invalidated
        self.impacted = impacted
        self.entries = entries.map {
            Entry(claim:$0.claim,affected:impacted.contains($0.id),groups:$0.groups,unknown:$0.unknown,
                  invalid:$0.invalid,shared:$0.shared,parts:$0.parts,coverageComplete:$0.coverageComplete,
                  confidence:$0.confidence,counterAnchors:$0.counterAnchors)
        }
        self.counterpoints = item.trace?.resolutions ?? []
        var pending = item.versions?.current?.pending ?? []
        pending += (item.versions?.issues ?? []).filter { !$0.closed }.map(\.objection)
        pending += counterpoints.filter { $0.outcome == .pending || $0.outcome == .revise }
            .map { $0.issue ?? $0.reason }
        pending += reviewChanges.filter { $0.dismissed != true }.compactMap { $0.branch?.question }
        if let selection = item.trace?.selection, let last = selection.rounds.last {
            pending += last.openQuestions.compactMap { $0 > 0 && $0 <= selection.questions.count ? selection.questions[$0-1] : nil }
        }
        var seen = Set<String>()
        self.questions = pending.filter { !$0.isEmpty && seen.insert($0).inserted }
        let local = Set(family.map(\.id))
        self.links = eligible.compactMap { other -> Link? in
            guard !local.contains(other.id), Self.root(of:other,in:index) != nil,
                  let data = other.evidence?.applying(history) else { return nil }
            let related = data.anchors.filter { ledger.available($0,in:data) }
            let same = Set(related.filter { a in a.observation.map(origins.contains) == true }.map(\.claim))
            let shared = Set(related.filter { a in a.sharedSample.map(samples.contains) == true }.map(\.claim)).subtracting(same)
            guard !same.isEmpty || !shared.isEmpty else { return nil }
            return Link(id:other.id,question:other.question,sameObservation:same,sharedSample:shared)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
    }
}

/// Only decisions matching this original version, exact span and (if present) assertion apply.
struct BrainOriginLedger {
    let keys:Set<String>
    let latest:[String:ObservationReview]
    init(_ decisions:[ObservationReview]) {
        keys = Set(decisions.map(\.key))
        latest = ObservationReview.current(decisions)
    }
    func available(_ a:ResearchEvidence.Anchor,in graph:ResearchEvidence) -> Bool {
        guard a.source > 0, a.source <= graph.sources.count else { return false }
        let source = graph.sources[a.source-1]
        guard !source.restricted else { return false }
        let base = [source.document,source.revision,ObservationReview.span(a)]
        for fields in [base] + (a.assertion.map { [base + [$0]] } ?? []) {
            let key = ResearchArchive.fingerprint("origin-review",fields)
            if keys.contains(key) {
                guard let decision = latest[key], decision.action != .retracted && decision.action != .corrected else { return false }
            }
        }
        return true
    }
}
