import Foundation

/// A report revision is immutable. Keys stay attached to the original claim even after cuts.
public struct ResearchVersions: Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        case draft = "研究草稿", partial = "阶段报告", published = "正式报告"
    }
    public enum ConfidenceGrade: String, Codable, Sendable {
        case verified = "已核实", conditional = "有条件推论", contested = "存在未决反证"
    }
    public struct SentenceAnchor: Codable, Sendable, Equatable, Hashable {
        public let passage: Int
        public let sentence: Int
        public init(passage: Int, sentence: Int) {
            self.passage = passage
            self.sentence = sentence
        }
    }
    public struct Item: Codable, Sendable, Equatable {
        public let id: String
        public let section: Int
        public let kind: String
        public let text: String
        public let evidence: [Int]
        public let dependencies: [String]
        public let revision: Int
        public var observations: [String]? = nil
        public var analysis: String? = nil
        public var anchors: [SentenceAnchor]? = nil
        public var counterAnchors: [SentenceAnchor]? = nil
        public var confidence: ConfidenceGrade? = nil

        public init(id: String, section: Int, kind: String, text: String, evidence: [Int],
                    dependencies: [String], revision: Int, observations: [String]? = nil,
                    analysis: String? = nil, anchors: [SentenceAnchor]? = nil,
                    counterAnchors: [SentenceAnchor]? = nil, confidence: ConfidenceGrade? = nil) {
            self.id = id; self.section = section; self.kind = kind; self.text = text
            self.evidence = evidence; self.dependencies = dependencies; self.revision = revision
            self.observations = observations; self.analysis = analysis
            self.anchors = anchors; self.counterAnchors = counterAnchors; self.confidence = confidence
        }

        var line: String {
            let base = "【\(kind)】\(text) " + evidence.map { "[E\($0)]" }.joined()
            if confidence == .contested {
                let refs = Set((counterAnchors ?? []).map(\.passage)).sorted().map { "[E\($0)]" }.joined()
                return base + (refs.isEmpty ? "（存在未决反证）" : "（存在未决反证：\(refs)）")
            }
            return base
        }
        var proof: String { id + " " + line }
    }
    public struct Section: Codable, Sendable {
        public let number: Int
        public let task: String
        public var title: String
        public var items: [Item]
        var proof: String { (["第\(number)章 "+title] + items.map(\.proof)).joined(separator:"\n") }
    }
    /// Body claims signed out of all planned ones. Only a partly signed
    /// edition has it; its status stays `.partial` so older apps still read it.
    public struct Tally: Codable, Sendable, Equatable {
        public let signed, total: Int
    }
    public struct Version: Codable, Sendable {
        public let status: Status
        public let markdown: String
        public let sections: [Section]
        public let lead: [Item]
        public let pending: [String]
        public var tally: Tally? = nil
        public var label: String { tally.map { "部分签发 \($0.signed)/\($0.total)" } ?? status.rawValue }
        public var items: [Item] { sections.flatMap(\.items) + lead }

        /// A failed check reopens every dependent conclusion, even outside its chapter.
        public func affected(by ids: Set<String>) -> Set<String> {
            var result = ids
            var count = -1
            while count != result.count {
                count = result.count
                for item in items where !result.isDisjoint(with:item.dependencies) { result.insert(item.id) }
            }
            return result
        }
    }
    public struct Resolution: Codable, Sendable {
        public enum Action: String, Codable, Sendable {
            case retain, reject, narrow, remove, investigate, deferClaim
        }
        public let id: String
        public let action: Action
        public let reason: String
        public var requirements: [String]? = nil

        var brief: String {
            let list = (requirements ?? []).enumerated().map { "条件\($0.offset + 1) \($0.element)" }
            return ([id+" "+action.rawValue+" "+reason] + list).joined(separator:"\n")
        }
    }
    public struct Issue: Codable, Sendable {
        public let target: Item
        public let objection: String
        public let decision: Resolution
        public let result: String
        public let closed: Bool
    }
    public internal(set) var propositions:[Proposition]?
    public internal(set) var omissions:[Omission]?
    public internal(set) var taskKey, topicKey: String?
    public internal(set) var directPending: [String]?
    public internal(set) var signingComplete: Bool?
    public var versions: [Version] = []
    public var issues: [Issue] = []
    public var conditionReviews: [ConditionReview]?
    public var parallelIssues: [ParallelIssue]?
    public var scannedClaims: [String]?
    public var log: [String] = []
    public var sourceKeys: [String] = []
    public var current: Version? { versions.last }
    public var firstDraft: Version? { versions.first }

    static func checkTargets(_ received: [String], expected: [String]) throws {
        guard received.count == Set(received).count, Set(received) == Set(expected) else {
            throw ResearchFailure("异议、处理决定和改稿编号必须逐项对应，不可遗漏、重复或新增。需要 "+expected.joined(separator:"、"))
        }
    }
}

extension ResearchArchive {
    public var affectedClaims: Set<String> {
        let readings:[Amendment] = reviews.flatMap { review in review.readings?.flatMap { $0 } ?? review.changes }
        let changed = readings.filter { $0.effect == .weakens || $0.effect == .overturns }
        let ids = Set(changed.map(\.claim))
        return versions?.current?.affected(by:ids) ?? ids
    }
}


extension ResearchPipeline {
    /// Reuse needs stable source order and calibrated additions. Anything else gets a full run.
    func incrementalPlan(keys:[String]) -> (originals:[Part],changed:Set<Int>,added:[Int])? {
        guard let prior, prior.question == question, let history = prior.versions,
              let last = history.current, last.status == .published,
              prior.inputs?.chapters == chapterLimit, !history.sourceKeys.isEmpty,
              keys.count > history.sourceKeys.count, keys.starts(with:history.sourceKeys),
              sourceIdentities.count == keys.count else { return nil }
        let start = history.sourceKeys.count
        var changed = Set<Int>()
        for i in start..<keys.count {
            let fingerprint = ResearchArchive.fingerprint(sourceIdentities[i],corpus.sources[i].paragraphs)
            let reviews = prior.reviews.filter { $0.source == fingerprint }
            guard !reviews.isEmpty, reviews.allSatisfy({ $0.branch == nil }) else { return nil }
            let ids = Set(reviews.flatMap(\.changes).filter { $0.effect != .insufficient && $0.effect != .differentPeriod }.map(\.claim))
            guard !ids.isEmpty else { return nil }
            for key in ids {
                guard let claim = last.items.first(where:{ $0.id == key }) else { return nil }
                if claim.section > 0 { changed.insert(claim.section) }
                else {
                    for part in last.sections where part.items.contains(where:{ claim.dependencies.contains($0.id) }) {
                        changed.insert(part.number)
                    }
                }
            }
        }
        let added = corpus.batches.flatMap { $0 }.filter { $0.source > start }.map(\.id)
        guard !changed.isEmpty, !added.isEmpty else { return nil }
        return (last.sections,changed,added)
    }
}
