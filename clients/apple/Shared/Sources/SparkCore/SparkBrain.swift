import Foundation

/// Local, read-only triage for ONE material across already authorized archives.
/// The absence of other documents in an event says nothing about their availability.
public enum SparkBrain {
    public enum Change: Sendable {
        /// Use the same stable ID and paragraph representation used when archiving.
        case received(ResearchEvidence.Source, paragraphs: [String])
        /// Explicit loss of access or removal of this document only.
        case withdrawn(ResearchEvidence.Source)
    }

    public struct Impact: Equatable, Sendable {
        public enum Reason: Equatable, Sendable {
            case changedDocument, relatedEdition, restricted, unavailable
        }
        public let report: UUID
        public let reason: Reason
        /// Evidence numbers and claim IDs are local to this report.
        public let evidence: Set<Int>
        public let direct: Set<String>
        public let dependent: Set<String>
    }

    public struct Assessment: Equatable, Sendable {
        public let impacts: [Impact]
        /// Known document or carrier, without a detected change to cited passages.
        public let unchanged: Set<UUID>
        /// A missing graph cannot establish the absence of a relationship.
        public let withoutEvidenceIndex: Set<UUID>
    }

    /// An empty impact list is not a judgement about the meaning of a new article.
    /// No model calls, file reads or report mutations take place here.
    public static func assess(_ change: Change, in archives: [ResearchArchive]) throws -> Assessment {
        let source: ResearchEvidence.Source
        let content: [String]?
        let withdrawal: Bool
        switch change {
        case let .received(item, paragraphs):
            withdrawal = false
            source = item
            if item.restricted {
                content = nil
            } else {
                guard ResearchArchive.fingerprint("revision", paragraphs) == item.revision else {
                    throw ResearchFailure("资料内容与版本不符，无法判断引用变化。")
                }
                content = paragraphs
            }
        case .withdrawn(let item):
            withdrawal = true
            source = item
            content = nil
        }
        guard !source.external else { throw ResearchFailure("本机资料变更不能用于判断外部来源是否撤回。") }
        var impacts = [Impact]()
        var unchanged = Set<UUID>()
        var unknown = Set<UUID>()
        var seen = Set<UUID>()
        for archive in archives {
            try Task.checkCancellation()
            guard seen.insert(archive.id).inserted else { throw ResearchFailure("研究档案编号重复。") }
            guard let graph = archive.evidence,
                  graph.anchors.allSatisfy({ $0.source > 0 && $0.source <= graph.sources.count }) else {
                unknown.insert(archive.id)
                continue
            }
            let local = graph.sources.indices.filter { !graph.sources[$0].external }
            let exact = local.filter { graph.sources[$0].document == source.document }
            // Retraction of a reprint must never withdraw the original. For an
            // unseen edition, a shared carrier is a reason to check, not a vote.
            let matches = exact.isEmpty && content != nil && source.carrier != nil
                ? local.filter { graph.sources[$0].carrier == source.carrier } : exact
            guard !matches.isEmpty else { continue }
            let numbers = Set(matches.map { $0 + 1 })
            let affected = graph.anchors.filter { link in
                guard numbers.contains(link.source) else { return false }
                let prior = graph.sources[link.source - 1]
                if withdrawal { return true }
                if prior == source { return false }
                guard let content else { return true }
                if prior.carrier != source.carrier || prior.restricted { return true }
                if prior.revision == source.revision { return false }
                return link.paragraphDigest == nil || !link.matches(content)
            }
            guard !affected.isEmpty else {
                unchanged.insert(archive.id)
                continue
            }
            let direct = Set(affected.map(\.claim))
            let all = archive.versions?.current?.affected(by: direct) ?? direct
            let reason: Impact.Reason
            if withdrawal { reason = .unavailable }
            else if source.restricted { reason = .restricted }
            else { reason = exact.isEmpty ? .relatedEdition : .changedDocument }
            impacts.append(Impact(report: archive.id, reason: reason,
                                  evidence: Set(affected.map(\.evidence)), direct: direct,
                                  dependent: all.subtracting(direct)))
        }
        return Assessment(impacts: impacts, unchanged: unchanged, withoutEvidenceIndex: unknown)
    }
}
