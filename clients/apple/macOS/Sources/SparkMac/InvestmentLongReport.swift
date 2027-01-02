import Observation
import SparkCore
import SparkMobile
import SwiftUI

/// The long report over the materials of one project. It is kept while the app runs, so closing the sheet loses nothing.
@MainActor @Observable final class InvestmentLongReport {
    enum Stage { case choosing, running, draft, saved }

    var stage = Stage.choosing
    var topic = ""
    var focus = ""
    var depth = LongReport.Depth.standard
    var excluded = Set<String>()
    var step = ""
    var error = ""
    var title = ""
    var text = ""
    var saving = false
    /// Where a finished report stood before the choice was opened again.
    var earlier: Stage?
    /// Some source is shown to some participants only, so nothing of the report becomes a record that everyone reads.
    var isLimited = false
    /// The length of each material, by which the cost is told.
    var lengths: [String: Int] = [:]
    /// The materials in the order of their numbers.
    var used = [String]()
    /// What was taken into the project from the saved report.
    var judgements = Set<String>()
    var signals = Set<String>()
    var taken = ""
    @ObservationIgnored let cards = LongReport.Cards()
}

extension InvestmentStore {
    func longReport(_ id: String) -> InvestmentLongReport {
        if let kept = longReports[id] { return kept }
        let made = InvestmentLongReport()
        made.topic = entry(id)?.project.info.name ?? ""
        longReports[id] = made
        return made
    }

    /// Materials that these two models may read.
    func longReportMaterials(_ project: InvestmentProject, _ targets: [ModelConnection]) -> [InvestmentMaterial] {
        let all = project.availableMaterials.filter { project.isReadable($0.id) }
        return all.filter { item in targets.allSatisfy { refused(project, [item.id], by: $0).isEmpty } }
    }

    /// The texts of the materials, fetched where the project is on a service. Nil when one of them cannot be read.
    func longReportTexts(_ id: String, _ ids: [String]) async throws -> [(InvestmentMaterial, InvestmentText)]? {
        var result = [(InvestmentMaterial, InvestmentText)]()
        for key in ids {
            guard let item = entry(id)?.project.materials[key] else { return nil }
            try await fetch(id, item)
            guard let text = text(id, item) else { return nil }
            result.append((item, text))
        }
        return result
    }

    func writeLongReport(_ id: String, _ chosen: [String], _ report: InvestmentLongReport, jobs: LibraryJobs,
                         ask model: @escaping LongReportAsk = { try await $0.piece($1, most: $2) }) {
        guard !jobs.review.pending, !chosen.isEmpty else { return }
        let small = jobs.target(.summary), large = jobs.target(.report)
        guard ReviewScope.Targets(planner: small, response: large).isConfigured else {
            report.error = "请检查日常摘要模型、报告模型和服务地址。"
            return
        }
        let subject = report.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let focus = [subject, report.focus.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: "。")
        let depth = report.depth
        report.error = ""
        let before = report.earlier
        report.stage = .running
        report.step = "读取材料"
        jobs.review.start("生成洞察长报告") { [weak self] in
            do {
                guard let self, let texts = try await self.longReportTexts(id, chosen) else { throw LibraryIssue.changed }
                let excerpts = texts.map { InvestmentSuggest.Excerpt(material: $0.0.id, title: $0.0.title, digest: $0.0.digest, text: "", total: $0.1.body.count) }
                // Asked before every call, as a material can be withdrawn or closed to a model while the report is written.
                @MainActor func ask(_ target: ModelConnection, _ prompt: String, _ most: Int, _ article: Int?) async throws -> String {
                    @MainActor func check() throws {
                        try Task.checkCancellation()
                        guard jobs.target(.summary) == small, jobs.target(.report) == large,
                              let project = self.entry(id)?.project, chosen.allSatisfy({ project.isReadable($0) && project.materials[$0]?.available == true }),
                              self.refused(project, chosen, by: target).isEmpty else { throw LibraryIssue.changed }
                    }
                    try check()
                    // A card asks about its own material. What draws on all asks about all, in parts that the service can answer.
                    for group in article.map({ [[excerpts[$0 - 1]]] }) ?? Self.groups(excerpts) {
                        try await self.clear(id, group, for: target)
                    }
                    // Asking the service takes a while, and much can change meanwhile.
                    try check()
                    return try await model(target, prompt, most)
                }
                let materials = texts.map { item, text in
                    LongReport.Material(id: item.id, title: item.title, day: item.published,
                                        text: [text.summary, text.body].filter { !$0.isEmpty }.joined(separator: "\n\n"))
                }
                let result = try await LongReport.write(materials, focus: focus, about: subject, depth: depth, smallRoom: small.longRoom, largeRoom: large.longRoom,
                                                        maker: small.description + large.description,
                                                        cards: report.cards,
                                                        small: { try await ask(small, $0, $1, $2) },
                                                        large: { try await ask(large, $0, $1, $2) }) { step in
                    switch step {
                    case let .cards(done, total): report.step = "逐篇做摘要卡 \(done)/\(total)"
                    case .outline: report.step = "归纳骨架"
                    case let .writing(done, total): report.step = "分章撰写 \(done + 1)/\(total)"
                    case let .checking(done, total): report.step = "核对出处 \(done + 1)/\(total)"
                    }
                }
                report.used = chosen
                let sources = materials.enumerated().map { "- [\($0.offset + 1)] \($0.element.title)" }.joined(separator: "\n")
                report.text = ReviewWriting.cited(result.body, count: materials.count).trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n## 出处\n\n" + sources
                report.title = "洞察报告：" + String((result.title.isEmpty ? subject : result.title).prefix(50))
                (report.stage, report.earlier) = (.draft, nil)
                (report.judgements, report.signals, report.taken) = ([], [], "")
            } catch {
                // A report that was there before the attempt stays.
                (report.stage, report.earlier) = (before ?? .choosing, nil)
                guard !Task.isCancelled else { return }
                report.error = error is LibraryIssue ? "材料、授权或模型已变化，请重新确认。" :
                    (error as? LibraryWriter.Failure)?.errorDescription ?? (error as? LongReport.Problem)?.message ?? InvestmentMessage.text(error, self?.entry(id)?.project)
            }
        }
    }

    /// Materials in parts of about four million bytes of text at most.
    nonisolated static func groups(_ excerpts: [InvestmentSuggest.Excerpt]) -> [[InvestmentSuggest.Excerpt]] {
        var groups = [[InvestmentSuggest.Excerpt]](), length = 0
        for item in excerpts {
            if groups.isEmpty || length + item.total > 1_300_000 { groups.append([]); length = 0 }
            groups[groups.count - 1].append(item)
            length += item.total
        }
        return groups
    }

    /// Puts the report among the materials, as written from the others. So whoever may not see one of those does not see the report.
    func saveLongReport(_ id: String, _ report: InvestmentLongReport) async {
        guard report.stage == .draft, !report.saving, let entry = entry(id) else { return }
        report.saving = true
        defer { report.saving = false }
        let project = entry.project
        let sources = report.used.compactMap { project.materials[$0] }
        guard sources.count == report.used.count, sources.allSatisfy({ $0.available && project.isReadable($0.id) }) else {
            report.error = "有材料已经撤回或看不到了，这份报告不能放进项目。"
            return
        }
        // Who may see the report: who may see all of its sources.
        let limited = sources.compactMap(\.viewers).map(Set.init)
        // An empty list would mean everyone, so whoever saves it is named when no one may see all.
        let viewers = limited.first.map { first in
            // Whoever has left the project stays named on old materials and cannot be named on a new one.
            let both = limited.dropFirst().reduce(first) { $0.intersection($1) }.intersection(entry.members.keys)
            return both.isEmpty ? [entry.me] : both.sorted()
        }
        let material = InvestmentStore.newID("m")
        var value = NewMaterial(resource: "洞察报告/" + material, title: String(report.title.prefix(200)), text: InvestmentText(body: report.text))
        value.model = project.processing(report.used)
        value.export = sources.allSatisfy(\.export)
        value.viewers = viewers
        value.category = "research"
        // A service may already hold this text, from a try whose answer was lost.
        let kept = existing(id, value)?.id ?? material
        do {
            try await deliver(id, [.init("report", InvestmentStore.newID("r"), [
                "title": .text(value.title), "material": .text(kept), "materials": .list(report.used.sorted().map { .text($0) }),
                "asOf": .text(InvestmentClock.day(InvestmentStore.today, in: project.info.zone))
            ])], material: value, materialID: kept)
            report.error = ""
            report.isLimited = !report.used.allSatisfy(project.isOpenToAll)
            report.stage = .saved
        } catch { report.error = InvestmentMessage.text(error, self.entry(id)?.project) }
    }

    func takeFromLongReport(_ id: String, _ report: InvestmentLongReport) async {
        guard report.stage == .saved, !report.saving, !report.isLimited, entry(id) != nil else { return }
        report.saving = true
        defer { report.saving = false }
        // A source may have been closed to some or withdrawn since the report was saved.
        if self.entry(id)?.remote != nil { await load(open: id) }
        guard let entry = self.entry(id) else { return }
        guard report.used.allSatisfy(entry.project.isOpenToAll) else {
            report.isLimited = true
            (report.judgements, report.signals) = ([], [])
            return
        }
        func record(_ type: String, _ field: String, _ text: String, _ most: Int) -> InvestmentChange {
            let data = InvestmentField.starting(type, me: entry.me, info: entry.project.info).setting(field, .text(String(text.prefix(most))))
            return .init(type, InvestmentStore.newID(String(type.prefix(1))), data)
        }
        let changes = LongReport.judgements(in: report.text).filter(report.judgements.contains).map { record("thesis", "statement", $0, 2000) }
            + LongReport.signals(in: report.text).filter(report.signals.contains).map { record("task", "question", $0, 2000) }
        guard !changes.isEmpty else { return }
        do {
            try await write(id, changes)
            report.taken = "已记下\(report.judgements.count)条判断、\(report.signals.count)条待办。"
            (report.judgements, report.signals) = ([], [])
            report.error = ""
        } catch { report.error = InvestmentMessage.text(error, self.entry(id)?.project) }
    }
}

struct InvestmentLongReportSheet: View {
    let workspace: Workspace
    let project: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let store = workspace.research
        if let entry = store.entry(project), let jobs = workspace.jobs {
            content(entry, jobs, store.longReport(project))
        } else {
            InvestmentFrame("写长报告") { Text("请先打开本机资料库。模型设置保存在那里。") }
        }
    }

    private func content(_ entry: InvestmentStore.Entry, _ jobs: LibraryJobs, _ report: InvestmentLongReport) -> some View {
        @Bindable var report = report
        let store = workspace.research
        let targets = [jobs.target(.summary), jobs.target(.report)]
        let materials = store.longReportMaterials(entry.project, targets)
        let chosen = materials.map(\.id).filter { !report.excluded.contains($0) }
        let hidden = entry.project.availableMaterials.filter { entry.project.isReadable($0.id) }.count - materials.count
        return InvestmentFrame("写长报告", width: 720, error: report.error) {
            switch report.stage {
            case .choosing:
                TextField("主题", text: $report.topic).textFieldStyle(.roundedBorder).accessibilityIdentifier("research.report.topic")
                TextField("关注点（可不填）", text: $report.focus, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                Picker("深度", selection: $report.depth) {
                    ForEach(LongReport.Depth.allCases, id: \.self) { Text("\($0.rawValue)，\($0.chapters)章").tag($0) }
                }.pickerStyle(.segmented)
                Text("将使用的材料　\(chosen.count)").font(.headline)
                ForEach(materials) { item in
                    Toggle(item.title, isOn: Binding { !report.excluded.contains(item.id) } set: { on in
                        if on { report.excluded.remove(item.id) } else { report.excluded.insert(item.id) }
                    }).toggleStyle(.checkbox)
                }
                if hidden > 0 { Text("另有\(hidden)份材料的授权不允许交给这两个模型。").foregroundStyle(Theme.muted) }
                Text(chosen.allSatisfy { report.lengths[$0] != nil } ? workspace.longReportCost(chosen.compactMap { report.lengths[$0] }, depth: report.depth) : "正在估算费用…")
                    .font(.callout).foregroundStyle(Theme.muted)
            case .running:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(report.step)
                }
                Text("关掉这个窗口不会中断。").foregroundStyle(Theme.muted)
            case .draft, .saved:
                Text(report.title).font(.title3.bold()).textSelection(.enabled)
                if report.stage == .saved { taking(report) }
                CitedText(report.text, numbers: []) { _ in }
            }
        } actions: {
            switch report.stage {
            case .choosing:
                if let earlier = report.earlier { Button("返回草稿") { (report.stage, report.earlier) = (earlier, nil) } }
                Button(jobs.review.pending ? "正在处理另一项" : "生成") { store.writeLongReport(project, chosen, report, jobs: jobs) }
                    .disabled(jobs.review.pending || chosen.count < 2).accessibilityIdentifier("research.report.make")
            case .running:
                Button("停止") { jobs.review.stop() }
            case .draft:
                Button("重新选择") { (report.stage, report.earlier) = (.choosing, .draft) }
                Button("放进项目") { Task { await store.saveLongReport(project, report) } }.disabled(report.saving || !entry.editable)
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("research.report.save")
            case .saved:
                Button("再写一份") { (report.stage, report.earlier) = (.choosing, .saved) }
                Button("记到项目里") { Task { await store.takeFromLongReport(project, report) } }
                    .disabled(report.saving || (report.judgements.isEmpty && report.signals.isEmpty))
            }
        }.frame(height: 680)
        .task(id: materials.map(\.id)) {
            for item in materials where report.lengths[item.id] == nil {
                try? await store.fetch(project, item)
                if Task.isCancelled { return }
                report.lengths[item.id] = store.text(project, item)?.body.count ?? LongReport.mostText
            }
        }
    }

    @ViewBuilder private func taking(_ report: InvestmentLongReport) -> some View {
        if report.isLimited {
            Text("报告已放进项目的材料。来源里有只给部分参与人看、或已经撤回的材料，所以不能把报告里的话记成大家都能看到的判断和待办。").foregroundStyle(Theme.muted)
        } else {
            takingChoices(report)
        }
    }

    @ViewBuilder private func takingChoices(_ report: InvestmentLongReport) -> some View {
        Text(report.taken.isEmpty ? "报告已放进项目的材料。下面可以挑要记下的内容。" : report.taken).foregroundStyle(Theme.muted)
        picks("记为判断", LongReport.judgements(in: report.text), Binding { report.judgements } set: { report.judgements = $0 })
        picks("记为待办", LongReport.signals(in: report.text), Binding { report.signals } set: { report.signals = $0 })
        Divider()
    }

    @ViewBuilder private func picks(_ title: String, _ items: [String], _ chosen: Binding<Set<String>>) -> some View {
        if !items.isEmpty {
            Text(title).font(.headline)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                Toggle(item, isOn: Binding { chosen.wrappedValue.contains(item) } set: { on in
                    if on { chosen.wrappedValue.insert(item) } else { chosen.wrappedValue.remove(item) }
                }).toggleStyle(.checkbox)
            }
        }
    }
}
