import Foundation

public struct InvestmentRecord: Codable, Equatable, Identifiable, Sendable {
    public let type: String
    public let id: String
    public let rev: Int
    public let at: Int
    public let author: String
    public let seq: Int
    /// Deleting a record adds a version whose data is null.
    public let data: InvestmentValue?

    public init(type: String, id: String, rev: Int, at: Int, author: String, seq: Int, data: InvestmentValue?) {
        self.type = type
        self.id = id
        self.rev = rev
        self.at = at
        self.author = author
        self.seq = seq
        self.data = data
    }

    public var key: String { type + ":" + id }
    public func text(_ field: String) -> String { data?.text(field) ?? "" }
}

public struct InvestmentMaterial: Codable, Equatable, Identifiable, Sendable {
    public enum Processing: String, Codable, CaseIterable, Sendable { case none, local, external }

    public let id: String
    public let owner: String
    /// document, transcript, pdf or manual.
    public let kind: String
    /// Identity of the source: a library path or a service resource.
    public let resource: String
    public let sourceRev: Int
    public let digest: String
    public let title: String
    /// Link to the original publication, when the source names one.
    public var origin: String
    public let published: String
    public let added: Int
    public var model: Processing
    public var export: Bool
    public var withdrawn: Int
    public var seq: Int
    public var file: String?
    /// Participants who may see it besides its owner and the lead. Nil means everyone.
    public var viewers: [String]?
    /// Passages kept when the material was withdrawn, by the evidence that quotes them.
    public var excerpts: [String: String]?
    /// One of `InvestmentSorting.categories`. Nil for materials nobody has sorted yet.
    public var category: String?

    public init(id: String, owner: String, kind: String, resource: String, sourceRev: Int = 0, digest: String,
                title: String, origin: String = "", published: String = "", added: Int, model: Processing,
                export: Bool = false, withdrawn: Int = 0, seq: Int, file: String? = nil, category: String? = nil) {
        self.id = id
        self.owner = owner
        self.kind = kind
        self.resource = resource
        self.sourceRev = sourceRev
        self.digest = digest
        self.title = title
        self.origin = origin
        self.published = published
        self.added = added
        self.model = model
        self.export = export
        self.withdrawn = withdrawn
        self.seq = seq
        self.file = file
        self.category = category
    }

    public var available: Bool { withdrawn == 0 }

    /// Two devices may change the same material before they see each other's change. A withdrawal holds in either
    /// order, otherwise a permission changed elsewhere would bring the material back.
    func follows(_ known: InvestmentMaterial?) -> Bool {
        guard let known else { return true }
        return available == known.available ? seq >= known.seq : !available
    }
}

public struct InvestmentInfo: Codable, Equatable, Sendable {
    public var kind: String
    public var state: String
    public var lead: String
    public var seq: Int
    public var data: InvestmentValue

    public init(kind: String, state: String = "active", lead: String, seq: Int, data: InvestmentValue) {
        self.kind = kind
        self.state = state
        self.lead = lead
        self.seq = seq
        self.data = data
    }

    public var name: String { data.text("name") }
    public var enterprise: Bool { kind == "enterprise" }
    /// Studies rivals or an industry. Its diary says what to do next, without trades, and it has no resolution.
    public var competition: Bool { kind == "competition" }
    /// Others can take part when it is kept by a Team.
    public var collaborative: Bool { kind != "security" }
    /// What a diary of this project can end in, the usual one first.
    public var actions: [String] {
        InvestmentSchema.choices("decision", "action").filter { ["track", "adjust", "respond"].contains($0) == competition }
    }
    public var archived: Bool { state == "archived" }
    public var zone: TimeZone { TimeZone(identifier: data.text("timezone")) ?? .current }
}

/// Personal reading position in a project. It never changes what the project says.
public struct InvestmentMark: Codable, Equatable, Sendable {
    public var seen: Int
    public var confirmed: Int
    /// Item keys mapped to the day (yyyy-MM-dd) they come back.
    public var hidden: [String: String]

    public init(seen: Int = 0, confirmed: Int = 0, hidden: [String: String] = [:]) {
        self.seen = seen
        self.confirmed = confirmed
        self.hidden = hidden
    }
}

public struct InvestmentTrack: Codable, Equatable, Identifiable, Sendable {
    public let source: String
    public var name: String
    public var keywords: [String]
    public var since: Int
    public var enabled: Bool
    /// Local projects only: digests of the items that existed when tracking began. Nil until the first check.
    public var known: [String]?
    /// Sent by a service, which checks the source itself.
    public var member: String?
    public var checked: Int?
    public var interval: Int?
    public var gap: String?
    public var id: String { source }

    public init(source: String, name: String, keywords: [String], since: Int, enabled: Bool = true, known: [String]? = nil) {
        self.source = source
        self.name = name
        self.keywords = keywords
        self.since = since
        self.enabled = enabled
        self.known = known
    }

    /// Without keywords every new item counts.
    public func matches(_ title: String) -> Bool {
        keywords.isEmpty || keywords.contains { title.range(of: $0, options: .caseInsensitive) != nil }
    }
}

public struct InvestmentUpdate: Codable, Equatable, Identifiable, Sendable {
    public let item: String
    public let source: String
    public let title: String
    public let url: String
    public let published: String
    public let found: Int
    public var seq: Int
    /// "match", or "other" when the title holds none of the keywords.
    public var state: String?
    public var id: String { item }
    public var matched: Bool { state != "other" }

    public init(item: String, source: String, title: String, url: String, published: String, found: Int, seq: Int,
                state: String = "match") {
        self.state = state
        self.item = item
        self.source = source
        self.title = title
        self.url = url
        self.published = published
        self.found = found
        self.seq = seq
    }
}

/// One line of a local project file. A line is written whole or not at all, which makes a write atomic.
public struct InvestmentCommit: Codable, Equatable, Identifiable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var project: InvestmentInfo?
        public var record: InvestmentRecord?
        public var material: InvestmentMaterial?
        public var mark: InvestmentMark?
        public var track: InvestmentTrack?
        public var update: InvestmentUpdate?

        public init(project: InvestmentInfo? = nil, record: InvestmentRecord? = nil, material: InvestmentMaterial? = nil,
                    mark: InvestmentMark? = nil, track: InvestmentTrack? = nil, update: InvestmentUpdate? = nil) {
            self.project = project
            self.record = record
            self.material = material
            self.mark = mark
            self.track = track
            self.update = update
        }
    }

    public let version: Int
    public let id: String
    public let at: Int
    public let items: [Item]

    public init(id: String = UUID().uuidString.lowercased(), at: Int, items: [Item]) {
        version = 1
        self.id = id
        self.at = at
        self.items = items
    }
}

public struct InvestmentChange: Equatable, Sendable {
    public let type: String
    public let id: String
    public let base: Int
    public let data: InvestmentValue?

    public init(_ type: String, _ id: String, base: Int = 0, _ data: InvestmentValue?) {
        self.type = type
        self.id = id
        self.base = base
        self.data = data
    }

    public var key: String { type + ":" + id }
}

public struct InvestmentLimits: Sendable {
    public static let changes = 20
    public static let recordBytes = 64 * 1024
    public static let materials = 200
    public static let records = 5000
    public static let textBytes = 2 * 1024 * 1024
    public static let totalTextBytes = 64 * 1024 * 1024
}

public struct InvestmentProject: Sendable {
    public struct Conflict: Equatable, Identifiable, Sendable {
        public let versions: [InvestmentRecord]
        public var id: String { versions[0].key }
    }

    public let id: String
    public private(set) var info: InvestmentInfo
    public private(set) var seq = 0
    public private(set) var materials: [String: InvestmentMaterial] = [:]
    public private(set) var mark = InvestmentMark()
    public private(set) var tracks: [String: InvestmentTrack] = [:]
    public private(set) var updates: [String: InvestmentUpdate] = [:]
    private var history: [String: [InvestmentRecord]] = [:]
    private var clashes: [String: [InvestmentRecord]] = [:]
    /// Only for a project on a service.
    public var told: InvestmentTold?
    private var seenCommits: Set<String> = []
    /// Time of the latest commit. The next one must not be earlier, whatever the clock says.
    public private(set) var latest = 0

    public init(id: String, info: InvestmentInfo) {
        self.id = id
        self.info = info
        seq = info.seq
    }

    /// Returns nil when no commit describes the project itself.
    public init?(id: String, commits: [InvestmentCommit]) {
        guard let info = commits.lazy.flatMap(\.items).compactMap(\.project).first else { return nil }
        self.init(id: id, info: info)
        seq = 0
        commits.forEach { apply($0) }
    }

    public mutating func apply(_ commit: InvestmentCommit) {
        guard seenCommits.insert(commit.id).inserted else { return }
        latest = max(latest, commit.at)
        for item in commit.items {
            if let value = item.project, value.seq >= info.seq { info = value; seq = max(seq, value.seq) }
            if let value = item.record { add(value) }
            if let value = item.material {
                if value.follows(materials[value.id]) { materials[value.id] = value }
                seq = max(seq, value.seq)
            }
            if let value = item.mark {
                mark.seen = max(mark.seen, value.seen)
                mark.confirmed = max(mark.confirmed, value.confirmed)
                mark.hidden = value.hidden
            }
            if let value = item.track { tracks[value.source] = value }
            if let value = item.update, updates[value.item] == nil {
                updates[value.item] = value
                seq = max(seq, value.seq)
            }
        }
    }

    /// Materials that a service no longer lists are ones this person may not see any more.
    public mutating func keep(materials ids: Set<String>) { materials = materials.filter { ids.contains($0.key) } }

    private mutating func add(_ record: InvestmentRecord) {
        var versions = history[record.key] ?? []
        if let index = versions.firstIndex(where: { $0.rev == record.rev }) {
            // Two devices wrote the same version. Keep both, never pick one silently.
            if record.type != "signal", versions[index].data != record.data { clashes[record.key, default: [versions[index]]].append(record) }
        } else {
            versions.append(record)
            versions.sort { $0.rev < $1.rev }
        }
        history[record.key] = versions
        seq = max(seq, record.seq)
    }

    /// A later version settles the clash. Until then both versions are shown.
    public var conflicts: [Conflict] {
        clashes.values.filter { versions in
            (history[versions[0].key]?.last?.rev ?? 0) == versions[0].rev
        }.map { Conflict(versions: $0) }.sorted { $0.id < $1.id }
    }

    public func versions(_ type: String, _ id: String) -> [InvestmentRecord] { history[type + ":" + id] ?? [] }

    public func record(_ type: String, _ id: String) -> InvestmentRecord? {
        history[type + ":" + id]?.last.flatMap { $0.data == nil ? nil : $0 }
    }

    /// Current records of a type, oldest first.
    public func current(_ type: String) -> [InvestmentRecord] {
        history.values.compactMap { versions in
            versions.last.flatMap { $0.type == type && $0.data != nil ? $0 : nil }
        }.sorted { (versions($0.type, $0.id)[0].seq, $0.id) < (versions($1.type, $1.id)[0].seq, $1.id) }
    }

    var observationVersions: [InvestmentRecord] { history.values.filter { $0.first?.type == "observation" }.flatMap { $0 } }
    var reportVersions: [InvestmentRecord] { history.values.filter { $0.first?.type == "report" }.flatMap { $0 } }

    public var currentRecords: [InvestmentRecord] {
        history.values.compactMap { $0.last }.filter { $0.data != nil }.sorted { $0.key < $1.key }
    }

    /// Every version written after a point in the project, oldest first.
    public func changes(since point: Int) -> [InvestmentRecord] {
        history.values.flatMap { $0 }.filter { $0.seq > point }.sorted { $0.seq < $1.seq }
    }

    public var availableMaterials: [InvestmentMaterial] {
        materials.values.filter(\.available).sorted { ($0.added, $0.id) > ($1.added, $1.id) }
    }

    // MARK: History

    public struct Past: Sendable {
        public let project: InvestmentProject
        /// Published before that moment but added afterwards. Never part of what was known then.
        public let late: [InvestmentMaterial]
    }

    public func past(at moment: Int) -> Past {
        var result = self
        result.history = history.compactMapValues { versions in
            let kept = versions.filter { $0.at <= moment }
            return kept.isEmpty ? nil : kept
        }
        result.clashes = [:]
        result.told = nil
        result.materials = materials.filter { $0.value.added <= moment }
        result.updates = updates.filter { $0.value.found <= moment }
        result.seq = (result.history.values.flatMap { $0 }.map(\.seq) + result.materials.values.map(\.seq)).max() ?? 0
        let day = InvestmentClock.day(moment, in: info.zone)
        let late = materials.values.filter {
            $0.added > moment && !$0.published.isEmpty && String($0.published.prefix(10)) <= day
        }.sorted { ($0.published, $0.id) < ($1.published, $1.id) }
        return Past(project: result, late: late)
    }

    // MARK: Writing

    /// Checks one write and returns the records to store, including the signals it produces.
    /// Nothing is applied here, so a refused write leaves the project as it was.
    public func stage(_ changes: [InvestmentChange], author: String, members: Set<String>, now: Int,
                      text: (InvestmentMaterial) -> String?) throws -> [InvestmentRecord] {
        guard !info.archived else { throw InvestmentProblem(409, "archived") }
        guard (1...InvestmentLimits.changes).contains(changes.count),
              Set(changes.map(\.key)).count == changes.count else { throw InvestmentSchema.bad("changes") }
        var next = self
        var staged: [InvestmentRecord] = []
        var references: [(found: InvestmentSchema.References, kept: Set<String>)] = []
        let stale = changes.filter { ($0.base) != (versions($0.type, $0.id).last?.rev ?? 0) }
        for change in changes {
            guard InvestmentSchema.recordTypes.contains(change.type) else { throw InvestmentSchema.bad("type") }
            guard change.type != "signal" else { throw InvestmentProblem(400, "system_only") }
            guard InvestmentSchema.isID(change.id), change.base >= 0 else { throw InvestmentSchema.bad("id") }
            guard !InvestmentSchema.finalTypes.contains(change.type) || versions(change.type, change.id).isEmpty else {
                throw InvestmentProblem(409, "append_only", records: [change.key])
            }
        }
        guard stale.isEmpty else { throw InvestmentProblem(409, "revision_conflict", records: stale.map(\.key)) }
        for change in changes {
            if let data = change.data {
                let bytes = (try? JSONEncoder().encode(data).count) ?? .max
                guard bytes <= InvestmentLimits.recordBytes else { throw InvestmentProblem(413, "project_limit") }
                var found = try InvestmentSchema.validate(change.type, data)
                // Only cancelling is possible later, also after a reviewer has left.
                if change.type == "round", change.base > 0 { found.members = [] }
                references.append((found, keptMaterials(change)))
            } else {
                guard record(change.type, change.id) != nil else { throw InvestmentSchema.bad("data") }
            }
            let record = InvestmentRecord(type: change.type, id: change.id, rev: change.base + 1, at: now,
                                          author: author, seq: next.seq + 1, data: change.data)
            next.add(record)
            staged.append(record)
        }
        for item in references { try next.verify(item.found, members: members, kept: item.kept) }
        for record in staged { try next.verify(record, before: self.record(record.type, record.id), author: author, text: text) }
        guard next.currentRecords.count <= InvestmentLimits.records else { throw InvestmentProblem(413, "project_limit") }

        for index in staged.indices {
            let old = staged[index]
            var data = old.data
            if old.type == "calculation" { data = data?.setting("result", data.map(next.calculate)) }
            if InvestmentSchema.finalTypes.contains(old.type) { data = data?.setting("snapshot", next.snapshot(excluding: old.key, at: now)) }
            guard data != old.data else { continue }
            let record = InvestmentRecord(type: old.type, id: old.id, rev: old.rev, at: old.at, author: old.author, seq: old.seq, data: data)
            next.history[record.key]?.removeLast()
            next.history[record.key]?.append(record)
            staged[index] = record
        }
        staged += next.settleSignals(handledBy: staged, author: author, now: now)
        staged += next.refreshSignals(now: now)
        return staged
    }

    /// Materials an investigation or a round already used. Withdrawing one must not keep it from being stopped.
    private func keptMaterials(_ change: InvestmentChange) -> Set<String> {
        guard ["investigation", "finding", "round"].contains(change.type), let old = record(change.type, change.id)?.data else { return [] }
        guard old.text("state") != "draft" || change.data?.text("state") != "approved" else { return [] }
        return Set((try? InvestmentSchema.validate(change.type, old))?.materials ?? [])
    }

    private func verify(_ found: InvestmentSchema.References, members: Set<String>, kept: Set<String>) throws {
        for reference in found.records {
            guard let split = reference.firstIndex(of: ":"),
                  record(String(reference[..<split]), String(reference[reference.index(after: split)...])) != nil else {
                throw InvestmentProblem(400, "missing_reference", records: [reference])
            }
        }
        for material in found.materials where !kept.contains(material) && materials[material]?.available != true {
            throw InvestmentProblem(400, "missing_reference", records: ["material:" + material])
        }
        guard found.members.allSatisfy(members.contains) else { throw InvestmentSchema.bad("owner") }
    }

    private func verify(_ record: InvestmentRecord, before: InvestmentRecord?, author: String,
                        text: (InvestmentMaterial) -> String?) throws {
        if record.type == "round" { return try verifyRound(record, before: before, author: author) }
        if record.type == "opinion" { return try verifyOpinion(record, old: before?.data, author: author, text: text) }
        if author != info.lead, let old = before?.data, author != old.text("owner"), Self.isReserved(record.type, old, record.data) {
            throw InvestmentProblem(403, "not_responsible")
        }
        guard let data = record.data else {
            let users = currentRecords.filter { other in
                // An opinion that is still sealed stays unmentioned, or refusing would tell what it cites.
                guard let value = other.data, other.type != "signal", isVisible(other, to: author, at: record.at),
                      let found = try? InvestmentSchema.validate(other.type, InvestmentSchema.sent(value)) else { return false }
                return found.records.contains(record.key)
            }
            guard users.isEmpty else {
                throw InvestmentProblem(409, "still_referenced", records: users.map(\.key))
            }
            if record.type == "option", before?.data?["baseline"]?.flag == true { try requireBaseline() }
            if record.type == "tranche", before?.text("status") == "paid" { throw InvestmentProblem(409, "tranche_paid", records: [record.key]) }
            return
        }
        let lead = author == info.lead
        if ["metric", "outlook"].contains(record.type), let subject = data["subject"]?.string {
            guard InvestmentSchema.subjectIDs(info.data).contains(subject) else { throw InvestmentSchema.bad("subject") }
        }
        switch record.type {
        case "thesis":
            if before != nil {
                guard data["reason"] != nil else { throw InvestmentProblem(400, "reason_required", field: "reason") }
            }
        case "condition":
            if data["met"]?.flag == true,
               before?.data?["met"]?.flag != true || ["kind", "rule", "metReason"].contains(where: { before?.data?[$0] != data[$0] }) {
                guard before != nil || lead || author == data.text("owner") else { throw InvestmentProblem(403, "not_responsible") }
                let open = current("task").filter { $0.data?["blocking"]?.flag == true && $0.text("state") == "open" }
                guard open.isEmpty else { throw InvestmentProblem(409, "blocking_open", records: open.map(\.key)) }
                guard isFulfilled(record) else { throw InvestmentProblem(409, "evidence_insufficient") }
            }
        case "metric":
            if let old = before?.data, ["unit", "currency", "scope", "span"].contains(where: { old[$0] != data[$0] }),
               current("observation").contains(where: { $0.text("metric") == record.id })
                // An expectation can't be changed any more, so its numbers keep the unit they were written in.
                || current("preview").contains(where: { ($0.data?["items"]?.array ?? []).contains { $0.text("metric") == record.id } }) {
                throw InvestmentProblem(409, "metric_in_use", records: [record.key])
            }
        case "observation":
            if let old = before?.data, old["confirmed"]?.flag == true, old.text("kind") == "actual",
               Self.valueFields.contains(where: { old[$0] != data[$0] }), data["correction"] == nil {
                throw InvestmentProblem(400, "correction_required", field: "correction")
            }
            // What a person changed is no longer what the source reported.
            if let old = before?.data, let feed = data["feed"], feed == old["feed"],
               ["metric", "period", "value", "missing"].contains(where: { old[$0] != data[$0] }) { throw InvestmentSchema.bad("feed") }
            let identity = observationIdentity(data)
            let twins = current("observation").filter { $0.id != record.id && $0.data.map(observationIdentity) == identity }
            guard twins.isEmpty else { throw InvestmentProblem(409, "duplicate_observation", records: twins.map(\.key)) }
        case "evidence":
            guard let material = materials[data.text("material")], isReadable(material.id), let body = text(material) else {
                throw InvestmentProblem(400, "missing_reference", field: "material")
            }
            guard InvestmentText(body).quote(data["position"] ?? .null) != nil else { throw InvestmentSchema.bad("position") }
            if data["verdict"] != before?.data?["verdict"], data["verdict"] != nil {
                let owners = links(evidence: record.id).compactMap { link -> String? in
                    guard link.data?["target"]?.text("type") == "condition" else { return nil }
                    return self.record("condition", link.data?["target"]?.text("id") ?? "")?.text("owner")
                }
                guard lead || owners.contains(author) else { throw InvestmentProblem(403, "not_responsible") }
            }
        case "link":
            let twins = current("link").filter {
                $0.id != record.id && $0.text("evidence") == data.text("evidence") && $0.data?["target"] == data["target"]
            }
            guard twins.isEmpty else { throw InvestmentProblem(409, "duplicate_link", records: twins.map(\.key)) }
        case "option":
            guard !info.competition else { throw InvestmentSchema.bad("type") }
            if before?.data?["baseline"]?.flag == true, data["baseline"]?.flag != true { try requireBaseline() }
        case "memo":
            guard info.enterprise else { throw InvestmentSchema.bad("type") }
        case "tranche": try verifyTranche(record, old: before?.data, data)
        case "decision":
            let kind = data.text("kind")
            guard kind != "resolution" || info.enterprise, kind != "diary" || !info.enterprise else {
                throw InvestmentSchema.bad("kind")
            }
            if let action = data["action"]?.string, !info.actions.contains(action) { throw InvestmentSchema.bad("action") }
            if let renewed = data["renews"]?.string {
                guard let earlier = self.record("decision", renewed), earlier.text("kind") == "resolution", earlier.seq < record.seq else {
                    throw InvestmentSchema.bad("renews")
                }
            }
            if data.text("conclusion") == "approved" {
                let blockers = blocking
                guard blockers.isEmpty else { throw InvestmentProblem(409, "blocking_open", records: blockers.map(\.key)) }
            }
        case "variance":
            let period = InvestmentPeriod(data["period"])
            let twins = current("variance").filter {
                $0.id != record.id && $0.text("metric") == data.text("metric") && InvestmentPeriod($0.data?["period"]) == period
            }
            guard twins.isEmpty else { throw InvestmentProblem(409, "duplicate_variance", records: twins.map(\.key)) }
        case "promise":
            guard before?.data == nil || data["reason"] != nil || before?.data?["status"] == data["status"] else { throw InvestmentSchema.bad("reason") }
        case "calculation": try verifyUnits(data)
        case "investigation": try verifyPlan(record, old: before?.data, data)
        case "suggestion", "finding":
            if record.type == "finding" {
                if ["investigation", "step"].contains(where: { before?.data?[$0] != data[$0] }) {
                    let steps = self.record("investigation", data.text("investigation"))?.data?["steps"]?.array ?? []
                    guard steps.contains(where: { $0.text("key") == data.text("step") }) else { throw InvestmentSchema.bad("step") }
                }
                guard data["material"] != nil, before?.data.map({ old in ["material", "position", "text"].contains { old[$0] != data[$0] } }) ?? true else { break }
            }
            // The passage itself is not copied, so withdrawing the material removes it here too.
            guard let material = materials[data.text("material")], isReadable(material.id), let body = text(material),
                  InvestmentText(body).quote(data["position"] ?? .null) != nil else { throw InvestmentSchema.bad("position") }
        default: break
        }
    }

    /// True for a change that only the lead or the person responsible so far may make.
    private static func isReserved(_ type: String, _ old: InvestmentValue, _ data: InvestmentValue?) -> Bool {
        func differs(_ keys: String...) -> Bool { keys.contains { old[$0] != data?[$0] } }
        let blocks = old["blocking"]?.flag == true
        switch type {
        case "thesis": return data != nil && differs("owner", "status")
        case "task": return blocks && old.text("state") == "open" && (data == nil || differs("owner", "blocking", "state"))
        case "condition":
            guard let data else { return blocks }
            return blocks && data["blocking"]?.flag != true || differs("owner")
                || data["met"]?.flag == true && differs("met", "metReason", "text", "kind", "rule")
        default: return false
        }
    }

    private func requireBaseline() throws {
        guard !info.enterprise || current("option").contains(where: { $0.data?["baseline"]?.flag == true }) else {
            throw InvestmentProblem(409, "baseline_required")
        }
    }

    /// Open items that keep a resolution from being a plain approval.
    public var blocking: [InvestmentRecord] {
        current("task").filter { $0.data?["blocking"]?.flag == true && $0.text("state") == "open" }
            + current("condition").filter { $0.data?["blocking"]?.flag == true && !isFulfilled($0) }
    }

    private func observationIdentity(_ data: InvestmentValue) -> [InvestmentValue] {
        let metric = record("metric", data.text("metric"))?.data
        let period = data["period"]
        return [data["metric"] ?? .null, period?["type"] ?? .null, period?["year"] ?? .null, period?["n"] ?? .null,
                data["kind"] ?? .null, data["scenario"] ?? .null,
                data["scope"] ?? metric?["scope"] ?? .null, data["span"] ?? metric?["span"] ?? .null]
    }

    /// Pointers are enough: a stored version is never rewritten.
    /// Opinions that are still sealed are left out, also those of the person who writes.
    private func snapshot(excluding key: String, at now: Int) -> InvestmentValue {
        let records = currentRecords.filter { $0.key != key && isVisible($0, to: nil, at: now) }.map {
            InvestmentValue.list([.text($0.type), .text($0.id), .int($0.rev)])
        }
        let kept = materials.values.filter(\.available).sorted { $0.id < $1.id }.map {
            InvestmentValue.list([.text($0.id), .text($0.digest)])
        }
        // Subjects have no versions of their own, so what they were called is kept here.
        let named = (info.data["subjects"]?.array ?? []).compactMap { item in item["id"]?.string.map { ($0, item.text("name")) } }.sorted { $0.0 < $1.0 }
        return InvestmentValue.object(["records": .list(records), "materials": .list(kept)])
            .setting("subjects", named.isEmpty ? nil : .list(named.map { .list([.text($0.0), .text($0.1)]) }))
    }

    public func snapshotRecords(of decision: InvestmentRecord) -> [InvestmentRecord] {
        (decision.data?["snapshot"]?["records"]?.array ?? []).compactMap { entry in
            guard entry.array.count == 3, let type = entry.array[0].string, let id = entry.array[1].string,
                  let rev = entry.array[2].integer else { return nil }
            return versions(type, id).first { $0.rev == rev }
        }
    }

    // MARK: Signals

    /// Saving a judgement or a decision that names a signal, or confirming its condition, settles the reminder.
    private mutating func settleSignals(handledBy staged: [InvestmentRecord], author: String, now: Int) -> [InvestmentRecord] {
        var handled = Set(staged.compactMap { ["thesis", "decision"].contains($0.type) ? $0.data?["signal"]?.string : nil })
        let met = Set(staged.filter { $0.type == "condition" && isFulfilled($0) }.map(\.id))
        handled.formUnion(openSignals.filter { met.contains($0.text("condition")) }.map(\.id))
        return handled.sorted().compactMap { id in
            guard let signal = record("signal", id), signal.text("standing") == "current" else { return nil }
            return update(signal, standing: "resolved", now: now)
        }
    }

    public var openSignals: [InvestmentRecord] { current("signal").filter { $0.text("standing") == "current" } }

    private mutating func update(_ signal: InvestmentRecord, standing: String, now: Int) -> InvestmentRecord {
        let record = InvestmentRecord(type: "signal", id: signal.id, rev: signal.rev + 1, at: now, author: "system",
                                      seq: seq + 1, data: signal.data?.setting("standing", .text(standing)))
        add(record)
        return record
    }

    /// Evaluates every condition against the current records and stores what changed.
    public mutating func refreshSignals(now: Int) -> [InvestmentRecord] {
        var produced: [InvestmentRecord] = []
        var known = Dictionary(grouping: current("signal"), by: { $0.text("condition") })
        for condition in current("condition") {
            let signals = known.removeValue(forKey: condition.id) ?? []
            let open = signals.filter { $0.text("standing") == "current" }
            let result = evaluate(condition)
            let ruleRev = lastChange("condition", condition.id, fields: ["kind", "rule"])
            guard !isFulfilled(condition), result.outcome.reminds else {
                let window = InvestmentValue.list(result.window.map { .text($0.period) })
                for signal in open where result.outcome == .empty || result.outcome == .counting
                    || signal.data?["ruleRev"] != .int(ruleRev) || signal.data?["periods"] == window {
                    produced.append(update(signal, standing: "withdrawn", now: now))
                }
                continue
            }
            let key = ([condition.id, String(ruleRev), result.outcome.rawValue] + result.window.map {
                $0.period + "=" + ($0.observation.isEmpty ? "-" : $0.observation + "@" + String($0.revision)) + ($0.state == .withdrawn ? "!" : "")
            } + result.subjects).joined(separator: "|")
            let id = "s-" + InvestmentText.digest(key).prefix(24)
            for signal in open where signal.id != id { produced.append(update(signal, standing: "superseded", now: now)) }
            if let earlier = self.record("signal", id) {
                // The same figures again. Remind only if this reminder lapsed without being handled.
                if ["superseded", "withdrawn"].contains(earlier.text("standing")) {
                    produced.append(update(earlier, standing: "current", now: now))
                }
                continue
            }
            let periods = InvestmentValue.list(result.window.map { .text($0.period) })
            // Losing a source is not a correction by the company.
            let corrected = !result.window.contains { $0.state == .withdrawn } && signals.contains {
                $0.text("result") == InvestmentOutcome.triggered.rawValue && $0.data?["ruleRev"] == .int(ruleRev)
                    && $0.data?["periods"] == periods
            }
            let window = result.window.map { cell -> InvestmentValue in
                var fields: InvestmentValue = ["period": .text(cell.period), "state": .text(cell.state.rawValue)]
                if !cell.observation.isEmpty {
                    fields = fields.setting("observation", .text(cell.observation)).setting("rev", .int(cell.recordRev))
                }
                return fields.setting("value", cell.value.map { .text($0) })
            }
            let record = InvestmentRecord(type: "signal", id: id, rev: 1, at: now, author: "system", seq: seq + 1, data: [
                "condition": .text(condition.id), "ruleRev": .int(ruleRev), "result": .text(result.outcome.rawValue),
                "periods": periods, "window": .list(window), "subjects": .list(result.subjects.map { .text($0) }),
                "corrected": .bool(corrected), "standing": "current"
            ])
            add(record)
            produced.append(record)
        }
        // The condition behind these reminders is gone.
        for signal in known.values.flatMap({ $0 }).sorted(by: { $0.id < $1.id }) where signal.text("standing") == "current" {
            produced.append(update(signal, standing: "withdrawn", now: now))
        }
        return produced
    }

    static let valueFields = ["metric", "period", "kind", "value", "missing", "confirmed", "scope", "span"]

    /// The version in which any of these fields last changed. Editing a note is not a new figure.
    func lastChange(_ type: String, _ id: String, fields: [String]) -> Int {
        let versions = versions(type, id)
        guard var last = versions.last else { return 0 }
        for older in versions.dropLast().reversed() {
            guard fields.allSatisfy({ older.data?[$0] == last.data?[$0] }) else { break }
            last = older
        }
        return last.rev
    }

    func lastSeq(_ type: String, _ id: String, fields: [String]) -> Int {
        let rev = lastChange(type, id, fields: fields)
        return versions(type, id).first { $0.rev == rev }?.seq ?? 0
    }
}
