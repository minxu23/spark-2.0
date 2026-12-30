import Foundation

/// Human-confirmed original observations. Reuse requires the *same* authorized source version
/// and exact span. Dates, method and dependence are recorded separately from the identity.
public struct ObservationReview: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        case verified = "已核实", unresolved = "待核", corrected = "更正", retracted = "撤稿"
    }
    public let document, revision, span: String
    public let origin, sample, conditions, reason: String
    public let action: Action
    public let checked: Date
    public let assertion: String?
    public struct Disclosure: Codable, Equatable, Sendable {
        public var author, role, methods, data, interests: String?
        public var published, collected: Date?
        public init(author:String? = nil, role:String? = nil, methods:String? = nil, data:String? = nil,
                    interests:String? = nil, published:Date? = nil, collected:Date? = nil) {
            self.author = author; self.role = role; self.methods = methods; self.data = data
            self.interests = interests; self.published = published; self.collected = collected
        }
    }
    public let disclosure: Disclosure?

    public init(source:ResearchEvidence.Source, anchor:ResearchEvidence.Anchor,
                origin:String, sample:String, conditions:String, reason:String,
                action:Action, checked:Date = .now, specific:Bool = false, disclosure:Disclosure? = nil) throws {
        func normalized(_ value:String) -> String {
            value.precomposedStringWithCanonicalMapping.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        let fields = [origin,sample,conditions,reason].map(normalized)
        guard !source.restricted, !fields[3].isEmpty, fields.allSatisfy({ $0.count <= 500 }),
              action != .verified || (!fields[0].isEmpty && !fields[2].isEmpty)
        else { throw ResearchFailure("核实观测需要原始出处与实验编号、可比条件及理由。") }
        guard !specific || anchor.assertion != nil else { throw ResearchFailure("旧档案缺少判断指纹，请先重新核实原段。") }
        self.assertion = specific ? anchor.assertion : nil
        if let disclosure {
            let fields = [disclosure.author,disclosure.role,disclosure.methods,disclosure.data,disclosure.interests]
            guard fields.allSatisfy({ ($0?.count ?? 0) <= 500 }) else {
                throw ResearchFailure("请将每项来源披露信息控制在 500 字以内。")
            }
        }
        self.disclosure = disclosure
        self.origin = fields[0]
        self.sample = fields[1]
        self.conditions = fields[2]
        self.reason = fields[3]
        self.action = action
        self.checked = checked
        document = source.document
        revision = source.revision
        span = Self.span(anchor)
    }
    static func span(_ anchor:ResearchEvidence.Anchor) -> String {
        ResearchArchive.fingerprint(anchor.digest,[String(anchor.paragraph),String(anchor.offset)])
    }
    var key:String { ResearchArchive.fingerprint("origin-review",[document,revision,span]+(assertion.map { [$0] } ?? [])) }

    /// Conflicting simultaneous decisions stay unresolved. A later withdrawal invalidates
    /// the verification rather than falling back to an earlier decision.
    public static func current(_ history:[Self]) -> [String:Self] {
        Dictionary(grouping:history,by:\.key).compactMapValues { group in
            guard let latest = group.max(by:{ $0.checked < $1.checked }),
                  group.allSatisfy({ $0.checked != latest.checked || $0 == latest }) else { return nil }
            return latest
        }
    }
}

extension ResearchEvidence {
    public func applying(_ history:[ObservationReview]) -> Self {
        var copy = self
        let latest = ObservationReview.current(history)
        let reviewed = Set(history.map(\.key))
        for (index,a) in anchors.enumerated() where a.source > 0 && a.source <= sources.count {
            let source = sources[a.source-1]
            let key = ResearchArchive.fingerprint("origin-review",[source.document,source.revision,ObservationReview.span(a)])
            let specific = a.assertion.map { ResearchArchive.fingerprint("origin-review",[source.document,source.revision,ObservationReview.span(a),$0]) }
            let selected = specific.flatMap { reviewed.contains($0) ? $0 : nil } ?? key
            guard reviewed.contains(selected) else { continue }
            var review = latest[selected]
            if selected != key && reviewed.contains(key) {
                // A span-wide correction or withdrawal supersedes a narrower grant.
                if latest[key]?.action != .verified { review = nil }
            }
            let identity = !source.restricted && review?.action == .verified ? review?.origin : nil
            copy.anchors[index].observation = identity.map { ResearchArchive.fingerprint("observation-v2",[$0]) }
            copy.anchors[index].sharedSample = identity != nil && review?.sample.isEmpty == false
                ? review.map { ResearchArchive.fingerprint("sample",[$0.sample]) } : nil
        }
        return copy
    }

    /// Lack of a shared-sample identifier is not evidence of independent sampling.
    public func dependencies(for claim:String) -> [String:Set<String>] {
        var groups = [String:Set<String>]()
        for anchor in anchors where anchor.claim == claim {
            if let sample = anchor.sharedSample, let observation = anchor.observation {
                groups[sample, default:[]].insert(observation)
            }
        }
        return groups
    }
}

extension ResearchArchive {
    public mutating func record(_ review:ObservationReview) throws {
        guard let graph = evidence, graph.anchors.contains(where: { anchor in
            guard anchor.source > 0, anchor.source <= graph.sources.count else { return false }
            let source = graph.sources[anchor.source-1]
            return !source.restricted && source.document == review.document && source.revision == review.revision &&
                ObservationReview.span(anchor) == review.span && (review.assertion == nil || review.assertion == anchor.assertion)
        }) else { throw ResearchFailure("来源版本或引文已变化，无法核实。") }
        var history = originReviews ?? []
        if !history.contains(review) { history.append(review) }
        originReviews = history
        evidence = graph.applying(history)
    }

    /// A derived report inherits matching reviews only. Never copy unrelated review notes.
    public mutating func inheritReviews(from archives:[ResearchArchive]) {
        guard let graph = evidence else { return }
        let docs = Set(graph.sources.filter { !$0.restricted }.map(\.document))
        let history = archives.flatMap { $0.originReviews ?? [] }.filter { docs.contains($0.document) }
        for review in history { try? record(review) }
    }
}

extension ResearchEvidence.Anchor {
    /// Evidence of dependence is stronger than a difference in identifiers.
    /// A separate run or sample key alone cannot certify independent corroboration.
    public enum Connection: String, Sendable {
        case repeated, sharedControl, separateObservation, unresolved
    }
    public func connection(to other:Self) -> Connection {
        guard let observation, let second = other.observation else { return .unresolved }
        if observation == second { return .repeated }
        guard let sharedSample, let sample = other.sharedSample else { return .unresolved }
        return sharedSample == sample ? .sharedControl : .separateObservation
    }
}
