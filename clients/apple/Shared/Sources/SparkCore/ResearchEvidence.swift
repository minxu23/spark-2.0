import Foundation

/// A local projection of the citations of one immutable report. A URL identifies a
/// carrier. Only provenance review may link independent carriers to one observation.
public struct ResearchEvidence: Codable, Sendable {
    public struct Source: Codable, Sendable, Equatable {
        public let document: String
        public let carrier: String?
        public let revision: String
        public let restricted: Bool
        public let external: Bool

        public init(id: String, carrier: String?, paragraphs: [String], restricted: Bool = false,
                    external: Bool = false) {
            document = ResearchArchive.fingerprint("document", [id])
            self.carrier = carrier.flatMap { $0.isEmpty ? nil : ResearchArchive.fingerprint("carrier", [$0]) }
            revision = ResearchArchive.fingerprint("revision", paragraphs)
            self.restricted = restricted
            self.external = external
        }
    }

    public struct Anchor: Codable, Sendable, Equatable {
        public let evidence: Int
        public let claim: String
        public let source: Int
        public let paragraph: Int
        public let offset: Int
        public let length: Int
        public let digest: String
        public let paragraphDigest: String?
        public internal(set) var observation: String?
        public internal(set) var assertion: String? = nil
        public internal(set) var sharedSample: String? = nil

        public func matches(_ paragraphs: [String]) -> Bool {
            guard paragraph > 0, paragraph <= paragraphs.count, offset >= 0, length > 0 else { return false }
            let raw = paragraphs[paragraph - 1]
            if let paragraphDigest, ResearchArchive.fingerprint("paragraph", [raw]) != paragraphDigest { return false }
            let fragment = raw.dropFirst(offset).prefix(length)
            return fragment.count == length &&
                ResearchArchive.fingerprint("passage", [String(fragment)]) == digest
        }
    }

    public struct Delta: Sendable, Equatable {
        public let added: Set<String>
        public let revised: Set<String>
        public let missing: Set<String>
        public let repeats: Set<String>
        public let affected: Set<String>
        public let unavailable: Set<String>
        public let dependencies: [String:Set<String>]
    }

    public let sources: [Source]
    public internal(set) var anchors: [Anchor]
    public let unlocated: Set<String>
    // One digest per cited document, never a second copy of the article.
    private var contextDigests: [String:String]?

    /// reviewedOrigins is keyed by E-number, not by a document or its topic.
    /// Omitted for machine suggestions, shared URLs and unreviewed attributions.
    public init(corpus: ResearchCorpus, sources: [Source], claims: [ResearchArchive.Claim],
                reviewedOrigins: [Int:String] = [:], versions: ResearchVersions? = nil) throws {
        guard sources.count == corpus.sources.count,
              Set(sources.map(\.document)).count == sources.count,
              Set(claims.map(\.id)).count == claims.count,
              zip(sources, corpus.sources).allSatisfy({ source, text in
                  source.revision == ResearchArchive.fingerprint("revision", text.paragraphs)
              }) else { throw ResearchFailure("证据与资料版本不匹配。") }
        self.sources = sources
        let passages = Dictionary(uniqueKeysWithValues: corpus.batches.flatMap { $0 }.map { ($0.id, $0) })
        var rows = [Anchor]()
        var unresolved = Set<String>()
        for claim in claims {
            if claim.citations.isEmpty { unresolved.insert(claim.id) }
            let counters = versions?.current?.items.first { $0.id == claim.id && $0.line == claim.text }?.counterAnchors ?? []
            for e in Set(claim.citations).union(counters.map(\.passage)).sorted() {
                guard let p = passages[e] else { unresolved.insert(claim.id); continue }
                let origin = reviewedOrigins[e]?.trimmingCharacters(in:.whitespacesAndNewlines)
                let key = origin.flatMap { value in
                    value.isEmpty || sources[p.source - 1].restricted ? nil :
                        ResearchArchive.fingerprint("observation-v2", [value])
                }
                let anchor = Anchor(evidence:e, claim:claim.id, source:p.source, paragraph:p.paragraph,
                                    offset:p.offset, length:p.text.count,
                                    digest:ResearchArchive.fingerprint("passage", [p.text]),
                                    paragraphDigest:ResearchArchive.fingerprint("paragraph", [corpus.sources[p.source-1].paragraphs[p.paragraph-1]]),
                                    observation:key, assertion:ResearchArchive.fingerprint("assertion",[claim.kind.rawValue,claim.text]))
                guard anchor.matches(corpus.sources[p.source - 1].paragraphs) else {
                    throw ResearchFailure("无法将引文定位回原段落。")
                }
                if sources[p.source - 1].restricted { unresolved.insert(claim.id) }
                rows.append(anchor)
            }
        }
        anchors = rows
        unlocated = unresolved
        var contexts = [String:String]()
        for (n,links) in Dictionary(grouping:rows,by:\.source) {
            let source = sources[n-1]
            guard !source.restricted, !source.external else { continue }
            contexts[source.document] = Self.context(corpus.sources[n-1].paragraphs, links)
        }
        contextDigests = contexts
    }

    private static func context(_ paragraphs:[String], _ links:[Anchor]) -> String {
        let positions = Set(links.map(\.paragraph))
        let rest = paragraphs.enumerated().compactMap { positions.contains($0.offset+1) ? nil : $0.element }
        return ResearchArchive.fingerprint("context-\(paragraphs.count)", rest)
    }

    /// Only narrow the window when everything outside a single changed paragraph
    /// is proved unchanged. Insertions, moves, carrier copies and old archives
    /// fall back to the regular full-document review.
    public func singleCorrection(_ paragraphs:[String], document:String, targets:[Anchor]) -> String? {
        guard let digest = contextDigests?[document],
              let index = sources.firstIndex(where:{ $0.document == document }),
              targets.allSatisfy({ $0.source == index+1 }) else { return nil }
        let links = anchors.filter { $0.source == index+1 }
        guard Self.context(paragraphs,links) == digest else { return nil }
        let changed = Set(links.filter { !$0.matches(paragraphs) }.map(\.paragraph))
        guard changed.count == 1, let p = changed.first, p > 0, p <= paragraphs.count,
              !targets.isEmpty, targets.allSatisfy({ $0.paragraph == p }),
              !paragraphs[p-1].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        return paragraphs[p-1]
    }

    public func observations(for claim: String) -> Set<String> {
        Set(anchors.filter { $0.claim == claim }.compactMap(\.observation))
    }

    /// current must be a complete permitted local snapshot. External sources may
    /// be absent on device. They cannot silently be treated as withdrawn.
    public func compare(_ current: [Source], version: ResearchVersions.Version? = nil,
                        paragraphs: [String:[String]] = [:]) -> Delta {
        let old = sources.filter { !$0.external }
        let latest = Dictionary(grouping:current.filter { !$0.external }, by:\.document)
        let previous = Set(old.map(\.document))
        let missing = previous.subtracting(latest.keys)
        var revised = Set<String>(), repeats = Set<String>(), added = Set<String>()
        var links = [String:Set<String>]()
        let knownCarriers = Dictionary(grouping:old.filter { $0.carrier != nil }, by: \.carrier)
        var content = Set(old.map(\.revision))
        var proposedCarriers = Set<String>()
        var unavailable = Set<String>()
        let bySource = Dictionary(grouping:anchors, by: \.source)
        let sourceNumbers = Dictionary(grouping:sources.indices, by:{ sources[$0].document })

        func invalidate(_ prior: Source, _ row: Source?) {
            let raw = row.flatMap { paragraphs[$0.document] }
            let valid = raw.map { ResearchArchive.fingerprint("revision", $0) == row?.revision } == true
            for number in sourceNumbers[prior.document] ?? [] {
                for link in bySource[number + 1] ?? [] {
                    if let row, !row.restricted, row.carrier == prior.carrier,
                       let raw, valid, link.matches(raw) { continue }
                    links[row?.document ?? prior.document,default:[]].insert(link.claim)
                    if row == nil || row?.restricted == true { unavailable.insert(link.claim) }
                }
            }
        }
        for source in old {
            guard let rows = latest[source.document], rows.count == 1, let row = rows.first else {
                invalidate(source,nil)
                continue
            }
            if row != source {
                revised.insert(row.document)
                invalidate(source,row)
            }
        }
        for id in Set(latest.keys).subtracting(previous).sorted() {
            guard let rows = latest[id], rows.count == 1, let row = rows.first, !row.restricted else { continue }
            if content.contains(row.revision) { repeats.insert(id); continue }
            if let carrier = row.carrier, !proposedCarriers.insert(carrier).inserted {
                repeats.insert(id)
                continue
            }
            if let previous = knownCarriers[row.carrier] {
                // An updated paper can arrive at a new path with a new Spark ID.
                // It can change an existing observation but never adds a second vote.
                revised.insert(id)
                for prior in previous { invalidate(prior,row) }
            } else { added.insert(id) }
            content.insert(row.revision)
        }
        let direct = Set(links.values.flatMap { $0 })
        return Delta(added:added, revised:revised, missing:missing, repeats:repeats,
                     affected:version?.affected(by:direct) ?? direct,
                     unavailable:version?.affected(by:unavailable) ?? unavailable, dependencies:links)
    }
}
