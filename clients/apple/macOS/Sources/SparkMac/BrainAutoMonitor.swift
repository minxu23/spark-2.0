import Foundation
import SparkCore

/// Incremental ingest-to-Today monitor backed by `BrainPersistentIndex.checked_events`.
/// - Zero model/network calls on routine refreshes.
/// - Same-origin reposts with identical figures are silently merged.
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
    }

    static func run(
        scopeSpace: String,
        articles: [Article],
        hidden: Set<String>,
        baselines: [ResearchArchive],
        index: BrainPersistentIndex
    ) async throws -> EvaluationResult {
        _ = try await index.sync(articles: articles, hidden: hidden, mode: .delta)
        let eligible = articles.filter {
            !hidden.contains($0.id)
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

        // Build lookup of known primary origin -> quantitative mentions from baseline articles
        let baselineByID = Dictionary(eligible.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var baselineOrigins = [UUID: [String: Set<String>]]()
        for archive in indexedArchives {
            var map = [String: Set<String>]()
            for id in archive.inputs?.ids ?? [] {
                guard let a = baselineByID[id] else { continue }
                let prov = BrainDocumentProvenance.extract(from: a)
                if let key = prov.originKey {
                    map[key, default: []].formUnion(prov.quantitativeMentions)
                }
            }
            baselineOrigins[archive.id] = map
        }

        for article in eligible {
            try Task.checkCancellation()
            let material = ReviewScope.Material(article, localLibrary: true)
            guard !material.withheld, !material.restricted, material.permission == .modelAllowed else { continue }
            let prov = BrainDocumentProvenance.extract(from: article)
            let docRev = material.evidenceSource.revision

            for archive in indexedArchives {
                if try await index.hasChecked(scopeSpace: scopeSpace, archiveID: archive.id, docID: article.id, revision: docRev) {
                    skippedCached += 1
                    continue
                }
                scannedNew += 1

                // Detect exact syndicated repost (same originKey, same or subset quantitative figures, not direct doc)
                let archiveBaselineIDs = Set(archive.inputs?.ids ?? [])
                if !archiveBaselineIDs.contains(article.id),
                   let originKey = prov.originKey,
                   let priorQuants = baselineOrigins[archive.id]?[originKey] {
                    let currentQuants = Set(prov.quantitativeMentions)
                    if currentQuants.isEmpty || currentQuants.isSubset(of: priorQuants) {
                        silencedReposts += 1
                        try await index.recordCheck(scopeSpace: scopeSpace, archiveID: archive.id, docID: article.id, revision: docRev, proposalJSON: nil)
                        continue
                    }
                    // Same origin with changed quantitative numbers -> surface high-priority correction proposal!
                    let directIDs = archive.claims.map(\.id)
                    if !directIDs.isEmpty {
                        let key = ResearchArchive.fingerprint("origin-correction", [archive.id.uuidString, prov.docID, docRev])
                        let stored = StoredProposal(
                            id: key,
                            sourceID: article.id,
                            document: material.evidenceSource.document,
                            revision: docRev,
                            report: archive.id,
                            direct: Array(directIDs.prefix(4)),
                            dependent: [],
                            reason: "同源资料数值变化，需核对旧判断",
                            changedCitation: true
                        )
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
        var active = [StoredProposal]()
        var seen = Set<String>()
        for (docID, json) in try await index.storedProposals(scopeSpace: scopeSpace, archiveIDs: archiveIDs) {
            guard allowedIDs.contains(docID),
                  let proposal = try? decoder.decode(StoredProposal.self, from: Data(json.utf8)),
                  seen.insert(proposal.id).inserted else { continue }
            active.append(proposal)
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
            missingEvidenceIndex: missingCount
        )
    }
}
