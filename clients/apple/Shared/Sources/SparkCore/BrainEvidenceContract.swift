import Foundation

/// Client projection, never a capability. A receipt contains neither quotes nor paths.
/// The resolver is supplied by the current, local access scope on *each* action.
public struct BrainEvidenceContract: Codable, Sendable, Equatable {
    public enum Access: String, Codable, Sendable { case available, changed, denied, unlocated }
    public struct Card: Codable, Equatable, Sendable {
        public let id, document, revision: String
        public let passage, paragraph, offset, length: Int
        public let sentences, counterSentences: [Int]
        public let observation, sample: String?
        public let access: Access
        public var canOpen: Bool { access == .available }
    }
    public struct Clause: Codable, Equatable, Sendable {
        public let part: Int
        /// OR between groups, AND within one group. Empty means no usable proof.
        public let alternatives: [[String]]
    }
    public let archive: UUID
    public let claim: String
    public let cards: [Card]
    public let clauses: [Clause]
    public let complete: Bool
    public let requiresNewExternalConsent: Bool
    public var canConfirm: Bool { complete && cards.allSatisfy(\.canOpen) }

    /// Excluding a document denies it. The caller reopens local materials after checking
    /// current permissions. External material must enter through a new approved snapshot.
    public typealias Materials = [String: [String]]

    public init(_ report: ResearchArchive, claim key: String, permitted: Materials) {
        archive = report.id
        claim = key
        requiresNewExternalConsent = true
        guard let graph = report.evidence, let subject = report.claims.first(where: { $0.id == key }),
              report.claims.filter({ $0.id == key }).count == 1 else {
            cards = []; clauses = []; complete = false
            return
        }
        let unit = report.versions?.current?.items.first { $0.id == key && $0.line == subject.text }
        let rows = Dictionary(grouping: graph.anchors.filter { $0.claim == key }, by: \.evidence)
        var byID = [Int: Card]()
        for n in subject.citations {
            guard let matches = rows[n], matches.count == 1, let a = matches.first,
                  a.source > 0, a.source <= graph.sources.count else { continue }
            let source = graph.sources[a.source - 1]
            let id = ResearchArchive.fingerprint("brain-anchor-v1", [source.document, source.revision,
                String(a.paragraph), String(a.offset), String(a.length), a.digest])
            let positive = (unit?.anchors ?? []).filter { $0.passage == n }.map(\.sentence)
            let negative = (unit?.counterAnchors ?? []).filter { $0.passage == n }.map(\.sentence)
            var access = Access.denied
            if !source.restricted, !source.external, let current = permitted[source.document] {
                if ResearchArchive.fingerprint("revision", current) != source.revision {
                    access = .changed
                } else if a.matches(current),
                          a.assertion == ResearchArchive.fingerprint("assertion",[subject.kind.rawValue, subject.text]) {
                    let text = String(current[a.paragraph - 1].dropFirst(a.offset).prefix(a.length))
                    let count = ResearchPipeline.SentenceBank.splitSentences(text).count
                    access = (positive + negative).allSatisfy { $0 > 0 && $0 <= count } ? .available : .unlocated
                } else { access = .unlocated }
            }
            let visible = access == .available
            byID[n] = Card(id: id, document: source.document, revision: source.revision, passage: n,
                           paragraph: a.paragraph, offset: a.offset, length: a.length,
                           sentences: visible ? positive : [], counterSentences: visible ? negative : [],
                           observation: visible ? a.observation : nil, sample: visible ? a.sharedSample : nil, access: access)
        }
        cards = subject.citations.compactMap { byID[$0] }
        let proof = unit.flatMap { item in
            ResearchTrace.checkedSupport(report.trace?.support ?? [], for: item) { rows[$0]?.first?.digest }
        }
        clauses = (proof ?? []).map { row in
            Clause(part: row.part, alternatives: row.alternatives.compactMap { group in
                let valid = group.compactMap { byID[$0] }.filter {
                    $0.canOpen && ($0.counterSentences.isEmpty || !$0.sentences.isEmpty)
                }
                return valid.count == group.count ? valid.map(\.id) : nil
            })
        }
        complete = !graph.unlocated.contains(key) && cards.count == subject.citations.count &&
            !clauses.isEmpty && clauses.allSatisfy { !$0.alternatives.isEmpty }
    }

    /// Reject a stale or modified request even if a client retained a once valid card.
    public func quote(_ card: Card, in report: ResearchArchive, permitted: Materials, sentence: Int? = nil) -> String? {
        let fresh = Self(report, claim: claim, permitted: permitted)
        guard archive == report.id, fresh.cards.contains(card), card.canOpen,
              let current = permitted[card.document], card.paragraph > 0, card.paragraph <= current.count else { return nil }
        let text = String(current[card.paragraph - 1].dropFirst(card.offset).prefix(card.length))
        guard let sentence else { return text }
        guard (card.sentences + card.counterSentences).contains(sentence) else { return nil }
        let spans = ResearchPipeline.SentenceBank.splitSentences(text)
        guard sentence > 0, sentence <= spans.count else { return nil }
        return spans[sentence - 1].text
    }

    public func revalidate(in report: ResearchArchive, permitted: Materials) -> Bool {
        let fresh = Self(report, claim: claim, permitted: permitted)
        return fresh == self && fresh.canConfirm
    }
}
