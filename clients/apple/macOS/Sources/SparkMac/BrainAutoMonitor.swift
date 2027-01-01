import Foundation
import SparkCore

/// Incremental ingest-to-Today monitor backed by `BrainPersistentIndex.checked_events`.
/// - Zero model/network calls on routine refreshes.
/// - Same-origin reposts with matching assertion text are silently merged.
/// - Direct edits, quantitative corrections, and new relevant counter-evidence surface in Today.
/// - Revoked/folded documents are purged and never surfaced.
enum BrainAutoMonitor {
    struct StoredProposal: Codable, Sendable, Equatable, Identifiable {
        let id: String
        let sourceID: String
        let document: String
        let revision: String
        let report: UUID
        let direct: [String]
        let dependent: [String]
        let reason: String
        let changedCitation: Bool
    }

    struct EvaluationResult: Sendable {
        let proposals: [StoredProposal]
        let scannedNew: Int
        let skippedCached: Int
        let silencedReposts: Int
        let trackedArchives: Int
        let missingEvidenceIndex: Int
        let incomplete: Bool
        let scannedDocuments: Set<String>
    }

    static func run(
        scopeSpace: String,
        articles: [Article],
        hidden: Set<String>,
        baselines: [ResearchArchive],
        index: BrainPersistentIndex,
        originals: [Article] = [],
        missing: Set<String> = []
    ) async throws -> EvaluationResult {
        let counts = Dictionary(grouping: articles + originals, by: \.id)
        let rejected = Set(counts.compactMap { $0.value.count == 1 ? nil : $0.key })
        let hidden = hidden.union(rejected)
        _ = try await index.sync(articles: articles + originals, hidden: hidden.union(missing), mode: .delta)
        let eligible = articles.filter {
            !hidden.contains($0.id) && !missing.contains($0.id)
                && TopicSearch.eligible($0, includingGuides: false)
                && ReviewPermission.forArticle($0, localLibrary: true) == .modelAllowed
                && ResearchInspection.access($0) == .normal
        }
        let allowedIDs = Set(eligible.map(\.id))
        let indexedArchives = baselines.filter { $0.evidence != nil }
        let missingCount = baselines.count - indexedArchives.count
        let archiveIDs = Set(indexedArchives.map(\.id))
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        var scannedNew = 0
        var skippedCached = 0
        var silencedReposts = 0

        // Inputs outside the recent window can explain an origin, but are not new events.
        let approved = (eligible + originals).filter {
            !hidden.contains($0.id) && !missing.contains($0.id) &&
            TopicSearch.eligible($0, includingGuides: false) &&
            ReviewPermission.forArticle($0, localLibrary: true) == .modelAllowed && ResearchInspection.access($0) == .normal
        }
        let byID = Dictionary(approved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var origins = [UUID: [String: [Article]]]()
        var covered = Set<String>()
        var scopes = [UUID: String]()
        var incomplete = missingCount != 0 || !missing.isEmpty || eligible.count != articles.count
        for archive in indexedArchives {
            var inputs = [String]()
            for id in archive.inputs?.ids ?? [] {
                guard let original = byID[id] else { incomplete = true; continue }
                let prov = BrainDocumentProvenance.extract(from: original)
                let old = ReviewScope.Material(original, localLibrary: true).evidenceSource
                guard archive.evidence?.sources.contains(old) == true else { incomplete = true; continue }
                if let key = prov.originKey { origins[archive.id, default: [:]][key, default: []].append(original) }
                inputs += [old.document, old.revision, prov.originKey ?? ""]
            }
            let keys = archive.claims.map { $0.id + $0.text } + archive.reviews.map { $0.id.uuidString }
            scopes[archive.id] = ResearchArchive.fingerprint("scope", [scopeSpace]) + "/" + ResearchArchive.fingerprint("monitor-v2", [scopeSpace, archive.id.uuidString] + keys + inputs)
        }
        var active = [StoredProposal]()
        var seen = Set<String>()

        for article in eligible {
            try Task.checkCancellation()
            let material = ReviewScope.Material(article, localLibrary: true)
            guard !material.withheld, !material.restricted, material.permission == .modelAllowed else { incomplete = true; continue }
            if !indexedArchives.isEmpty { covered.insert(article.id) }
            let prov = BrainDocumentProvenance.extract(from: article)
            let docRev = material.evidenceSource.revision

            for archive in indexedArchives {
                guard let scopeSpace = scopes[archive.id] else { continue }
                if try await index.hasChecked(scopeSpace: scopeSpace, archiveID: archive.id, docID: article.id, revision: docRev) {
                    skippedCached += 1
                    continue
                }
                scannedNew += 1

                if archive.inputs?.ids.contains(article.id) != true, let key = prov.originKey,
                   let prior = origins[archive.id]?[key], let graph = archive.evidence {
                    let fingerprint = Self.assertion(article)
                    if !fingerprint.isEmpty && prior.contains(where: { Self.assertion($0) == fingerprint }) {
                        silencedReposts += 1
                        try await index.recordCheck(scopeSpace: scopeSpace, archiveID: archive.id, docID: article.id, revision: docRev)
                        continue
                    }
                    let documents = Set(prior.map { ReviewScope.Material($0, localLibrary: true).evidenceSource.document })
                    let linked = Set(graph.anchors.compactMap { anchor -> String? in
                        guard anchor.source > 0, anchor.source <= graph.sources.count,
                              documents.contains(graph.sources[anchor.source-1].document) else { return nil }
                        return anchor.claim
                    })
                    let targets = linked.intersection(archive.claims.map(\.id))
                    if !targets.isEmpty {
                        let affected = archive.versions?.current?.affected(by: targets) ?? targets
                        let values = Set(prior.flatMap { BrainDocumentProvenance.extract(from: $0).quantitativeMentions })
                        let numeric = !Set(prov.quantitativeMentions).subtracting(values).isEmpty
                        let stored = StoredProposal(
                            id: ResearchArchive.fingerprint("origin-change", [scopeSpace, material.evidenceSource.document, docRev] + targets.sorted()),
                            sourceID: article.id, document: material.evidenceSource.document,
                            revision: docRev, report: archive.id, direct: targets.sorted(),
                            dependent: affected.subtracting(targets).sorted(),
                            reason: numeric ? "同源资料数值或口径有差异，需核对原始观测" : "同源表述有差异，需核对方向和条件",
                            changedCitation: true)
                        let json = String(decoding: try encoder.encode(stored), as: UTF8.self)
                        try await index.recordCheck(scopeSpace: scopeSpace, archiveID: archive.id, docID: article.id, revision: docRev, proposalJSON: json)
                        continue
                    }
                }

                // Evaluate direct citation change or un-cited relevance via SparkBrain.proposals
                let found = try SparkBrain.proposals(source: material.evidenceSource, paragraphs: material.paragraphs, in: [archive])
                if let first = found.first {
                    let stored = StoredProposal(
                        id: first.id,
                        sourceID: article.id,
                        document: first.document,
                        revision: first.revision,
                        report: first.report,
                        direct: first.direct.sorted(),
                        dependent: first.dependent.sorted(),
                        reason: first.reason,
                        changedCitation: first.changedCitation
                    )
                    let json = String(decoding: try encoder.encode(stored), as: UTF8.self)
                    try await index.recordCheck(scopeSpace: scopeSpace, archiveID: archive.id, docID: article.id, revision: docRev, proposalJSON: json)
                } else {
                    try await index.recordCheck(scopeSpace: scopeSpace, archiveID: archive.id, docID: article.id, revision: docRev, proposalJSON: nil)
                }
            }
        }

        // Load active stored proposals filtered strictly to currently authorized, non-hidden docs.
        let revisions = Dictionary(eligible.map { ($0.id, ReviewScope.Material($0, localLibrary: true).evidenceSource) },
                                   uniquingKeysWith: { first, _ in first })
        for id in archiveIDs {
            guard let scope = scopes[id] else { continue }
            for (docID, json) in try await index.storedProposals(scopeSpace: scope, archiveIDs: [id]) {
                guard allowedIDs.contains(docID), let current = revisions[docID],
                      let proposal = try? decoder.decode(StoredProposal.self, from: Data(json.utf8)),
                      proposal.report == id, proposal.sourceID == docID,
                      proposal.document == current.document, proposal.revision == current.revision,
                      seen.insert(proposal.id).inserted else { continue }
                active.append(proposal)
            }
        }
        active.sort { a, b in
            if a.changedCitation != b.changedCitation { return a.changedCitation }
            return a.id < b.id
        }
        return EvaluationResult(
            proposals: active,
            scannedNew: scannedNew,
            skippedCached: skippedCached,
            silencedReposts: silencedReposts,
            trackedArchives: indexedArchives.count,
            missingEvidenceIndex: missingCount, incomplete: incomplete, scannedDocuments: covered
        )
    }

    /// Remove attribution wrappers only. Preserve negation, direction, qualifiers,
    /// decimal points and units. Equal sets of numbers are not proof of repetition.
    private static func assertion(_ article: Article) -> String {
        article.sections.joined(separator: " ")
            .replacing(/(?i)(?:据\s*)?(?:https?:\/\/doi\.org\/|doi:)?10\.[0-9]{4,9}\/[a-z0-9._\/-]+(?:\s*报道)?/, with: "")
            .replacing(/^在|来源[：:]?\s*[。]?$/, with: "")
            .replacing(/[\s，。]/, with: "")
    }
}
