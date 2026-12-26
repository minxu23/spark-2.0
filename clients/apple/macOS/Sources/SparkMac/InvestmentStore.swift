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
        /// People whose membership ended. They keep their name but can't be given anything.
        var former: [String: String] = [:]
        /// Nil for a project kept in the local library.
        var remote: InvestmentRemote?

        init(id: String, project: InvestmentProject, damaged: Int = 0) {
            self.id = id
            self.project = project
            self.damaged = damaged
        }

        var loaded: Bool { remote?.loaded ?? true }
        var lead: Bool { remote?.lead ?? true }
        var editable: Bool {
            guard !project.info.archived else { return false }
            return remote.map { $0.loaded && !$0.readonly && $0.access != "read" } ?? true
        }
        /// Whether the place it is kept in knows valuations, expectations and investigations.
        var analysis: Bool { remote.map { $0.link.info.investment?.analysis == true } ?? true }
        /// Older services keep no passages of a withdrawn material.
        var excerpts: Bool { remote.map { $0.link.info.investment?.excerpts == true } ?? true }
        /// Older services refuse the kind of a material.
        var sorts: Bool { remote.map { $0.link.info.investment?.categories == true } ?? true }
        /// They also refuse outlooks, kinds of informants and the subject of a metric.
        var outlook: Bool { remote.map { $0.link.info.investment?.outlook == true } ?? true }
        /// And for who answers for a resolution, who argues against it, looking back and deciding afresh.
        var renewal: Bool { remote.map { $0.link.info.investment?.renewal == true } ?? true }
        /// And for the money of a proposal in stages.
        var funding: Bool { remote.map { $0.link.info.investment?.funding == true } ?? true }
        /// The same for reviews, committee memos and limits on who sees a material.
        var reviews: Bool { remote.map { $0.link.info.investment?.review == true } ?? true }
        /// Only the recorder enters a resolution or corrects one.
        var canResolve: Bool { remote.map { $0.participants.contains { $0.member == me && $0.duties.contains("recorder") } } ?? true }
        /// The part this person has in a round. Reading rights are enough to write an opinion.
        func role(in round: InvestmentRecord) -> String? {
            guard !project.info.archived, remote.map({ $0.loaded && !$0.readonly }) ?? true else { return nil }
            return round.data?["reviewers"]?.array.first { $0.text("member") == me }?.text("role")
        }
        /// The person's own opinion in the first round, as a draft or submitted.
        func opinion(in round: InvestmentRecord) -> InvestmentRecord? { project.firstOpinions(round.id).first { $0.author == me } }
        /// Others in the Team see this project as well.
        var shared: Bool { remote?.team == true && project.info.collaborative }
        var defaultModel: InvestmentMaterial.Processing? { shared ? InvestmentMaterial.Processing.none : nil }
        func owns(_ material: InvestmentMaterial) -> Bool { material.owner == me }
        /// A service lets the owner take a material back even when the project is archived or has no lead.
        func canWithdraw(_ material: InvestmentMaterial) -> Bool {
            material.available && (remote == nil ? editable : loaded && (owns(material) || lead))
        }
        func name(_ member: String) -> String { member == "system" ? "系统" : members[member] ?? former[member] ?? "已离开的参与人" }
    }

    /// Where a project can be created. The id is empty for the local library.
    struct Place: Identifiable, Hashable {
        let id: String
        let name: String
        var team = false
        /// Older services refuse a project about rivals or an industry.
        var competition = true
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
        /// Participants who may see it besides its owner and the lead. Nil means everyone.
        var viewers: [String]?
        var category: String?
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
    @ObservationIgnored var longReports: [String: InvestmentLongReport] = [:]
    /// Remembered per project, so opening a source and coming back changes nothing.
    var tabs: [String: InvestmentTab] = [:]
    /// What the person holds, from the local library.
    private(set) var portfolio = InvestmentPortfolio()
    private(set) var portfolioProblem = ""
    /// False until the file was read, so that an empty page doesn't look like lost data.
    private(set) var portfolioLoaded = false
    /// Grows each time a library is opened or scanned.
    private(set) var libraryTurn = 0
    @ObservationIgnored private var savedPortfolio: InvestmentPortfolio?
    /// What each holding was thought to be worth, by its id. Some can belong to a holding that an older Mac deleted.
    private(set) var worth: [String: InvestmentWorth] = [:]
    private(set) var worthProblem = ""
    @ObservationIgnored private var savedWorth: [String: InvestmentWorth]?
    var positions: [String: String] = [:]
    /// Reviews that are being written, by project and judgement.
    var reviews: [String: ThesisReview] = [:]
    var creating = false
    /// The sheet that makes several projects from a list.
    var listing = false
    /// The sheet that sorts files into the existing projects.
    var intaking = false
    /// Investigations at work, by project and record.
    var runs: [String: Task<Void, Never>] = [:]
    /// Why the app itself pauses one of them, by the same key.
    @ObservationIgnored var pausing: [String: String] = [:]
    /// The project whose materials were last taken to the review page. Its reports go back there first.
    var reviewing: String?
    var lastUsed: String?
    /// Writes that wait for a connection.
    private(set) var drafts: [InvestmentDraft] = []
    /// Texts read from a service, by project and digest. They are never written to disk.
    private var fetched: [String: [String: String]] = [:]
    private var links: [ServiceLink] = []
    /// Subscriptions of the local library, which local projects can follow.
    @ObservationIgnored var subscriptions: () -> LibraryJobs? = { nil }
    @ObservationIgnored var defaults = UserDefaults.standard
    /// Changes that got no answer yet, by project and action.
    @ObservationIgnored private var unanswered: [String: [String: (content: InvestmentValue, request: String)]] = [:]
    @ObservationIgnored private var checkedRemotes = Date.distantPast
    @ObservationIgnored private var files: InvestmentFiles?
    @ObservationIgnored private var texts: [String: String] = [:]
    @ObservationIgnored private var generation = 0

    var active: [Entry] { entries.filter { !$0.project.info.archived } }
    var archived: [Entry] { entries.filter { $0.project.info.archived } }
    var available: Bool { files != nil || !links.isEmpty }
    var hasLibrary: Bool { files != nil }
    var places: [Place] {
        (files == nil ? [] : [Place(id: "", name: "本机资料库")]) + links.map { Place(id: $0.id, name: $0.label, team: $0.info.service == "team", competition: $0.info.investment?.competition == true) }
    }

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
        let before = self.library
        files = library.map { InvestmentFiles($0.location, prefix: $0.prefix) }
        texts = [:]
        // Reading the same library again keeps the holdings on the page until they are read again too.
        if before == nil || before != self.library {
            (worth, savedWorth, worthProblem) = ([:], nil, "")
            (portfolio, savedPortfolio, portfolioProblem, portfolioLoaded) = (InvestmentPortfolio(), nil, "", false)
            longReports = [:]
        }
        libraryTurn += 1
        if library == nil { entries.removeAll { $0.remote == nil }; unreadable = [:] }
    }

    /// Follows the connected services. Projects of a service that is gone leave the app, with their texts and drafts.
    func connect(_ services: [ServiceLink]) {
        links = services.filter(\.info.canResearch)
        for entry in entries {
            guard let remote = entry.remote else { continue }
            // Signing in again as the same member keeps what was open and what was not sent yet.
            if let link = links.first(where: { $0.id == remote.link.id && $0.info.member == remote.link.info.member }) {
                edit(entry.id) { $0.remote?.link = link }
            } else { forget(entry.id) }
        }
    }

    private func edit(_ id: String, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
    }

    private func forget(_ id: String) {
        entries.removeAll { $0.id == id }
        drafts.removeAll { $0.project == id }
        fetched[id] = nil
        longReports[id] = nil
        unanswered[id] = nil
        tabs[id] = nil
        positions[id] = nil
        reviews = reviews.filter { !$0.key.hasPrefix(id + "|") }
        if reviewing == id { reviewing = nil }
        if lastUsed == id { lastUsed = nil }
        if notice?.project == id { notice = nil }
        for key in runs.keys where key.hasPrefix(id + "|") { runs[key]?.cancel() }
    }

    /// Reads the local projects and the connected services. `id` is the project on screen, which is always read again.
    func load(open id: String? = nil) async {
        await loadLocal()
        loaded = true
        checkedRemotes = .now
        for link in links { await load(link, open: id) }
    }

    /// Today shows figures from services too, so they are read again now and then.
    func reloadIfOld() async {
        guard !links.isEmpty, checkedRemotes.timeIntervalSinceNow < -300 else { return }
        await load()
    }

    private func load(_ link: ServiceLink, open: String?) async {
        func current() -> Bool { links.contains { $0.connectionSession == link.connectionSession } }
        do {
            let found = try await link.api.researchProjects()
            guard current() else { return }
            let names = Set(found.map { link.id + "/" + $0.id })
            for entry in entries where entry.remote?.link.id == link.id && !names.contains(entry.id) { forget(entry.id) }
            for summary in found {
                let id = link.id + "/" + summary.id
                if let known = entry(id) {
                    if known.remote?.loaded == true, known.remote?.rev == summary.rev, id != open {
                        edit(id) { $0.remote?.offline = false }
                        continue
                    }
                } else {
                    entries.append(Entry(summary, link: link))
                    entries.sort(by: Self.order)
                }
                // An archived project is read when someone opens it.
                guard summary.state == "active" || id == open || entry(id)?.remote?.loaded == true else { continue }
                do { try await refresh(id) } catch where Self.isLost(error) { continue }
                guard current() else { return }
            }
        } catch {
            guard current(), !(error is CancellationError) else { return }
            for entry in entries where entry.remote?.link.id == link.id {
                if Self.isLost(error) { forget(entry.id) } else { edit(entry.id) { $0.remote?.offline = true } }
            }
        }
    }

    /// Reads what changed since the last time. Losing the project removes everything kept about it.
    private func refresh(_ id: String) async throws {
        guard let remote = entry(id)?.remote else { return }
        do {
            let detail = try await remote.link.api.researchProject(remote.key, since: remote.loaded ? remote.rev : 0,
                                                                    view: remote.link.info.investment?.review == true ? remote.view : nil)
            edit(id) { $0.apply(detail, at: Self.now) }
        } catch {
            if Self.isLost(error) { forget(id) } else { edit(id) { $0.remote?.offline = true } }
            throw error
        }
        if let project = entry(id)?.project {
            let kept = Set(project.materials.values.filter { project.isReadable($0.id) }.map(\.digest))
            fetched[id] = fetched[id]?.filter { kept.contains($0.key) }
        }
    }

    /// Runs one change on a service and reads the result back.
    private func remotely<T>(_ id: String, _ remote: InvestmentRemote, _ work: () async throws -> T) async throws -> T {
        do {
            let result = try await work()
            // The change is stored. A failed read only leaves the page behind, which the page says.
            try? await refresh(id)
            return result
        } catch {
            // Missing may mean one material or the whole project. Reading the project tells which.
            if Self.isLost(error) { try? await refresh(id) }
            else if Self.isOffline(error) { edit(id) { $0.remote?.offline = true } }
            throw error
        }
    }

    /// Like `remotely`, for a change the service would refuse the second time. After a lost answer nobody knows whether it
    /// was stored, so the same change goes out again under the same request, which the service stores once.
    private func repeatably(_ id: String, _ remote: InvestmentRemote, _ action: String, _ content: InvestmentValue,
                            _ work: (String) async throws -> Void) async throws {
        let last = unanswered[id]?[action]
        let request = last?.content == content ? last?.request ?? "" : UUID().uuidString
        unanswered[id, default: [:]][action] = (content, request)
        try await remotely(id, remote) { try await work(request) }
        unanswered[id]?[action] = nil
    }

    /// A phone added to a project of the local library.
    func reloadLocal() async { await loadLocal() }

    private func loadLocal() async {
        guard let files else { return }
        generation += 1
        let ticket = generation
        do {
            let result = try await Task.detached { try files.list() }.value
            guard ticket == generation else { return }
            entries = (result.folders.map { Entry(id: $0.id, project: $0.project, damaged: $0.damaged) }
                + entries.filter { $0.remote != nil }).sorted(by: Self.order)
            unreadable = result.unreadable
            failure = ""
        } catch {
            guard ticket == generation else { return }
            failure = error.localizedDescription
        }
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

    /// What a new material in a personal project may be used for, unless the person says otherwise.
    var defaultModel: InvestmentMaterial.Processing {
        get { access(keyPath: \.defaultModel); return defaults.string(forKey: Self.modelKey).flatMap { .init(rawValue: $0) } ?? .external }
        set { withMutation(keyPath: \.defaultModel) { defaults.set(newValue.rawValue, forKey: Self.modelKey) } }
    }
    private static let modelKey = "spark2.research.model"

    nonisolated static var now: Int { Int(Date().timeIntervalSince1970) }

    // MARK: Projects

    /// `place` names a connected service, or is empty for the local library.
    func create(kind: String, data: InvestmentValue, in place: String = "", request: String = UUID().uuidString) async throws -> String {
        try InvestmentSchema.validProject(data)
        if !place.isEmpty {
            guard let link = links.first(where: { $0.id == place }) else { throw ServiceConnection.Failure(code: 403) }
            let id = link.id + "/" + (try await link.api.createResearch(request, kind: kind, data: data))
            await load(link, open: id)
            return id
        }
        guard let files else { throw LibraryIssue.unavailable }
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
        if let remote = entry(id)?.remote {
            let content: InvestmentValue = ["base": .int(base), "data": data ?? .null, "state": state.map { .text($0) } ?? .null]
            return try await repeatably(id, remote, "project", content) {
                try await remote.link.api.saveResearch(remote.key, $0, base: base, data: data, state: state)
            }
        }
        try await change(id) { project, _, _ in
            var info = project.info
            guard info.seq == base else { throw InvestmentProblem(409, "revision_conflict", records: ["project"]) }
            if let data {
                try project.verifySubjects(data)
                info.data = data
            }
            if let state { info.state = state }
            info.seq = project.seq + 1
            return .init(items: [.init(project: info)])
        }
    }

    // MARK: Records

    nonisolated static func newID(_ prefix: String) -> String {
        prefix + "-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20)
    }

    /// The same version of a source is frozen once.
    func existing(_ id: String, _ material: NewMaterial) -> InvestmentMaterial? {
        guard let entry = entry(id) else { return nil }
        let digest = material.text.digest
        // For other people it is a material of its own, as the service sees it.
        return entry.project.availableMaterials.first { item in
            item.digest == digest && (entry.remote != nil || item.resource == material.resource)
                && Set(material.viewers ?? []) == Set(item.viewers ?? [])
        }
    }

    /// Stores the records, and the material they quote when it is new to the project, as one write.
    @discardableResult
    func write(_ id: String, _ changes: [InvestmentChange], material: NewMaterial? = nil,
               materialID: String = InvestmentStore.newID("m")) async throws -> String? {
        let known = material.flatMap { existing(id, $0) }
        let used = material.map { _ in known?.id ?? materialID }
        let target = used
        if entry(id)?.remote != nil {
            // A known text goes out again when its link says more than before. The service decides what it may be used for.
            let news = known.map { !InvestmentSources.isClosed($0.origin) && InvestmentSources.isClosed(material?.origin ?? "") } ?? true
            guard !changes.isEmpty || news else { return used }
            try await send(.init(project: id, changes: changes, material: news ? material : nil, materialID: used))
            return used
        }
        try await change(id) { project, now, text in
            var next = project
            var items: [InvestmentCommit.Item] = []
            var frozen: [String] = []
            if let material, let target {
                guard !project.info.archived else { throw InvestmentProblem(409, "archived") }
                let closed = InvestmentSources.isClosed(material.origin)
                if var known = project.materials[target] {
                    // The same text, now known to come from a closed site. The stricter of the two holds.
                    if closed, !InvestmentSources.isClosed(known.origin) {
                        (known.origin, known.model, known.seq) = (material.origin, .none, project.seq + 1)
                        items.append(.init(material: known))
                    }
                } else {
                    guard project.availableMaterials.count < InvestmentLimits.materials else { throw InvestmentProblem(413, "project_limit") }
                    let value = InvestmentMaterial(
                        id: target, owner: Self.localAuthor, kind: material.kind, resource: material.resource,
                        digest: material.text.digest, title: String(material.title.prefix(300)), origin: material.origin,
                        published: material.published, added: now, model: closed ? .none : material.model, export: material.export,
                        seq: project.seq + 1, file: material.file, category: material.category)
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

    /// An unreachable service turns the write into a draft. Any other refusal is thrown and nothing is kept.
    private func send(_ draft: InvestmentDraft) async throws {
        guard let remote = entry(draft.project)?.remote else { throw InvestmentProblem(404, "not_found") }
        do {
            _ = try await remotely(draft.project, remote) {
                try await remote.link.api.writeResearch(remote.key, draft.request, draft.changes, material: draft.material, materialID: draft.materialID)
            }
            drafts.removeAll { $0.id == draft.id }
        } catch where Self.isOffline(error) {
            if !drafts.contains(where: { $0.id == draft.id }) { drafts.append(draft) }
        }
    }

    func unsent(_ link: ServiceLink?) -> Int {
        guard let link else { return drafts.count }
        return drafts.filter { entry($0.project)?.remote?.link.connectionSession == link.connectionSession }.count
    }

    func drafts(_ project: String) -> [InvestmentDraft] { drafts.filter { $0.project == project } }

    func discard(_ draft: InvestmentDraft) { drafts.removeAll { $0.id == draft.id } }

    /// Sends a draft as it was written. Only after a conflict was shown does it follow the version stored meanwhile.
    func resend(_ draft: InvestmentDraft) async {
        var draft = draft
        if draft.conflict, let project = entry(draft.project)?.project {
            draft.request = UUID().uuidString
            draft.changes = draft.changes.map {
                InvestmentChange($0.type, $0.id, base: project.versions($0.type, $0.id).last?.rev ?? 0, $0.data)
            }
        }
        draft.conflict = false
        draft.problem = ""
        do {
            try await send(draft)
            guard let index = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
            draft.problem = "仍然连不上服务。"
            drafts[index] = draft
        } catch {
            draft.problem = InvestmentMessage.text(error, entry(draft.project)?.project)
            draft.conflict = (error as? InvestmentProblem)?.reason == "revision_conflict"
            if draft.conflict { try? await refresh(draft.project) }
            // The project may be gone, and the draft with it.
            if let index = drafts.firstIndex(where: { $0.id == draft.id }) { drafts[index] = draft }
        }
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
        guard let entry = entry(id), entry.project.isReadable(material.id) else { return nil }
        if entry.remote != nil { return fetched[id]?[material.digest].map { InvestmentText($0) } }
        guard let files else { return nil }
        if let known = texts[material.digest] { return InvestmentText(known) }
        guard let text = files.text(id, material.digest) else { return nil }
        if texts.count > 40 { texts.removeAll() }
        texts[material.digest] = text
        return InvestmentText(text)
    }

    /// Reads a text from the service, once. Local texts need no fetching.
    func fetch(_ id: String, _ material: InvestmentMaterial) async throws {
        guard let entry = entry(id), let remote = entry.remote, entry.project.isReadable(material.id),
              fetched[id]?[material.digest] == nil else { return }
        do {
            let text = try await remote.link.api.researchText(remote.key, material)
            if self.entry(id)?.project.isReadable(material.id) == true { fetched[id, default: [:]][material.digest] = text.frozen }
        } catch {
            if Self.isLost(error) || (error as? InvestmentProblem)?.reason == "material_withdrawn" { try? await refresh(id) }
            throw error
        }
    }

    /// Reads the texts that evidence quotes, so the page can show the passages.
    func fetchQuoted(_ id: String) async {
        guard let entry = entry(id), entry.remote != nil else { return }
        let records = entry.project.changes(since: 0)
        let points = records.filter { $0.type == "opinion" }.flatMap { $0.data?["points"]?.array ?? [] }
        let wanted = Set(records.filter { ["evidence", "finding"].contains($0.type) }.map { $0.text("material") } + points.map { $0.text("material") }).subtracting([""])
        for key in wanted.sorted() {
            guard !Task.isCancelled, let material = entry.project.materials[key] else { continue }
            do { try await fetch(id, material) } catch where Self.isOffline(error) { return } catch { continue }
        }
    }

    func quote(_ id: String, _ evidence: InvestmentRecord) -> String? {
        guard let material = entry(id)?.project.materials[evidence.text("material")] else { return nil }
        return text(id, material)?.quote(evidence.data?["position"] ?? .null)
    }

    func allow(_ id: String, _ material: String, model: InvestmentMaterial.Processing, export: Bool, viewers: [String]? = nil) async throws {
        if let remote = entry(id)?.remote {
            return try await remotely(id, remote) {
                try await remote.link.api.allowResearch(remote.key, material, model: model, export: export, viewers: viewers)
            }
        }
        try await update(id, material) { $0.model = model; $0.export = export }
    }

    /// Changes only what kind of material it is. Its permissions go out again as they are.
    func sort(_ id: String, _ material: InvestmentMaterial, as category: String) async throws {
        if let remote = entry(id)?.remote {
            return try await remotely(id, remote) {
                try await remote.link.api.allowResearch(remote.key, material.id, model: material.model, export: material.export, viewers: nil, category: category)
            }
        }
        try await update(id, material.id) { $0.category = category }
    }

    /// Like `write`, for an import that has to know what arrived. Nothing is left waiting to be sent.
    func deliver(_ id: String, _ changes: [InvestmentChange], material: NewMaterial? = nil,
                 materialID: String = InvestmentStore.newID("m")) async throws {
        let before = Set(drafts.map(\.id))
        try await write(id, changes, material: material, materialID: materialID)
        let names = changes.map(\.id)
        guard let left = drafts.first(where: {
            !before.contains($0.id) && $0.project == id && $0.changes.map(\.id) == names && (material == nil || $0.materialID == materialID)
        }) else { return }
        discard(left)
        throw URLError(.notConnectedToInternet)
    }

    /// Bytes of text a local project already holds. A service doesn't say.
    func textBytes(_ id: String) async -> Int? {
        guard let entry = entry(id), entry.remote == nil, let files else { return nil }
        let project = entry.project
        return await Task.detached { files.textBytes(project) }.value
    }

    /// The passages that stay when a material is withdrawn, by the evidence that quotes them.
    func excerpts(_ id: String, _ material: InvestmentMaterial) -> [String: String] {
        guard let project = entry(id)?.project, let text = text(id, material) else { return [:] }
        return project.excerpts(material.id, text)
    }

    func withdraw(_ id: String, _ material: String, excerpts keep: Bool = true) async throws {
        if let remote = entry(id)?.remote {
            let known = entry(id)?.excerpts == true
            return try await repeatably(id, remote, "withdraw:" + material, .bool(keep)) {
                try await remote.link.api.withdrawResearch(remote.key, $0, material, excerpts: known ? keep : nil)
            }
        }
        let item = entry(id)?.project.materials[material], digest = item?.digest
        let kept = keep ? item.map { excerpts(id, $0) } ?? [:] : [:]
        try await update(id, material, signals: true, clearing: !keep) {
            $0.withdrawn = max(1, Self.now)
            $0.excerpts = kept.isEmpty ? nil : kept
        }
        if let digest { texts[digest] = nil }
    }

    private func update(_ id: String, _ material: String, signals: Bool = false, clearing: Bool = false,
                        _ edit: @escaping @Sendable (inout InvestmentMaterial) -> Void) async throws {
        try await change(id) { project, now, _ in
            guard !project.info.archived else { throw InvestmentProblem(409, "archived") }
            guard var item = project.materials[material], item.available else { throw InvestmentProblem(404, "material_withdrawn") }
            edit(&item)
            item.seq = project.seq + 1
            var items = [InvestmentCommit.Item(material: item)]
            let reports = clearing ? project.keptReports(from: material) : []
            items += reports.map { report in
                var report = report
                (report.excerpts, report.seq) = (nil, project.seq + 1)
                return .init(material: report)
            }
            if signals {
                var next = project
                next.apply(InvestmentCommit(at: now, items: items))
                items += next.refreshSignals(now: now).map { .init(record: $0) }
            }
            return .init(items: items, forgotten: Set(reports.map(\.id)))
        }
    }

    // MARK: Reading position

    func mark(_ id: String, seen: Int? = nil, confirmed: Int? = nil, hide: (key: String, until: String)? = nil) async throws {
        if let remote = entry(id)?.remote {
            let field = seen != nil ? "seen" : confirmed != nil ? "confirmed" : "hide"
            let value: InvestmentValue = (seen ?? confirmed).map { .int($0) } ?? ["key": .text(hide?.key ?? ""), "until": .text(hide?.until ?? "")]
            return try await remotely(id, remote) { try await remote.link.api.markResearch(remote.key, field, value) }
        }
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

    // MARK: Participants of a Team project

    func candidates(_ id: String) async throws -> [InvestmentParticipant] {
        guard let remote = entry(id)?.remote else { return [] }
        let found = try await remote.link.api.researchCandidates(remote.key)
        let known = Set(remote.participants.map(\.member))
        return remote.participants.filter(\.active) + found.filter { !known.contains($0) }.map { InvestmentParticipant(member: $0) }
    }

    func save(_ id: String, base: Int, participants: [InvestmentParticipant]) async throws {
        guard let remote = entry(id)?.remote else { return }
        try await repeatably(id, remote, "members", ["base": .int(base), "members": .list(participants.map(\.value))]) {
            try await remote.link.api.saveResearchers(remote.key, $0, base: base, participants)
        }
    }

    func archive(_ id: String, confirm: Bool) async throws -> InvestmentArchive {
        guard let remote = entry(id)?.remote else { throw LibraryIssue.unavailable }
        return try await remote.link.api.exportResearch(remote.key, confirm: confirm)
    }

    /// Projects whose lead has left. Only the Team owner learns of them, without a name or content.
    func orphans() async -> [(link: ServiceLink, item: InvestmentOrphan)] {
        var result: [(link: ServiceLink, item: InvestmentOrphan)] = []
        for link in links where link.info.role == "owner" && link.info.investment?.participants == true {
            result += ((try? await link.api.researchOrphans()) ?? []).map { (link, $0) }
        }
        return result
    }

    func loadPortfolio() async {
        guard let files else { return }
        let turn = libraryTurn
        let (found, records) = await Task.detached { (Result { try files.portfolio() }, Result { try files.worth() }) }.value
        guard turn == libraryTurn else { return }
        // Each file has its own problem, so that one that can't be read leaves the other in use.
        switch found {
        case .success(let found): (savedPortfolio, portfolio, portfolioProblem) = (found, found ?? InvestmentPortfolio(), "")
        case .failure(let error): portfolioProblem = error.localizedDescription
        }
        switch records {
        case .success(let records): (savedWorth, worth, worthProblem) = (records, records ?? [:], "")
        case .failure(let error): worthProblem = error.localizedDescription
        }
        portfolioLoaded = true
    }

    /// The library a form was opened in, so that nothing entered for one library is saved in another.
    struct Library: Equatable {
        let location: LibraryLocation
        let prefix: String
    }
    var library: Library? { files.map { Library(location: $0.location, prefix: $0.prefix) } }

    /// Holdings stay in the library on this Mac. No service and no model ever gets them.
    func save(_ next: InvestmentPortfolio, in opened: Library? = nil) async throws {
        let files = try writable(portfolioProblem, opened), here = library, before = savedPortfolio, now = Self.now
        try await Task.detached { try files.save(next, expected: before, at: now) }.value
        guard library == here else { return }
        savedPortfolio = next
        portfolio = next
    }

    /// Valuations and returned cash of one holding. They stay on this Mac as well.
    func save(_ next: InvestmentWorth, of holding: String, in opened: Library?) async throws {
        let files = try writable(worthProblem, opened)
        let here = library, before = savedWorth, now = Self.now
        var all = worth
        all[holding] = next.isEmpty ? nil : next
        try await Task.detached { [all] in try files.save(all, expected: before, at: now) }.value
        guard library == here else { return }
        (savedWorth, worth) = (all, all)
    }

    private func writable(_ problem: String, _ opened: Library?) throws -> InvestmentFiles {
        guard let files, problem.isEmpty else { throw LibraryIssue.unavailable }
        guard opened == nil || opened == library else { throw LibraryWriter.Failure("打开这个窗口后，资料库已经切换，这次没有保存。") }
        return files
    }

    /// Both files or neither. It finishes in the library it began in, even when another one is opened meanwhile.
    func remove(_ holding: InvestmentHolding, in opened: Library?) async throws {
        guard worthProblem.isEmpty else { throw LibraryWriter.Failure("这项资产没有删除，因为它的估价记录现在读不出来。" + worthProblem) }
        let files = try writable(portfolioProblem, opened), here = library, before = savedPortfolio, records = savedWorth, now = Self.now
        var next = portfolio, kept = worth
        next.holdings.removeAll { $0.id == holding.id }
        let forgets = kept.removeValue(forKey: holding.id) != nil
        do {
            try await Task.detached { [next, kept] in
                try files.save(next, expected: before, at: now)
                guard forgets else { return }
                do { try files.save(kept, expected: records, at: now) } catch {
                    guard let before, (try? files.save(before, expected: next, at: now)) != nil else {
                        throw LibraryWriter.Failure("资产已经删除，但它的估价记录还留在文件里：" + error.localizedDescription)
                    }
                    throw LibraryWriter.Failure("这项资产没有删除，因为它的估价记录删不掉：" + error.localizedDescription)
                }
            }.value
        } catch {
            if library == here { await loadPortfolio() }
            throw error
        }
        guard library == here else { return }
        (savedPortfolio, portfolio) = (next, next)
        if forgets { (savedWorth, worth) = (kept, kept) }
    }

    struct Lesson: Identifiable, Sendable {
        let id: String
        /// Id of the entry it came from.
        let project: String
        let name: String
        let zone: TimeZone
        /// The decision looked back on, or the metric that differed.
        let about: String
        let record: InvestmentRecord
        /// What was said later to correct it. Both stay visible.
        let corrections: [String]
        var cause: String { record.text("cause") }
    }

    /// A project whose last resolution was a no or not yet. Archived ones are included, since nothing else reminds of them.
    struct Passed: Identifiable, Sendable {
        /// Id of the entry, as each project has at most one.
        let id: String
        let name: String
        let zone: TimeZone
        let archived: Bool
        let decision: InvestmentRecord
        let corrections: [String]
        /// Title of the committee memo it rested on.
        let memo: String
        /// The last look back.
        let outcome: InvestmentRecord?
        /// The day of the next one, empty when none is set.
        let next: String
        let due: Bool
    }

    /// The ones to look at now come first, and those without a day last.
    nonisolated static func sorted(_ items: [Passed]) -> [Passed] {
        items.sorted { a, b in
            if a.due != b.due { return a.due }
            if a.next != b.next { return !a.next.isEmpty && (b.next.isEmpty || a.next < b.next) }
            return (a.decision.at, a.id) > (b.decision.at, b.id)
        }
    }

    /// How decisions turned out and why results differed, newest first, and what was turned down. Also names the services that could not say.
    func lessons() async -> (found: [Lesson], passed: [Passed], missing: [String]) {
        var found: [Lesson] = [], passed: [Passed] = [], missing: [String] = []
        for entry in entries where entry.remote == nil {
            let project = entry.project
            for item in project.current("decision").filter({ $0.text("kind") == "outcome" }) + project.current("variance") {
                found.append(.init(id: entry.id + item.key, project: entry.id, name: project.info.name, zone: project.info.zone,
                                   about: item.type == "variance" ? project.label(item) : project.answered(item)?.text("reason") ?? "", record: item,
                                   corrections: project.corrections(of: item).map { $0.text("reason") }))
            }
            if let item = project.passed {
                passed.append(.init(id: entry.id, name: project.info.name, zone: project.info.zone, archived: project.info.archived, decision: item.decision,
                                    corrections: project.corrections(of: item.decision).map { $0.text("reason") },
                                    memo: project.record("memo", item.decision.text("memo"))?.text("title") ?? "", outcome: item.outcome, next: item.next,
                                    due: !item.next.isEmpty && item.next <= InvestmentClock.day(Self.today, in: project.info.zone)))
            }
        }
        for link in links {
            guard link.info.investment?.review == true, let items = try? await link.api.researchLessons() else { missing.append(link.name); continue }
            for item in items {
                let project = link.id + "/" + item.id
                found += item.found.map {
                    .init(id: project + $0.record.key, project: project, name: item.name, zone: TimeZone(identifier: item.timezone) ?? .current,
                          about: $0.record.type == "variance" ? $0.about + "　" + InvestmentLabel.period($0.record.data?["period"]) + "的偏差" : $0.about, record: $0.record,
                          corrections: ($0.corrections ?? []).map(\.reason))
                }
                if let last = item.passed {
                    passed.append(.init(id: project, name: item.name, zone: TimeZone(identifier: item.timezone) ?? .current, archived: item.state == "archived", decision: last.record,
                                        corrections: last.corrections.map(\.reason), memo: last.memo, outcome: last.outcome, next: last.next, due: last.due))
                }
            }
        }
        return (found.sorted { ($0.record.at, $0.id) > ($1.record.at, $1.id) }, Self.sorted(passed), missing)
    }

    var localFunding: [InvestmentFundingSummary.Item] { entries.filter { $0.remote == nil }.compactMap(InvestmentFundingSummary.Item.init) }

    /// Changes with the services that can be asked and with what is known of their projects.
    var fundingTurn: [String] {
        links.filter { $0.info.investment?.funding == true }.map(\.connectionSession.description) + entries.compactMap { entry in entry.remote.map { entry.id + " \($0.rev)" } }
    }

    /// A service that can't be reached has no entries, but what it holds is missing from the totals.
    var hasFunding: Bool { entries.contains { $0.funding && $0.project.info.enterprise } || links.contains { $0.info.investment?.funding == true } }

    /// Asked for, since archived projects are not read before someone opens them.
    func remoteFunding() async -> InvestmentFundingSummary {
        var result = InvestmentFundingSummary()
        for link in links where link.info.investment?.funding == true {
            do { result.items += try await link.api.researchFunding().map { try $0.item(in: link.id) } } catch { result.missing.append(link.name) }
        }
        return result
    }

    func trackRemotely(_ id: String, source: String, keywords: [String], enabled: Bool) async throws {
        guard let remote = entry(id)?.remote else { return }
        try await remotely(id, remote) { try await remote.link.api.trackResearch(remote.key, source: source, keywords: keywords, enabled: enabled) }
    }

    func change(_ id: String, _ body: @escaping @Sendable (InvestmentProject, Int, (InvestmentMaterial) -> String?) throws -> InvestmentFiles.Edit) async throws {
        guard let files else { throw LibraryIssue.unavailable }
        let now = Self.now
        store(try await Task.detached {
            try files.change(id, at: now) { project, text in try body(project, now, text) }
        }.value)
    }
}

extension InvestmentProject {
    /// The decision that an outcome looks back on, through corrections of it.
    func answered(_ outcome: InvestmentRecord) -> InvestmentRecord? {
        var item = record("decision", outcome.text("about")), seen: Set<String> = []
        while let found = item, found.text("kind") == "correction", seen.insert(found.id).inserted { item = record("decision", found.text("about")) }
        return item
    }

    /// Later corrections of a decision, also corrections of a correction.
    func corrections(of decision: InvestmentRecord) -> [InvestmentRecord] {
        var known: Set = [decision.id]
        return current("decision").filter { $0.text("kind") == "correction" && known.contains($0.text("about")) && known.insert($0.id).inserted }
    }

    /// Names what a record is about, for lists and messages.
    func label(_ record: InvestmentRecord) -> String {
        switch record.type {
        case "thesis": return record.text("statement")
        case "condition": return record.text("text")
        case "metric": return owned(record.text("name"), record)
        case "option", "tranche": return record.text("name")
        case "observation":
            return metricName(record.text("metric")) + "　" + InvestmentLabel.period(record.data?["period"])
        case "evidence": return materials[record.text("material")]?.title ?? "证据"
        case "task": return record.text("question")
        case "event", "report", "outlook": return record.text("title")
        case "decision": return record.text("reason")
        case "preview": return record.text("title")
        case "promise": return record.text("topic") + "：" + record.text("statement")
        case "variance":
            return metricName(record.text("metric")) + "　" + InvestmentLabel.period(record.data?["period"]) + "的偏差"
        case "calculation": return record.text("name")
        case "investigation": return record.text("question")
        case "finding": return isShown(record) ? record.text("text") : gone
        case "round": return record.text("question")
        case "opinion":
            if record.data?["to"] != nil { return "对「" + (self.record("opinion", record.text("to")).map(label) ?? "意见") + "」的回应" }
            return InvestmentLabel.value("role", record.text("role")) + "意见" + (record.data?["model"] == nil ? "" : "（模型）")
        case "memo": return record.text("title")
        case "signal": return self.record("condition", record.text("condition"))?.text("text") ?? "条件已删除"
        case "suggestion": return suggestion(record)
        default: return InvestmentLabel.type(record.type)
        }
    }

    private func suggestion(_ record: InvestmentRecord) -> String {
        let proposal = record.data?["proposal"]
        let value = isReadable(record.text("material")) ? nil : gone
        switch proposal?.text("type") {
        case "thesis": return "新判断：" + (proposal?.text("statement") ?? "")
        case "promise": return "管理层承诺：" + (proposal?.text("topic") ?? "") + "，" + (proposal?.text("statement") ?? "")
        case "observation":
            let metric = self.record("metric", proposal?.text("metric") ?? "")
            return "数值：" + metricName(proposal?.text("metric") ?? "") + "　" + InvestmentLabel.period(proposal?["period"]) + "　"
                + (value ?? InvestmentLabel.amount(proposal?.text("value") ?? "", metric))
        default:
            let thesis = self.record("thesis", record.data?["target"]?.text("id") ?? "")?.text("statement") ?? "判断已删除"
            return InvestmentLabel.value("relation", proposal?.text("relation") ?? "") + "判断：" + thesis
        }
    }

    func label(_ key: String) -> String {
        guard let split = key.firstIndex(of: ":") else { return key }
        let type = String(key[..<split]), id = String(key[key.index(after: split)...])
        if type == "material" { return materials[id]?.title ?? InvestmentLabel.unseen }
        guard let found = versions(type, id).last(where: { $0.data != nil }) else { return InvestmentLabel.type(type) }
        return InvestmentLabel.type(type) + "「" + String(label(found).prefix(60)) + "」"
    }

    /// Said in place of what rests on a material that can't be read. Someone who doesn't see every material can't tell which it is.
    var gone: String { told?.fulfilled == nil ? "材料已撤回" : "材料已撤回，或你无权查看" }

    /// Said in place of a figure that rests on a material this person may not see.
    static let withheld = "依据的材料你无权查看"

    /// Services from before figures were kept also lock those of a withdrawn material.
    func withheld(_ observation: InvestmentRecord) -> String {
        let sources = evidence(for: "observation", observation.id).map { materials[$0.evidence.text("material")] }
        return !sources.isEmpty && sources.allSatisfy { $0?.available == false } ? "依据的材料已撤回" : Self.withheld
    }

    func isHidden(_ key: String, on day: String) -> Bool { mark.hidden[key].map { $0 > day } ?? false }

    /// One line for the review block on the Today page, most urgent first.
    func review(on day: String, viewer: String = InvestmentStore.localAuthor) -> InvestmentReview {
        let signals = openSignals.filter { !isHidden("signal:" + $0.id, on: day) }
        let due = due(on: day, viewer: viewer).filter { !isHidden($0.id, on: day) }
        let fresh = updates.values.filter { $0.matched && $0.seq > mark.seen && tracks[$0.source]?.enabled != false }
        return .init(signals: signals, due: due, updates: fresh.sorted { ($0.published, $0.id) > ($1.published, $1.id) })
    }
}

struct InvestmentReview {
    let signals: [InvestmentRecord]
    let due: [InvestmentProject.Due]
    let updates: [InvestmentUpdate]
    var isEmpty: Bool { signals.isEmpty && due.isEmpty && updates.isEmpty }
}
