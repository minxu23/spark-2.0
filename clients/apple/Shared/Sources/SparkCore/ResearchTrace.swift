import Foundation

/// Scoped to an archive. No prompts, raw candidate identifiers or unselected text are retained.
public struct ResearchTrace: Codable, Sendable, Equatable {
    public struct Round: Codable, Sendable, Equatable {
        public let route: String
        public let lanes: [[String]]
        public let displayed, proposed: [String]
        public let openQuestions: [Int]
        public init(route:String, lanes:[[String]], displayed:[String], proposed:[String], open:[Int]) {
            self.route = route
            self.lanes = lanes.map { $0.map(Self.key) }
            self.displayed = displayed.map(Self.key)
            self.proposed = proposed.map(Self.key)
            self.openQuestions = open
        }
        static func key(_ id:String) -> String { ResearchArchive.fingerprint("document", [id]) }
    }
    public struct Selection: Codable, Sendable, Equatable {
        public let rounds: [Round]
        public let questions: [String]
        public let selected: [String]
        public let stop: String
        public var counterQuestions:[String]?
        public var refinedAfterSelection:Bool?
        public var questionRoutes:Bool?
        public var sectionRoutes:Bool?
        public var indexed, scanned, unreadable, roundsAllowed, callLimit, calls:Int?
        public private(set) var approved:[String]?
        public mutating func finalize(_ ids:[String], limit:Int, calls:Int) {
            approved = ids.map(Round.key)
            self.callLimit = limit
            self.calls = calls
        }
        public init(rounds:[Round], questions:[String], selected:[String], stop:String) {
            self.rounds = rounds
            self.questions = questions
            self.selected = selected.map(Round.key)
            self.stop = stop
        }
        public enum Fate: String { case restricted, unreadable, missed, rankedOut, declined, superseded, selected }
        public func fate(id:String, permitted:Bool, indexed:Bool) -> Fate {
            guard permitted else { return .restricted }
            guard indexed else { return .unreadable }
            let key = Round.key(id)
            if (approved ?? selected).contains(key) { return .selected }
            if selected.contains(key) { return .superseded }
            if rounds.contains(where: { $0.proposed.contains(key) }) { return .superseded }
            if rounds.contains(where: { $0.displayed.contains(key) }) { return .declined }
            return rounds.contains { $0.lanes.contains { $0.contains(key) } } ? .rankedOut : .missed
        }
    }

    /// One attempt from the start of the report pipeline. Retrieval is upstream.
    /// A replay's timings measure reconstruction only, never model latency.
    public struct Milestones: Codable, Sendable, Equatable {
        public internal(set) var resumed = false
        public internal(set) var bodyMS, completeDraftMS: Int?
        public internal(set) var firstNotesMS, firstChapterMS, draftMS, mainReviewMS, completedMS, publishedMS: Int?
    }
    public internal(set) var milestones: Milestones?
    public enum Inclusion: String, Codable, Sendable { case full, partial, reference, absent }
    public struct Delivery: Codable, Sendable, Equatable {
        public let stage, target: String
        public let entries: [Int:Inclusion]
        public internal(set) var counterIDs: [String]?
        /// Only the return of the model call confirms delivery. Crashes and
        /// transport failures leave the submission explicitly unconfirmed.
        public internal(set) var answered: Bool? = nil
        public internal(set) var responseMS: Int? = nil
        public enum Outcome: String, Codable, Sendable {
            case accepted, invalid, truncated, interrupted, cancelled
        }
        /// Wall duration includes queueing and transport. A failed request is never proof of delivery.
        public internal(set) var attemptMS: Int? = nil
        public internal(set) var outcome: Outcome? = nil
        public func inclusion(_ id:Int) -> Inclusion { entries[id] ?? .absent }

        init(stage:String, target:String, context:String, passages:[Int:ResearchCorpus.Passage]) {
            self.stage = stage
            self.target = target
            var seen = [Int:Inclusion]()
            for m in context.matches(of:/\[E([0-9]+)\]/) {
                guard let id = Int(m.1), let p = passages[id], seen[id] != .full else { continue }
                let rest = context[m.range.lowerBound...]
                var raw = p
                raw.assessment = nil
                // A numbered delivery must contain the entire reconstructed
                // packet, not just an E marker or a matching opening sentence.
                let numbered = (stage == ResearchPipeline.Stage.read.rawValue ||
                                stage == ResearchPipeline.Stage.challenge.rawValue)
                    && rest.hasPrefix("[E\(id)] 资料\(p.source)《")
                    && rest.hasPrefix(ResearchPipeline.SentenceBank([p]).formatted([p],
                        includeAssessment: stage == ResearchPipeline.Stage.read.rawValue))
                if numbered || rest.hasPrefix(p.citation) || rest.hasPrefix(raw.citation) {
                    seen[id] = .full
                } else if rest.hasPrefix(p.citation.dropLast(p.text.count)) {
                    let piece = rest.dropFirst(p.citation.count - p.text.count)
                    let n = min(8,max(2,p.text.count / 2))
                    if p.text.count > n, piece.hasPrefix(p.text.prefix(n)) { seen[id] = .partial }
                    else if seen[id] == nil { seen[id] = .reference }
                } else if seen[id] == nil { seen[id] = .reference }
            }
            entries = seen
        }
    }
    public var selection: Selection?
    /// Each part has alternatives. All the citations in one alternative are needed together.
    /// No prose is repeated. Revision, item and original-span fingerprints guard reuse.
    public struct Support: Codable, Sendable, Equatable {
        public let claim, signature: String
        public let part: Int
        public let alternatives: [[Int]]
        public let spans: [Int:String]
        public internal(set) var sentenceAnchors: [ResearchVersions.SentenceAnchor]? = nil
        static func key(_ item: ResearchVersions.Item) -> String {
            ResearchArchive.fingerprint("claim-proof", [item.id,item.kind,item.text,String(item.revision)] + item.evidence.map(String.init))
        }
    }
    public internal(set) var support: [Support]?

    /// Proofs are portable only for the same revision, complete clauses and located windows.
    /// Old archives may legitimately have no sentence-level record.
    static func checkedSupport(_ records:[Support], for item:ResearchVersions.Item,
                               digest:(Int)->String?) -> [Support]? {
        let count = ResearchPipeline.clauses(item).count
        let rows = records.filter { $0.claim == item.id }.sorted { $0.part < $1.part }
        guard count > 0, rows.map(\.part) == Array(1...count) else { return nil }
        let signature = Support.key(item)
        for row in rows {
            guard row.signature == signature, !row.alternatives.isEmpty else { return nil }
            var previous = [Set<Int>]()
            for group in row.alternatives {
                let ids = Set(group)
                guard ids.count == group.count, !ids.isEmpty, ids.isSubset(of:item.evidence),
                      !previous.contains(where:{ $0.isSubset(of:ids) || ids.isSubset(of:$0) }),
                      ids.allSatisfy({ id in
                          guard let expected = row.spans[id] else { return false }
                          return digest(id) == expected
                      }) else { return nil }
                previous.append(ids)
            }
        }
        return rows
    }

    public internal(set) var resolutions: [ResearchPipeline.Resolution]?
    public internal(set) var deliveries = [Delivery]()
    public internal(set) var retained = [Int]()
    public internal(set) var origins:[Int:Origin]?
    public internal(set) var locations:[Int:Location]?
    public internal(set) var followUps:[Search]?
    public internal(set) var windows = [Window]()
    public struct Window: Codable, Sendable, Equatable {
        public let id, source, paragraph, offset, length: Int
        public let digest: String
        public func quote(_ paragraphs:[String]) -> String? {
            guard paragraph > 0, paragraph <= paragraphs.count, length > 0, offset >= 0 else { return nil }
            let text = String(paragraphs[paragraph-1].dropFirst(offset).prefix(length))
            guard text.count == length, ResearchArchive.fingerprint("passage",[text]) == digest else { return nil }
            return text
        }

        init(_ p: ResearchCorpus.Passage) {
            id = p.id; source = p.source; paragraph = p.paragraph
            offset = p.offset; length = p.text.count
            digest = ResearchArchive.fingerprint("passage",[p.text])
        }
    }
    mutating func begin(_ passages:[ResearchCorpus.Passage]) {
        milestones = nil
        deliveries.removeAll()
        resolutions = nil
        support = nil
        retained.removeAll()
        windows = passages.map(Window.init)
    }
}

