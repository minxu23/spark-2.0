import Foundation
import Observation
import SparkCore

/// Files on their way into research projects: read, sorted, shown, then stored one by one.
@MainActor @Observable
final class InvestmentIntake {
    enum Phase { case choosing, reading, ready, storing, finished }
    /// What became of one file.
    enum Outcome: Equatable {
        case stored(String), skipped(String), failed(String)
        var isStored: Bool { if case .stored = self { true } else { false } }
        var isFailed: Bool { if case .failed = self { true } else { false } }
    }
    /// Some figures of a table arrived before one part was refused.
    private struct Partial: Error { let stored: Int, cause: Error }

    struct Item: Identifiable {
        let file: InvestmentIntakeFile
        let digest: String
        var chosen: Bool
        var category: String
        var categoryBasis: String
        /// Empty until the person or a name decides.
        var project: String
        var projectBasis: String
        var outcome: Outcome?
        /// Lines of a table that were left out, each with its reason.
        var left: [String] = []
        var id: String { file.id }
        var isMaterial: Bool { if case .material = file.content { true } else { false } }
        var table: InvestmentTable? { if case .figures(let table) = file.content { table } else { nil } }
        var refusal: String? { if case .refused(let text) = file.content { text } else { nil } }
    }

    let store: InvestmentStore
    /// The project it was started from, or nil when every file is matched to one.
    let project: String?
    private(set) var phase = Phase.choosing
    var items: [Item] = []
    private(set) var notes: [String] = []
    private(set) var progress = (done: 0, total: 0)
    private(set) var stopping = false
    /// Why the rest was not tried.
    private(set) var interruption = ""
    /// Nil follows each project.
    var model: InvestmentMaterial.Processing?
    var export = false
    var viewers: [String]?
    var confirmed = false
    /// A date in the name of a file may also be the end of a period, so it can be left out.
    var usesNameDates = true
    /// Text each local project already holds.
    private(set) var held: [String: Int] = [:]
    @ObservationIgnored private var work: Task<Void, Never>?

    init(store: InvestmentStore, project: String?) {
        self.store = store
        self.project = project
    }

    var targets: [InvestmentStore.Entry] { store.active.filter(\.editable) }

    // MARK: Reading

    func read(_ urls: [URL]) {
        guard phase != .reading, phase != .storing, !urls.isEmpty else { return }
        work = Task { await load(urls) }
    }

    func load(_ urls: [URL]) async {
        phase = .reading
        (items, notes, interruption, progress) = ([], [], "", (0, 0))
        let today = InvestmentClock.day(InvestmentStore.now, in: project.flatMap { store.entry($0)?.project.info.zone } ?? .current)
        let targets = project == nil ? targets.map { InvestmentSorting.Target(id: $0.id, info: $0.project.info) } : []
        let step: @Sendable (Int, Int) async -> Void = { [weak self] done, total in await self?.advance(done, total) }
        let reading = Task.detached {
            let scan = try await InvestmentIntakeReader.scan(urls, today: today, step: step)
            let guesses = scan.files.map { file in
                let bare = (file.name as NSString).deletingPathExtension
                let digest = if case .material(let text, _, _) = file.content { text.digest } else { "" }
                return (digest, InvestmentSorting.category(folders: file.folders, file: bare, text: file.head),
                        InvestmentSorting.project(among: targets, folders: file.folders, file: bare, text: file.head))
            }
            return (scan, guesses)
        }
        do {
            let (scan, guesses) = try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
            items = zip(scan.files, guesses).map { file, guess in
                Item(file: file, digest: guess.0, chosen: true, category: guess.1.category, categoryBasis: guess.1.basis,
                     project: project ?? guess.2?.id ?? "", projectBasis: project == nil ? guess.2?.basis ?? "" : "")
            }
            notes = scan.notes
            await measure()
            phase = .ready
        } catch { phase = .choosing }
    }

    private func advance(_ done: Int, _ total: Int) { progress = (done, total) }

    private func measure() async {
        for id in Set(items.map(\.project)) where !id.isEmpty && held[id] == nil { held[id] = await store.textBytes(id) }
    }

    // MARK: Choosing

    func move(_ ids: Set<String>, to project: String) {
        for index in items.indices where ids.contains(items[index].id) { (items[index].project, items[index].projectBasis) = (project, "") }
        Task { await measure() }
    }

    func sort(_ ids: Set<String>, as category: String) {
        for index in items.indices where ids.contains(items[index].id) && items[index].isMaterial { (items[index].category, items[index].categoryBasis) = (category, "") }
    }

    func choose(_ ids: Set<String>, _ chosen: Bool) {
        for index in items.indices where ids.contains(items[index].id) { items[index].chosen = chosen }
    }

    /// What the present choice would do. Worked out once for each drawing of the window.
    struct Plan {
        /// Why a file needs no import: the project has this text, or an earlier file of the same choice does.
        var duplicates: [String: String] = [:]
        /// Files that will be stored, in the order they are shown.
        var selected: [Item] = []
        /// Figures by project. All tables of one project are read together, so that two files can't disagree unnoticed.
        var figures: [String: InvestmentTable.Merge] = [:]
        /// Limits the choice would exceed, said before anything is stored.
        var excess: [String] = []
        var needsProject = 0
    }

    func plan() -> Plan {
        var plan = Plan(), known: [String: [String: String]] = [:], earlier: [String: String] = [:]
        for item in items where item.refusal == nil {
            guard !item.project.isEmpty else { plan.needsProject += item.chosen ? 1 : 0; continue }
            if item.isMaterial {
                if known[item.project] == nil {
                    known[item.project] = Dictionary((store.entry(item.project)?.project.availableMaterials ?? []).map { ($0.digest, $0.title) }) { first, _ in first }
                }
                if let title = known[item.project]?[item.digest] { plan.duplicates[item.id] = "已在项目里：" + title; continue }
                if let twin = earlier[item.project + "|" + item.digest] { plan.duplicates[item.id] = "和「" + twin + "」内容相同"; continue }
                if item.chosen { earlier[item.project + "|" + item.digest] = item.file.name }
            }
            if item.chosen { plan.selected.append(item) }
        }
        for (id, chosen) in Dictionary(grouping: plan.selected, by: \.project).sorted(by: { $0.key < $1.key }) {
            guard let entry = store.entry(id) else { continue }
            let name = "「" + entry.project.info.name + "」", materials = chosen.count(where: \.isMaterial)
            let room = InvestmentLimits.materials - entry.project.availableMaterials.count
            if materials > room { plan.excess.append(name + "最多放 \(InvestmentLimits.materials) 份材料，还能放 \(max(0, room)) 份，现在选了 \(materials) 份。") }
            if chosen.reduce(0, { $0 + $1.file.bytes }) + (held[id] ?? 0) > InvestmentLimits.totalTextBytes { plan.excess.append(name + "的正文合计会超过 64 MB。") }
            let tables = chosen.compactMap { item in item.table.map { (name: item.file.name, table: $0) } }
            guard !tables.isEmpty else { continue }
            let merge = InvestmentTable.merge(tables, into: entry.project, confirmed: confirmed)
            plan.figures[id] = merge
            if entry.project.currentRecords.count + merge.changes.count > InvestmentLimits.records { plan.excess.append(name + "的记录会超过 \(InvestmentLimits.records) 条。") }
        }
        return plan
    }

    /// An older service cannot keep a category, so none is shown for its projects.
    func sorts(_ item: Item) -> Bool { item.isMaterial && store.entry(item.project)?.sorts != false }

    func published(_ item: Item) -> String {
        item.file.published.isEmpty && usesNameDates ? InvestmentSorting.date(in: item.file.name) ?? "" : item.file.published
    }

    func model(for entry: InvestmentStore.Entry) -> InvestmentMaterial.Processing { model ?? self.model(default: entry) }
    func model(default entry: InvestmentStore.Entry) -> InvestmentMaterial.Processing { entry.defaultModel ?? store.defaultModel }

    // MARK: Storing

    func start() {
        let plan = plan()
        guard phase == .ready, !plan.selected.isEmpty, plan.excess.isEmpty else { return }
        work = Task { await run() }
    }

    /// The file being written is finished first, so that nobody has to guess whether it arrived.
    func stop() {
        if phase == .storing { stopping = true } else { work?.cancel() }
    }

    func run() async {
        guard phase == .ready else { return }
        let known = plan(), plan = known.selected.map(\.id)
        phase = .storing
        (stopping, interruption, progress) = (false, "", (0, plan.count))
        for index in items.indices {
            let item = items[index]
            items[index].outcome = known.duplicates[item.id].map { .skipped($0) } ?? (item.chosen && item.refusal == nil && item.project.isEmpty ? .skipped("没有选择项目") : nil)
        }
        for id in plan {
            guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
            if stopping { interruption = "已停止，可以再导入一次同样的文件，已经放入的不会重复。"; break }
            let item = items[index]
            guard let entry = store.entry(item.project), entry.editable else {
                items[index].outcome = .failed("这个项目现在不能修改。")
                continue
            }
            do {
                items[index].outcome = if case .material(let text, let kind, let digest) = item.file.content {
                    try await store(item, text, kind, digest, entry)
                } else { try await store(item, entry) }
            } catch let failure {
                let partial = failure as? Partial, error = partial?.cause ?? failure, offline = InvestmentStore.isOffline(error)
                items[index].outcome = .failed((partial.map { "先放入了 \($0.stored) 个数值，后面的没有放入。" } ?? "")
                    + (offline ? "没有收到服务的答复。" : InvestmentMessage.text(error, store.entry(item.project)?.project)))
                if offline { interruption = "连不上服务，后面的没有再试。恢复后可以再导入一次，已经放入的不会重复。"; break }
                if (error as? InvestmentProblem)?.reason == "storage_full" { interruption = "服务器的存储空间不足，后面的没有再试。请联系管理员。之后可以再导入一次，已经放入的不会重复。"; break }
            }
            progress.done += 1
        }
        phase = .finished
        stopping = false
    }

    private func store(_ item: Item, _ text: InvestmentText, _ kind: String, _ digest: String?, _ entry: InvestmentStore.Entry) async throws -> Outcome {
        // Someone else may have put it in while this was running.
        if entry.project.availableMaterials.contains(where: { $0.digest == item.digest }) { return .skipped("已在项目里") }
        try await store.deliver(entry.id, [], material: .init(
            kind: kind, resource: InvestmentStore.fileMark + item.file.name, title: item.file.title, text: text, origin: item.file.origin, published: published(item),
            model: InvestmentSources.isClosed(item.file.origin) ? .none : model(for: entry), export: export, file: digest,
            viewers: entry.id == project ? viewers : nil, category: entry.sorts ? item.category : nil))
        return .stored("已放入" + (entry.sorts ? "，" + InvestmentSorting.name(item.category) : ""))
    }

    private func store(_ item: Item, _ entry: InvestmentStore.Entry) async throws -> Outcome {
        guard let table = item.table else { return .skipped("没有内容") }
        // Later tables see what earlier ones stored. Lines that disagree with another table were found before, and stay out.
        let tables = items.filter { $0.chosen && $0.project == entry.id }.compactMap { other in other.table.map { (name: other.file.name, table: $0) } }
        let all = InvestmentTable.merge(tables, into: entry.project, confirmed: confirmed)
        let own = InvestmentTable.merge([(item.file.name, table)], into: entry.project, confirmed: confirmed)
        let allowed = Set(all.changes.map(\.id)), figures = own.changes.filter { $0.type == "observation" && allowed.contains($0.id) }
        let needed = Set(figures.compactMap { $0.data?.text("metric") })
        let changes = own.changes.filter { $0.type == "metric" && needed.contains($0.id) } + figures
        let place = items.filter { $0.chosen && $0.project == entry.id && $0.table != nil }.firstIndex { $0.id == item.id }
        let left = table.problems + all.left.filter { $0.file == place }.map(\.text)
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index].left = left }
        var rest = changes[...], stored = 0
        while !rest.isEmpty {
            let part = Array(rest.prefix(InvestmentLimits.changes))
            do { try await store.deliver(entry.id, part) } catch where stored > 0 { throw Partial(stored: stored, cause: error) }
            stored += part.count { $0.type == "observation" }
            rest = rest.dropFirst(part.count)
        }
        let more = [own.same > 0 ? "\(own.same) 个已有" : nil, left.isEmpty ? nil : "\(left.count) 处没有导入"].compactMap { $0 }.map { "，" + $0 }.joined()
        return stored > 0 ? .stored("新增 \(stored) 个数值" + more) : .skipped("没有新的数值" + more)
    }

    var summary: String {
        let stored = items.count { $0.outcome?.isStored == true }, failed = items.count { $0.outcome?.isFailed == true }
        return "放入 \(stored) 个文件" + (failed > 0 ? "，\(failed) 个失败" : "") + "。" + interruption
    }
}
