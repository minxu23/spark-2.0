import Foundation
import SparkCore

struct InvestmentCapability: Decodable, Sendable {
    let version: Int
    let projects, participants, tracking: Bool
    /// Valuations, expectations, plans, promises and investigations. An older service leaves it out.
    var analysis: Bool?
    /// Reviews, committee memos, who may see a material, and lessons across projects.
    var review: Bool?
    var excerpts: Bool?
    /// Projects that study rivals or an industry.
    var competition: Bool?
    /// What kind of material each one is.
    var categories: Bool?
    /// What could go right and wrong, who was interviewed, and subjects that records can name.
    var outlook: Bool?
    /// Who answers for a resolution, who argues against it, looking back on a no, and deciding afresh.
    var renewal: Bool?
    /// The money of a proposal in stages.
    var funding: Bool?
}

struct InvestmentParticipant: Decodable, Equatable, Identifiable, Sendable {
    let member: String
    var name: String
    /// lead, edit or read. Empty while choosing means the person takes no part.
    var access: String
    var duties: [String]
    var active = true
    var id: String { member }

    init(member: String, name: String = "", access: String = "", duties: [String] = []) {
        self.member = member
        self.name = name
        self.access = access
        self.duties = duties
    }

    var value: InvestmentValue {
        ["member": .text(member), "name": .text(name.trimmingCharacters(in: .whitespacesAndNewlines)), "access": .text(access),
         "duties": .list(duties.map { .text($0) })]
    }
}

struct InvestmentSummary: Decodable, Sendable {
    let id, kind, state, lead, access: String
    let rev, seq: Int
    let readonly: Bool
    let data: InvestmentValue
    var info: InvestmentInfo { .init(kind: kind, state: state, lead: lead, seq: seq, data: data) }
}

/// One answer of `investment_get`. A long history arrives in several, and only the last carries the rest.
struct InvestmentDetail: Decodable, Sendable {
    struct Material: Decodable, Sendable {
        private enum Key: CodingKey { case original }
        let material: InvestmentMaterial
        /// same, changed or missing. Only the person who put the material in learns this.
        let original: String?
        init(from decoder: Decoder) throws {
            material = try InvestmentMaterial(from: decoder)
            original = try decoder.container(keyedBy: Key.self).decodeIfPresent(String.self, forKey: .original)
        }
    }

    let project: InvestmentSummary
    var records: [InvestmentRecord]
    let next: Int?
    let members: [InvestmentParticipant]?
    let materials: [Material]?
    let mark: InvestmentMark?
    let tracks: [InvestmentTrack]?
    let updates: [InvestmentUpdate]?
    /// Changes when something older looks different to this person, for example after a round opened.
    let view: String?
    /// True when the records start from the beginning, whatever was asked for.
    let reset: Bool?
    let restricted: Bool?
    let reviews: [String: InvestmentRound]?
    let conditions: [String: Condition]?
    let locked: [String]?

    struct Condition: Decodable, Sendable {
        let fulfilled: Bool
        let window: [InvestmentValue]?

        var unseen: Set<String> { Set((window ?? []).filter { $0.text("state") == "restricted" }.map { $0.text("observation") }) }
    }
}

struct InvestmentLessons: Decodable, Sendable {
    struct Found: Decodable, Sendable {
        let record: InvestmentRecord, about: String
        let corrections: [Correction]?
    }
    struct Correction: Decodable, Sendable { let reason: String }
    /// Its last resolution was a no or not yet.
    struct Passed: Decodable, Sendable {
        let record: InvestmentRecord, corrections: [Correction], memo: String, outcome: InvestmentRecord?
        let next: String, due: Bool
    }
    let id, name, kind, state, timezone: String
    let found: [Found]
    var passed: Passed?
}

struct InvestmentOrphan: Decodable, Identifiable, Sendable {
    let project: String
    let participants: [String]
    var id: String { project }
}

struct InvestmentArchive: Decodable, Sendable {
    struct Excluded: Decodable, Sendable { let title, reason: String }
    let excluded: [Excluded]
    var records, materials: Int?
    var filename, zipBase64: String?
}

extension ServiceConnection {
    private struct Done: Decodable, Sendable {}
    private struct Created: Decodable, Sendable { let id: String }
    private struct Written: Decodable, Sendable { var material: String? }
    private struct Text: Decodable, Sendable { let body, summary: String }
    private struct Candidates: Decodable, Sendable {
        struct Person: Decodable, Sendable { let member: String }
        let candidates: [Person]
    }

    /// Refusals name the same problems as a local project does, so both show the same words.
    private func research<T: Decodable & Sendable>(_ op: String, _ payload: InvestmentValue = [:]) async throws -> T {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any]
        do { return try await call("investment_" + op, object ?? [:]) } catch let failure as Failure {
            guard let reason = failure.reason, failure.code < 500 || reason == "storage_full", failure.code != 401, reason != "access_denied" else { throw failure }
            throw InvestmentProblem(failure.code, reason, field: failure.field, records: failure.records)
        }
    }

    func researchProjects() async throws -> [InvestmentSummary] {
        var result: [InvestmentSummary] = []
        for state in ["active", "archived"] {
            var after = ""
            repeat {
                let page: ListPage<InvestmentSummary> = try await research("list", ["state": .text(state), "after": .text(after)])
                result += page.items
                guard let next = page.next, next > after else { break }
                after = next
            } while true
        }
        return result
    }

    /// `view` is what the last answer said. An older service has no such field and refuses it, so then it is nil.
    func researchProject(_ id: String, since: Int, view: String?) async throws -> InvestmentDetail {
        for _ in 0..<3 {
            var after = 0
            var records: [InvestmentRecord] = []
            var first: InvestmentDetail?
            while true {
                let payload: InvestmentValue = ["id": .text(id), "since": .int(since), "after": .int(after)]
                var page: InvestmentDetail = try await research("get", payload.setting("view", view.map { .text($0) }))
                // A round opened between two pages. Only a fresh start gives one consistent answer.
                if let first, first.view != page.view { break }
                first = first ?? page
                records += page.records
                guard let next = page.next else { page.records = records; return page }
                guard next > after else { throw Failure(code: 400) }
                after = next
            }
        }
        throw Failure(code: 503)
    }

    func researchLessons() async throws -> [InvestmentLessons] {
        var result: [InvestmentLessons] = []
        var after = ""
        while true {
            let page: ListPage<InvestmentLessons> = try await research("lessons", ["after": .text(after)])
            result += page.items
            guard let next = page.next, next > after else { return result }
            after = next
        }
    }

    /// Only what this person takes part in, archived projects as well.
    func researchFunding() async throws -> [InvestmentFundingAnswer] {
        var result: [InvestmentFundingAnswer] = []
        var after = ""
        while true {
            let page: ListPage<InvestmentFundingAnswer> = try await research("funding", ["after": .text(after)])
            result += page.items
            guard let next = page.next else { return result }
            // Stopping here would leave projects out of the total without a word.
            guard next > after else { throw LibraryIssue.changed }
            after = next
        }
    }

    func createResearch(_ request: String, kind: String, data: InvestmentValue) async throws -> String {
        let created: Created = try await research("create", ["request": .text(request), "kind": .text(kind), "data": data])
        return created.id
    }

    /// Sending the same request twice stores it once.
    func writeResearch(_ id: String, _ request: String, _ changes: [InvestmentChange],
                       material: InvestmentStore.NewMaterial?, materialID: String?) async throws -> String? {
        var payload: InvestmentValue = ["id": .text(id), "request": .text(request)]
        if !changes.isEmpty {
            payload = payload.setting("changes", .list(changes.map {
                ["type": .text($0.type), "id": .text($0.id), "base": .int($0.base), "data": $0.data ?? .null]
            }))
        }
        if let material, let materialID {
            let sent: InvestmentValue = [
                "id": .text(materialID), "kind": .text(material.kind), "title": .text(material.title), "text": .text(material.text.body),
                "summary": .text(material.text.summary), "origin": .text(material.origin), "published": .text(String(material.published.prefix(10))),
                "file": .text(material.file ?? ""), "model": .text(material.model.rawValue), "export": .bool(material.export)
            ]
            payload = payload.setting("material", sent.setting("viewers", material.viewers.map { .list($0.map { .text($0) }) })
                .setting("category", material.category.map { .text($0) }))
        }
        let written: Written = try await research("write", payload)
        return written.material
    }

    func saveResearch(_ id: String, _ request: String, base: Int, data: InvestmentValue?, state: String?) async throws {
        let payload: InvestmentValue = ["id": .text(id), "rev": .int(base), "request": .text(request)]
        let _: Done = try await research("project_save", payload.setting("data", data).setting("state", state.map { .text($0) }))
    }

    func researchText(_ id: String, _ material: InvestmentMaterial) async throws -> InvestmentText {
        let text: Text = try await research("material_read", ["id": .text(id), "material": .text(material.id)])
        let frozen = InvestmentText(body: text.body, summary: text.summary)
        guard frozen.digest == material.digest else { throw LibraryIssue.changed }
        return frozen
    }

    /// `viewers` stays as it is when nil. An empty list means everyone.
    func allowResearch(_ id: String, _ material: String, model: InvestmentMaterial.Processing, export: Bool, viewers: [String]?, category: String? = nil) async throws {
        let payload: InvestmentValue = ["id": .text(id), "material": .text(material), "request": .text(UUID().uuidString),
                                        "model": .text(model.rawValue), "export": .bool(export)]
        let _: Done = try await research("material_save", payload.setting("viewers", viewers.map { .list($0.map { .text($0) }) }).setting("category", category.map { .text($0) }))
    }

    func withdrawResearch(_ id: String, _ request: String, _ material: String, excerpts: Bool?) async throws {
        // Services from before excerpts refuse the field, and they keep none.
        let payload: InvestmentValue = ["id": .text(id), "material": .text(material), "request": .text(request), "confirm": true]
        let _: Done = try await research("material_withdraw", payload.setting("excerpts", excerpts.map { .bool($0) }))
    }

    /// Checks access once more and leaves a trace. Returns the opinions whose materials may not leave the project.
    func exportMemo(_ id: String, _ memo: String) async throws -> [String] {
        struct Answer: Decodable, Sendable { let hidden: [String] }
        let answer: Answer = try await research("memo_export", ["id": .text(id), "memo": .text(memo)])
        return answer.hidden
    }

    func markResearch(_ id: String, _ field: String, _ value: InvestmentValue) async throws {
        let _: Done = try await research("mark", ["id": .text(id), field: value])
    }

    func trackResearch(_ id: String, source: String, keywords: [String], enabled: Bool) async throws {
        let _: Done = try await research("track", ["id": .text(id), "source": .text(source), "keywords": .list(keywords.map { .text($0) }), "enabled": .bool(enabled)])
    }

    func researchCandidates(_ id: String) async throws -> [String] {
        let found: Candidates = try await research("members", ["id": .text(id)])
        return found.candidates.map(\.member)
    }

    func saveResearchers(_ id: String, _ request: String, base: Int, _ people: [InvestmentParticipant]) async throws {
        let _: Done = try await research("members", ["id": .text(id), "rev": .int(base), "request": .text(request), "members": .list(people.map(\.value))])
    }

    func researchOrphans() async throws -> [InvestmentOrphan] {
        let page: ListPage<InvestmentOrphan> = try await research("orphans")
        return page.items
    }

    func assignResearch(_ id: String, lead: String) async throws {
        let _: Done = try await research("orphans", ["project": .text(id), "lead": .text(lead)])
    }

    func exportResearch(_ id: String, confirm: Bool) async throws -> InvestmentArchive {
        try await research("export", ["id": .text(id), "confirm": .bool(confirm)])
    }

    func researchContext(_ id: String, _ materials: [String], external: Bool) async throws -> InvestmentContextAnswer {
        try await research("context", ["id": .text(id), "materials": .list(materials.map { .text($0) }), "destination": external ? "external" : "local"])
    }
}

struct InvestmentContextAnswer: Decodable, Sendable {
    struct Item: Decodable, Sendable { let id, title, digest, text: String }
    struct Excluded: Decodable, Sendable { let id, reason: String }
    let items: [Item]
    let excluded: [Excluded]
}

/// The place of a project on a Team or Cloud service, and what this member may do there.
struct InvestmentRemote: Sendable {
    var link: ServiceLink
    /// Id of the project on the service.
    let key: String
    var access: String
    var readonly: Bool
    var rev = 0
    var view = ""
    /// False while only the name is known.
    var loaded = false
    /// The last attempt to read failed. What was read before is still shown.
    var offline = false
    var participants: [InvestmentParticipant] = []
    var originals: [String: String] = [:]

    var lead: Bool { access == "lead" }
    var team: Bool { link.info.service == "team" }
    var place: String { link.name + " · " + (link.api.endpoint.host ?? "") }
}

/// A write that could not reach the service. It stays in memory, and goes when access to the project ends.
struct InvestmentDraft: Identifiable, Sendable {
    let id = UUID()
    let project: String
    var request = UUID().uuidString
    var changes: [InvestmentChange]
    var material: InvestmentStore.NewMaterial?
    var materialID: String?
    var problem = ""
    /// Someone else changed the same record first.
    var conflict = false
}

extension InvestmentStore {
    /// True when the service could not be reached, so nobody knows whether it would accept.
    nonisolated static func isOffline(_ error: Error) -> Bool {
        if let error = error as? URLError { return error.code != .cancelled }
        if let failure = error as? ServiceConnection.Failure { return failure.code == 0 || failure.code >= 500 }
        return false
    }

    /// True when this member no longer has the project, or no longer has the service.
    nonisolated static func isLost(_ error: Error) -> Bool {
        if let problem = error as? InvestmentProblem { return problem.reason == "not_found" }
        if let failure = error as? ServiceConnection.Failure { return [401, 403, 404].contains(failure.code) }
        return false
    }
}

extension InvestmentStore.Entry {
    init(_ summary: InvestmentSummary, link: ServiceLink) {
        id = link.id + "/" + summary.id
        project = InvestmentProject(id: summary.id, info: summary.info)
        me = link.info.member
        members = [link.info.member: "我"]
        remote = InvestmentRemote(link: link, key: summary.id, access: summary.access, readonly: summary.readonly)
    }

    mutating func apply(_ detail: InvestmentDetail, at now: Int) {
        guard var remote else { return }
        let summary = detail.project
        if detail.reset == true { project = InvestmentProject(id: summary.id, info: summary.info) }
        var items: [InvestmentCommit.Item] = [.init(project: summary.info)]
        items += detail.records.map { .init(record: $0) }
        items += (detail.materials ?? []).map { .init(material: $0.material) }
        let tracks = detail.tracks ?? []
        for var gone in project.tracks.values where gone.enabled && !tracks.contains(where: { $0.source == gone.source }) {
            gone.enabled = false
            items.append(.init(track: gone))
        }
        items += tracks.map { .init(track: $0) }
        items += (detail.updates ?? []).map { .init(update: $0) }
        if let mark = detail.mark { items.append(.init(mark: mark)) }
        project.apply(InvestmentCommit(at: now, items: items))
        project.keep(materials: Set((detail.materials ?? []).map(\.material.id)))
        project.told = detail.reviews.map { rounds in
            InvestmentTold(rounds: rounds, fulfilled: detail.restricted == true
                ? Set((detail.conditions ?? [:]).filter(\.value.fulfilled).keys) : nil,
                locked: detail.restricted == true ? Set(detail.locked ?? []) : [],
                unseen: (detail.conditions ?? [:]).mapValues(\.unseen).filter { !$0.value.isEmpty })
        }

        let people = detail.members ?? []
        members = [:]
        former = [:]
        for person in people {
            let name = person.member == me ? "我" : person.name.isEmpty ? "成员 " + person.member.prefix(8) : person.name
            if person.active { members[person.member] = name } else { former[person.member] = name + "（已离开）" }
        }
        remote.participants = people
        remote.originals = Dictionary((detail.materials ?? []).compactMap { item in item.original.map { (item.material.id, $0) } }, uniquingKeysWith: { $1 })
        remote.access = summary.access
        remote.readonly = summary.readonly
        remote.rev = summary.rev
        remote.view = detail.view ?? ""
        remote.loaded = true
        remote.offline = false
        self.remote = remote
    }
}
