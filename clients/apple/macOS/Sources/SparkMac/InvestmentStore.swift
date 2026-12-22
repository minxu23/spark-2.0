import Foundation
import Observation
import SparkCore

/// What the project pages show and change. Every write is checked against the project as stored, not as displayed.
@MainActor
@Observable
final class InvestmentStore {
    struct Entry: Identifiable, Sendable {
        let id: String
        var project: InvestmentProject
        var damaged = 0
        /// The person using this app, as an author in this project.
        var me = InvestmentStore.localAuthor
        var members = [InvestmentStore.localAuthor: "我"]
        var editable: Bool { !project.info.archived }
        func name(_ member: String) -> String { member == "system" ? "系统" : members[member] ?? "已离开的参与人" }
    }

    /// A text about to be frozen. It joins the project together with the records that refer to it.
    struct NewMaterial: Sendable {
        var kind = "document"
        var resource: String
        var title: String
        var text: InvestmentText
        var origin = ""
        var published = ""
        var model = InvestmentMaterial.Processing.external
        var export = false
        /// Digest of the original file, for a PDF.
        var file: String?
    }

    struct Notice: Equatable {
        let project: String
        let text: String
    }

    nonisolated static let localAuthor = "local"

    private(set) var entries: [Entry] = []
    private(set) var unreadable: [String: String] = [:]
    private(set) var failure = ""
    private(set) var loaded = false
    var notice: Notice?
    var capture: InvestmentCapture?
    /// Remembered per project, so opening a source and coming back changes nothing.
    var tabs: [String: InvestmentTab] = [:]
    var positions: [String: String] = [:]
    var creating = false
    /// The project whose materials were last taken to the review page. Its reports go back there first.
    var reviewing: String?
    var lastUsed: String?
    @ObservationIgnored private var files: InvestmentFiles?
    @ObservationIgnored private var texts: [String: String] = [:]
    @ObservationIgnored private var generation = 0

    var active: [Entry] { entries.filter { !$0.project.info.archived } }
    var archived: [Entry] { entries.filter { $0.project.info.archived } }
    var available: Bool { files != nil }

    struct Event: Identifiable {
        let project: String
        let name: String
        let date: String
        let title: String
        let id: String
    }

    /// Calendar events of all projects within the next 60 days, nearest first.
    func upcoming(on moment: Date) -> [Event] {
        let now = Int(moment.timeIntervalSince1970)
        return active.flatMap { entry in
            let zone = entry.project.info.zone
            let last = InvestmentClock.day(now + 60 * 86_400, in: zone)
            return entry.project.upcoming(after: InvestmentClock.day(now, in: zone)).filter { $0.record.type == "event" && $0.date <= last }.map {
                Event(project: entry.id, name: entry.project.info.name, date: $0.date, title: $0.record.text("title"), id: entry.id + $0.id)
            }
        }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    func entry(_ id: String?) -> Entry? { entries.first { $0.id == id } }

    func attach(_ library: LocalLibrary?) {
        files = library.map { InvestmentFiles($0.location, prefix: $0.prefix) }
        texts = [:]
        if library == nil { entries = []; unreadable = [:] }
    }

    func load() async {
        guard let files else { return }
        generation += 1
        let ticket = generation
        do {
            let result = try await Task.detached { try files.list() }.value
            guard ticket == generation else { return }
            entries = result.folders.map { Entry(id: $0.id, project: $0.project, damaged: $0.damaged) }.sorted(by: Self.order)
            unreadable = result.unreadable
            failure = ""
        } catch {
            guard ticket == generation else { return }
            failure = error.localizedDescription
        }
        loaded = true
    }

    private static func order(_ a: Entry, _ b: Entry) -> Bool {
        let result = a.project.info.name.localizedStandardCompare(b.project.info.name)
        return result == .orderedSame ? a.id < b.id : result == .orderedAscending
    }

    private func store(_ folder: InvestmentFolder) {
        generation += 1
        let entry = Entry(id: folder.id, project: folder.project, damaged: folder.damaged)
        if let index = entries.firstIndex(where: { $0.id == folder.id }) { entries[index] = entry } else { entries.append(entry) }
        entries.sort(by: Self.order)
    }

    nonisolated static var now: Int { Int(Date().timeIntervalSince1970) }

    // MARK: Projects

    func create(kind: String, data: InvestmentValue) async throws -> String {
        guard let files else { throw LibraryIssue.unavailable }
        try InvestmentSchema.validProject(data)
        let now = Self.now
        let info = InvestmentInfo(kind: kind, lead: Self.localAuthor, seq: 1, data: data)
        var items: [InvestmentCommit.Item] = []
        if kind == "enterprise" {
            let baseline = InvestmentChange("option", Self.newID("o"), ["name": "维持现状或暂缓", "baseline": true])
            items = try InvestmentProject(id: "new", info: info)
                .stage([baseline], author: Self.localAuthor, members: [Self.localAuthor], now: now) { _ in nil }.map { .init(record: $0) }
        }
        let folder = try await Task.detached { [items] in try files.create(info, items: items, at: now) }.value
        store(folder)
        return folder.id
    }

    func save(_ id: String, base: Int, data: InvestmentValue? = nil, state: String? = nil) async throws {
        if let data { try InvestmentSchema.validProject(data) }
        try await change(id) { project, _, _ in
            var info = project.info
            guard info.seq == base else { throw InvestmentProblem(409, "revision_conflict", records: ["project"]) }
            if let data { info.data = data }
            if let state { info.state = state }
            info.seq = project.seq + 1
            return .init(items: [.init(project: info)])
        }
    }

    // MARK: Records

    static func newID(_ prefix: String) -> String {
        prefix + "-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20)
    }

    /// Stores the records, and the material they quote when it is new to the project, as one write.
    @discardableResult
    func write(_ id: String, _ changes: [InvestmentChange], material: NewMaterial? = nil,
               materialID: String = InvestmentStore.newID("m")) async throws -> String? {
        var used: String?
        if let material {
            let digest = material.text.digest
            // The same version of a source is frozen once.
            used = entry(id)?.project.availableMaterials.first { $0.digest == digest && $0.resource == material.resource }?.id ?? materialID
        }
        let target = used
        try await change(id) { project, now, text in
            var next = project
            var items: [InvestmentCommit.Item] = []
            var frozen: [String] = []
            if let material, let target {
                guard !project.info.archived else { throw InvestmentProblem(409, "archived") }
                if project.materials[target] == nil {
                    guard project.availableMaterials.count < InvestmentLimits.materials else { throw InvestmentProblem(413, "project_limit") }
                    let value = InvestmentMaterial(
                        id: target, owner: Self.localAuthor, kind: material.kind, resource: material.resource,
                        digest: material.text.digest, title: String(material.title.prefix(300)), origin: material.origin,
                        published: material.published, added: now, model: material.model, export: material.export,
                        seq: project.seq + 1, file: material.file)
                    items.append(.init(material: value))
                    frozen.append(material.text.frozen)
                    next.apply(InvestmentCommit(at: now, items: items))
                }
            }
            if !changes.isEmpty {
                let staged = try next.stage(changes, author: Self.localAuthor, members: [Self.localAuthor], now: now) { item in
                    item.digest == material?.text.digest ? material?.text.frozen : text(item)
                }
                items += staged.map { .init(record: $0) }
            }
            return .init(items: items, texts: frozen)
        }
        return used
    }

    /// Keeps one of two versions that were written on different devices.
    func settle(_ id: String, _ chosen: InvestmentRecord) async throws {
        var data = chosen.data
        let note = InvestmentValue.text("两台设备各改了一次，对照后保留这一版。")
        if chosen.type == "thesis" { data = data?.setting("reason", note) }
        if chosen.type == "observation" { data = data?.setting("correction", note) }
        try await write(id, [.init(chosen.type, chosen.id, base: chosen.rev, data)])
    }

    // MARK: Materials

    func text(_ id: String, _ material: InvestmentMaterial) -> InvestmentText? {
        guard entry(id)?.project.isReadable(material.id) == true, let files else { return nil }
        if let known = texts[material.digest] { return InvestmentText(known) }
        guard let text = files.text(id, material.digest) else { return nil }
        if texts.count > 40 { texts.removeAll() }
        texts[material.digest] = text
        return InvestmentText(text)
    }

    func quote(_ id: String, _ evidence: InvestmentRecord) -> String? {
        guard let material = entry(id)?.project.materials[evidence.text("material")] else { return nil }
        return text(id, material)?.quote(evidence.data?["position"] ?? .null)
    }

    func allow(_ id: String, _ material: String, model: InvestmentMaterial.Processing, export: Bool) async throws {
        try await update(id, material) { $0.model = model; $0.export = export }
    }

    func withdraw(_ id: String, _ material: String) async throws {
        let digest = entry(id)?.project.materials[material]?.digest
        try await update(id, material, signals: true) { $0.withdrawn = max(1, Self.now) }
        if let digest { texts[digest] = nil }
    }

    private func update(_ id: String, _ material: String, signals: Bool = false,
                        _ edit: @escaping @Sendable (inout InvestmentMaterial) -> Void) async throws {
        try await change(id) { project, now, _ in
            guard !project.info.archived else { throw InvestmentProblem(409, "archived") }
            guard var item = project.materials[material], item.available else { throw InvestmentProblem(404, "material_withdrawn") }
            edit(&item)
            item.seq = project.seq + 1
            var items = [InvestmentCommit.Item(material: item)]
            if signals {
                var next = project
                next.apply(InvestmentCommit(at: now, items: items))
                items += next.refreshSignals(now: now).map { .init(record: $0) }
            }
            return .init(items: items)
        }
    }

    // MARK: Reading position

    func mark(_ id: String, seen: Int? = nil, confirmed: Int? = nil, hide: (key: String, until: String)? = nil) async throws {
        try await change(id) { project, now, _ in
            var mark = project.mark
            if let seen { mark.seen = max(mark.seen, min(seen, project.seq)) }
            if let confirmed { mark.confirmed = max(mark.confirmed, min(confirmed, project.seq)); mark.seen = max(mark.seen, mark.confirmed) }
            let today = InvestmentClock.day(now, in: project.info.zone)
            mark.hidden = mark.hidden.filter { $0.value > today }
            if let hide { mark.hidden[hide.key] = hide.until }
            return .init(items: mark == project.mark ? [] : [.init(mark: mark)])
        }
    }

    private func change(_ id: String, _ body: @escaping @Sendable (InvestmentProject, Int, (InvestmentMaterial) -> String?) throws -> InvestmentFiles.Edit) async throws {
        guard let files else { throw LibraryIssue.unavailable }
        let now = Self.now
        store(try await Task.detached {
            try files.change(id, at: now) { project, text in try body(project, now, text) }
        }.value)
    }
}

extension InvestmentProject {
    /// Names what a record is about, for lists and messages.
    func label(_ record: InvestmentRecord) -> String {
        switch record.type {
        case "thesis": return record.text("statement")
        case "condition": return record.text("text")
        case "metric", "option": return record.text("name")
        case "observation":
            let name = self.record("metric", record.text("metric"))?.text("name") ?? "指标"
            return name + "　" + InvestmentLabel.period(record.data?["period"])
        case "evidence": return materials[record.text("material")]?.title ?? "证据"
        case "task": return record.text("question")
        case "event", "report": return record.text("title")
        case "decision": return record.text("reason")
        case "signal": return self.record("condition", record.text("condition"))?.text("text") ?? "条件已删除"
        default: return InvestmentLabel.type(record.type)
        }
    }

    func label(_ key: String) -> String {
        guard let split = key.firstIndex(of: ":") else { return key }
        let type = String(key[..<split]), id = String(key[key.index(after: split)...])
        guard let found = versions(type, id).last(where: { $0.data != nil }) else { return InvestmentLabel.type(type) }
        return InvestmentLabel.type(type) + "「" + String(label(found).prefix(60)) + "」"
    }

    func isHidden(_ key: String, on day: String) -> Bool { mark.hidden[key].map { $0 > day } ?? false }

    /// One line for the review block on the Today page, most urgent first.
    func review(on day: String) -> InvestmentReview {
        let signals = openSignals.filter { !isHidden("signal:" + $0.id, on: day) }
        let due = due(on: day).filter { !isHidden($0.id, on: day) }
        let fresh = updates.values.filter { $0.seq > mark.seen && tracks[$0.source]?.enabled != false }
        return .init(signals: signals, due: due, updates: fresh.sorted { ($0.published, $0.id) > ($1.published, $1.id) })
    }
}

struct InvestmentReview {
    let signals: [InvestmentRecord]
    let due: [InvestmentProject.Due]
    let updates: [InvestmentUpdate]
    var isEmpty: Bool { signals.isEmpty && due.isEmpty && updates.isEmpty }
}
