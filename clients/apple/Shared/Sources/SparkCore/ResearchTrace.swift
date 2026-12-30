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
        public internal(set) var firstNotesMS, firstChapterMS, draftMS, completedMS: Int?
    }
    public internal(set) var milestones: Milestones?
    public enum Inclusion: String, Codable, Sendable { case full, partial, reference, absent }
    public struct Delivery: Codable, Sendable, Equatable {
        public let stage, target: String
        public let entries: [Int:Inclusion]
        /// Only the return of the model call confirms delivery. Crashes and
        /// transport failures leave the submission explicitly unconfirmed.
        public internal(set) var answered: Bool? = nil
        public internal(set) var responseMS: Int? = nil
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
                if rest.hasPrefix(p.citation) || rest.hasPrefix(raw.citation) {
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
    public internal(set) var resolutions: [ResearchPipeline.Resolution]?
    public internal(set) var deliveries = [Delivery]()
    public internal(set) var retained = [Int]()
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
        retained.removeAll()
        windows = passages.map(Window.init)
    }
}

