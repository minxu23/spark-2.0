import Foundation

/// Stable identifiers and counters only. Never ship prompts, private drafts, or model names
/// in a progress event. Fetch the complete manuscript through the authorized local session.
public struct BrainTaskEvent: Codable, Equatable, Sendable {
    public struct Wait: Codable, Equatable, Sendable {
        public let attempt: Int
        public let stage: String
        public let sinceMS: Int64
    }
    public let topic, task: String
    public let phase: ResearchStream.Phase
    public let selected, written, checked: Int
    public let waiting: [Wait]
    public let latest: String?
    public let resumed: Bool
    public let needsNewAuthorization: Bool

    @MainActor public init?(_ stream: ResearchStream) {
        guard let key = stream.taskKey, let root = stream.topicKey else { return nil }
        topic = root
        task = key
        phase = stream.phase
        selected = stream.selected.count
        written = stream.chapters.count
        checked = stream.reviewed.count
        waiting = stream.waiting.map { Wait(attempt: $0.id, stage: $0.stage, sinceMS: Int64($0.start.timeIntervalSince1970 * 1000)) }
        latest = stream.latestComplete.map { BrainEditionContract.versionID(task: key, version: $0) }
        resumed = stream.milestones.resumed
        needsNewAuthorization = phase == .paused || phase == .finished
    }
}

public struct BrainEditionContract: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case legacy, draft, partial, published }
    public struct Change: Codable, Sendable, Equatable {
        public let id: String
        public let reason: String?
    }
    public let id: String
    public let task, topic: String?
    public let parent: String?
    public let archive: UUID
    public let parentArchive: UUID?
    public let state: State
    public let direct, affected, supported: [String]
    public let changes: [Change]

    static func versionID(task: String, version: ResearchVersions.Version) -> String {
        ResearchArchive.fingerprint("edition", [task, version.status.rawValue, version.markdown] +
            version.items.map(ResearchTrace.Support.key))
    }

    /// Only body claims count. Missing or cyclic edges invalidate the origin, not
    /// the entire chapter. A separate open finding always takes precedence.
    static func partition(_ body: [ResearchVersions.Item], unresolved: Set<String>) ->
        (direct: [String], affected: [String], supported: [String]) {
        let grouped = Dictionary(grouping: body, by: \.id)
        let all = Set(grouped.keys)
        var direct = unresolved.intersection(all)
        var settled = Set<String>()
        var visiting = Set<String>()
        func visit(_ id: String) {
            guard !settled.contains(id) else { return }
            guard visiting.insert(id).inserted, let group = grouped[id], group.count == 1,
                  let item = group.first else { direct.insert(id); return }
            for key in item.dependencies {
                if grouped[key] == nil { direct.insert(id) } else { visit(key) }
            }
            visiting.remove(id)
            settled.insert(id)
        }
        for item in body { visit(item.id) }
        var pending = direct
        repeat {
            let start = pending.count
            for item in body where !pending.isDisjoint(with: item.dependencies) { pending.insert(item.id) }
            if pending.count == start { break }
        } while true
        return (direct.sorted(), pending.subtracting(direct).sorted(), all.subtracting(pending).sorted())
    }

    /// The archive must already be readable. Legacy editions are readable history,
    /// not new signing decisions. Do not infer ancestry from the title.
    public init(_ report: ResearchArchive, permitted: BrainEvidenceContract.Materials) {
        archive = report.id
        parentArchive = report.inputs?.parent
        task = report.versions?.taskKey
        topic = report.versions?.topicKey
        guard let journal = report.versions, let current = journal.current else {
            id = report.id.uuidString; parent = nil; state = .legacy
            changes = []; direct = report.claims.map(\.id).sorted(); affected = []; supported = []
            return
        }
        let key = journal.taskKey ?? report.id.uuidString
        id = Self.versionID(task: key, version: current)
        parent = journal.versions.dropLast().last.map { Self.versionID(task: key, version: $0) }
        let body = current.sections.flatMap(\.items)
        var unresolved = Set(journal.issues.filter { !$0.closed }.map { $0.target.id })
        unresolved.formUnion(journal.directPending ?? [])
        let propagated = current.affected(by: unresolved).subtracting(unresolved)
        let allowed = Set(journal.scannedClaims ?? [])
        for item in body {
            let proof = BrainEvidenceContract(report, claim: item.id, permitted: permitted)
            if proof.cards.contains(where: { !$0.canOpen }) ||
                (!propagated.contains(item.id) && (!proof.canConfirm || !allowed.contains(item.id))) {
                unresolved.insert(item.id)
            }
        }
        let parts = Self.partition(body, unresolved: unresolved)
        direct = parts.direct; affected = parts.affected; supported = parts.supported
        let safe = direct.isEmpty && affected.isEmpty && !body.isEmpty && current.pending.isEmpty
        switch current.status {
        case .draft: state = .draft
        case .partial: state = .partial
        case .published: state = journal.signingComplete == nil ? .legacy : (safe && journal.signingComplete == true ? .published : .partial)
        }
        let prior = journal.versions.dropLast().last
        let delta = prior.map { journal.compare(from: $0.items, to: current.items, signed: safe && current.status == .published) } ?? []
        // Review prose can contain literal quotes, even from a now withdrawn counter.
        // Publish only engine-defined reasons. Full notes require a separate local read.
        changes = delta.map { change in
            let action = journal.issues.last { $0.target.id == change.id }?.decision.action
            let reason: String
            switch action {
            case .narrow: reason = "根据复核收窄判断范围"
            case .remove: reason = "撤下未获支持的判断"
            case .investigate: reason = "补充证据后重新核对"
            default: reason = change.before == nil ? "新增判断" : (change.evidenceOnly ? "引用依据发生变化" : "判断或适用条件发生变化")
            }
            return Change(id: change.id, reason: reason)
        }
    }
}
