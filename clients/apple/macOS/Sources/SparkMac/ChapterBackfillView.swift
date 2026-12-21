import SwiftUI

struct ChapterBackfillView: View {
    let workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs
    @State private var plans: [ChapterBackfill.Plan] = []
    @State private var loadedGeneration: UUID?
    @State private var loadedLocation: LibraryLocation?
    @State private var selection: Set<String> = []
    @State private var preview: Preview?
    @State private var confirmingCloud = false
    @State private var run: Run?
    @State private var stopping = false
    @State private var result: String?
    @State private var notice: String?

    private struct Preview {
        let id = UUID()
        let plans: [ChapterBackfill.Plan]
        let generation: UUID
        let selection: Set<String>
        let jobs: LibraryJobs
        let target: ModelConnection

        var limit: Int { plans.count }
    }

    private struct Run {
        let id = UUID()
        let jobs: LibraryJobs
        let task: Task<Void, Never>
    }

    private var target: ModelConnection? { workspace.jobs?.target(.episode) }
    private var scanGeneration: UUID? { run == nil ? workspace.local?.generation : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let result {
                Text(verbatim: result).font(.callout).textSelection(.enabled)
                    .accessibilityIdentifier("chapterBackfill.result")
            }
            if let notice {
                secondary(notice)
            }
            if let run {
                progress(run)
            } else if let preview {
                previewPage(preview)
            } else {
                picker
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.ink)
        .tint(prefs.accent)
        .buttonStyle(.automatic)
        .task(id: scanGeneration) { await loadPlans() }
        .task(id: run?.id) { await finishRun() }
        .onDisappear { run?.task.cancel() }
        .onChange(of: target) { invalidatePreview() }
        .onChange(of: selection) { invalidatePreview() }
        .onChange(of: workspace.local?.generation) { invalidatePreview() }
        .onChange(of: workspace.jobs.map { ObjectIdentifier($0) }) { invalidatePreview() }
        .alert("确认发送章节标题？", isPresented: $confirmingCloud, presenting: preview) { approval in
            Button("取消", role: .cancel) {}
            Button("确认发送并开始") { start(approval) }
        } message: { approval in
            Text(verbatim: cloudDisclosure(approval))
        }
    }

    @ViewBuilder private var picker: some View {
        secondary("补齐本机播客笔记的章节短标题，仅更新笔记元数据，正文保留。遇到冲突会跳过。")
        if let target {
            secondary("节目整理模型 · " + modelLabel(target))
        }
        if workspace.local == nil || workspace.jobs == nil {
            secondary("请先打开本机资料库。")
        } else if loadedGeneration != workspace.local?.generation {
            ProgressView("正在查找待补齐的单集…")
        } else if plans.isEmpty {
            secondary("暂无需要补齐章节短标题的单集。")
        } else {
            if workspace.jobs?.hasServiceWork == true {
                secondary("本机有任务正在运行，请等待任务结束后再开始。")
            }
            if target?.model.isEmpty == true {
                secondary("请先在「我的 → 助手与模型」设置节目整理模型。")
            }
            Text("已选 \(selection.count) / \(plans.count) 期").font(.callout)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { pickerButtons }
                VStack(alignment: .leading, spacing: 8) { pickerButtons }
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(plans) { plan in
                    Toggle(isOn: Binding(
                        get: { selection.contains(plan.id) },
                        set: { checked in
                            if checked { selection.insert(plan.id) }
                            else { selection.remove(plan.id) }
                        }
                    )) {
                        episodeLabel(plan)
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 9)
                    Theme.rule.frame(height: 1).accessibilityHidden(true)
                }
            }
        }
    }

    @ViewBuilder private var pickerButtons: some View {
        Button(selection.count == plans.count ? "取消全选" : "全选") {
            selection = selection.count == plans.count ? [] : Set(plans.map(\.id))
        }
        .accessibilityIdentifier("chapterBackfill.selectAll")
        Button("预览所选") { makePreview() }
            .disabled(selection.isEmpty || target?.model.isEmpty != false || workspace.jobs?.hasServiceWork != false)
            .accessibilityIdentifier("chapterBackfill.preview")
    }

    private func previewPage(_ approval: Preview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("待补标题预览").font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(approval.limit) 期 · \(approval.plans.reduce(0) { $0 + $1.titles.count }) 个章节")
                .font(.callout)
            if approval.target.provider == .local {
                secondary("将在本机使用 \(modelLabel(approval.target))。模型仅接收下列章节标题，按单集串行处理，每期最多调用一次。")
            } else {
                secondary(cloudDisclosure(approval))
            }
            if approval.jobs.hasServiceWork {
                secondary("本机有任务正在运行，请等待任务结束后再开始。")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { previewButtons(approval) }
                VStack(alignment: .leading, spacing: 8) { previewButtons(approval) }
            }
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(approval.plans) { plan in
                    VStack(alignment: .leading, spacing: 6) {
                        episodeLabel(plan)
                        ForEach(plan.titles.indices, id: \.self) { index in
                            Text(verbatim: plan.titles[index])
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Theme.rule.frame(height: 1).accessibilityHidden(true)
                }
            }
        }
    }

    @ViewBuilder private func previewButtons(_ approval: Preview) -> some View {
        Button("返回选择") { preview = nil }
        Button(approval.target.provider == .local ? "开始补齐" : "继续确认…") {
            if approval.target.provider == .local { start(approval) }
            else { confirmingCloud = true }
        }
        .buttonStyle(.borderedProminent)
        .disabled(approval.jobs.hasServiceWork)
        .accessibilityIdentifier("chapterBackfill.continue")
    }

    private func progress(_ run: Run) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView {
                Text(verbatim: run.jobs.importProgress.isEmpty ? "正在准备补齐…" : run.jobs.importProgress)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("chapterBackfill.progress")
            Button(stopping ? "正在取消…" : "取消任务") {
                stopping = true
                run.task.cancel()
            }
            .disabled(stopping)
            .accessibilityIdentifier("chapterBackfill.cancel")
        }
    }

    private func episodeLabel(_ plan: ChapterBackfill.Plan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: plan.title).font(.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            secondary(plan.source.isEmpty ? "\(plan.titles.count) 个章节" : "\(plan.source) · \(plan.titles.count) 个章节")
        }
    }

    private func secondary(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func modelLabel(_ target: ModelConnection) -> String {
        let host = target.provider == .compatible ? URLComponents(string: target.base)?.host : nil
        return [target.provider.rawValue, target.model.isEmpty ? "未设置模型" : target.model, host]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func cloudDisclosure(_ approval: Preview) -> String {
        "将仅把预览中的原章节标题发送给 \(modelLabel(approval.target))。单集名、节目来源、正文和附件留在本机。章节标题可能含私人信息，服务商可能保留请求并收取费用。按单集串行处理，每期最多 1 次，本批最多 \(approval.limit) 次请求。"
    }

    private func loadPlans() async {
        guard run == nil, let library = workspace.local, loadedGeneration != library.generation else { return }
        let scan = Task.detached(priority: .userInitiated) { ChapterBackfill.plans(library) }
        let found = await withTaskCancellationHandler {
            await scan.value
        } onCancel: {
            scan.cancel()
        }
        guard !Task.isCancelled, run == nil, workspace.local?.generation == library.generation else { return }
        plans = found
        if loadedLocation == library.location { selection.formIntersection(found.map(\.id)) }
        else { selection = [] }
        loadedLocation = library.location
        loadedGeneration = library.generation
    }

    private func makePreview() {
        guard let generation = loadedGeneration, workspace.local?.generation == generation,
              let jobs = workspace.jobs, !jobs.hasServiceWork, let target, !target.model.isEmpty else { return }
        let chosen = plans.filter { selection.contains($0.id) }
        guard !chosen.isEmpty else { return }
        notice = nil
        preview = Preview(plans: chosen, generation: generation, selection: selection, jobs: jobs, target: target)
    }

    private func invalidatePreview() {
        guard preview != nil else { return }
        preview = nil
        confirmingCloud = false
        notice = "资料库、所选单集或模型已变化，请重新预览和确认。"
    }

    private func start(_ approval: Preview) {
        guard preview?.id == approval.id, run == nil, selection == approval.selection,
              workspace.local?.generation == approval.generation,
              workspace.jobs === approval.jobs, target == approval.target else {
            invalidatePreview()
            return
        }
        let jobs = approval.jobs
        guard !jobs.hasServiceWork else {
            notice = "本机有任务正在运行，请等待任务结束后重新确认。"
            return
        }
        preview = nil
        confirmingCloud = false
        result = nil
        notice = nil
        stopping = false
        jobs.importSummary = ""
        jobs.backfillChapters(approval.plans, workspace: workspace, approved: approval.target)
        if let task = jobs.task {
            run = Run(jobs: jobs, task: task)
        } else {
            result = jobs.importSummary.isEmpty ? "未能启动补齐任务。" : jobs.importSummary
        }
    }

    private func finishRun() async {
        guard let run else { return }
        await run.task.value
        guard !Task.isCancelled, self.run?.id == run.id else { return }
        result = run.jobs.importSummary.isEmpty ? "补齐任务已结束。" : run.jobs.importSummary
        self.run = nil
    }
}
