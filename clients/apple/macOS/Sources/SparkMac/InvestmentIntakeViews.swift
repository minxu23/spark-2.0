import SparkCore
import SwiftUI
import UniformTypeIdentifiers

/// Chooses files or a folder, shows what was found and where it would go, and stores what the person leaves ticked.
struct InvestmentIntakeSheet: View {
    @State private var intake: InvestmentIntake
    @State private var marked = Set<String>()
    @State private var error = ""
    @State private var targeted = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    init(store: InvestmentStore, project: String?) { self.init(intake: InvestmentIntake(store: store, project: project)) }
    init(intake: InvestmentIntake) { _intake = State(initialValue: intake) }

    private var fixed: InvestmentStore.Entry? { intake.project.flatMap { intake.store.entry($0) } }

    var body: some View {
        // Only the preview needs it. While storing, every step would work it out again.
        let plan = intake.phase == .ready ? intake.plan() : .init()
        InvestmentFrame("从文件夹导入", width: 760, error: error, cancels: intake.phase != .finished && intake.phase != .storing) {
            switch intake.phase {
            case .choosing: choosing
            case .reading:
                ProgressView("正在读取 \(intake.progress.done) / \(intake.progress.total)", value: Double(intake.progress.done), total: Double(max(1, intake.progress.total)))
                Text("只在这台 Mac 上读取和归类，不联网，也不修改原文件。").foregroundStyle(Theme.muted)
            case .ready: ready(plan)
            case .storing:
                ProgressView(intake.stopping ? "正在完成当前这一份…" : "正在放入 \(intake.progress.done) / \(intake.progress.total)", value: Double(intake.progress.done), total: Double(max(1, intake.progress.total)))
                outcomes
            case .finished: finished
            }
        } actions: {
            switch intake.phase {
            case .reading: Button("停止读取") { intake.stop() }
            case .ready:
                Button("重新选择…", action: pick)
                Button("导入 \(plan.selected.count) 个文件") { intake.start() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                    .disabled(plan.selected.isEmpty || !plan.excess.isEmpty)
            case .storing: Button("停止导入") { intake.stop() }.disabled(intake.stopping)
            case .finished: Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            case .choosing: EmptyView()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard intake.phase == .choosing || intake.phase == .ready, !files.isEmpty else { return false }
            read(files)
            return true
        } isTargeted: { targeted = $0 }
        .interactiveDismissDisabled(intake.phase != .choosing && intake.phase != .finished)
        .keepsUnsaved("没有完成的文件夹导入", when: intake.phase == .storing)
        .onDisappear {
            let storing = intake.phase == .storing
            intake.stop()
            if storing, let project = intake.project { intake.store.notice = .init(project: project, text: "导入窗口已关闭，后面的文件没有放入。可以再导入一次，已经放入的不会重复。") }
        }
    }

    // MARK: Choosing

    @ViewBuilder private var choosing: some View {
        if let fixed { Text("放入「" + fixed.project.info.name + "」。").fontWeight(.medium) }
        else { Text("按项目名称、研究对象和代码，为每个文件找到已有的项目。找不到时由你选择，不会新建项目。") }
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.plus").font(.system(size: 30)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            Text("把文件或文件夹拖到这里").foregroundStyle(Theme.muted)
            Button("选择文件或文件夹…", action: pick).keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30)
        .background(targeted ? Theme.soft : .clear, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.field, style: .init(lineWidth: 1, dash: [5, 4])))
        VStack(alignment: .leading, spacing: 6) {
            Text("材料：PDF、DOCX、RTF、Markdown、TXT、HTML").fontWeight(.medium)
            Text("包含子文件夹，自动归类，导入前可以逐个修改。不会改动原文件。").foregroundStyle(Theme.muted)
            Text("数值：CSV").fontWeight(.medium).padding(.top, 6)
            Text("每行一个数值。必须有「指标、单位、期间、数值」四列，其余可以不填。例如：毛利率，%，2026Q3，38.2。Excel 表格请先另存为 CSV。").foregroundStyle(Theme.muted)
            Button("下载 CSV 模板…", action: saveTemplate).buttonStyle(.link).foregroundStyle(Theme.accent)
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "读取"
        panel.message = "选择文件夹，或选择多个文件。"
        guard panel.runModal() == .OK else { return }
        read(panel.urls)
    }

    private func read(_ urls: [URL]) {
        (marked, error) = ([], "")
        intake.read(urls)
    }

    private func saveTemplate() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "研究数值模板.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Data(InvestmentTable.template.utf8).write(to: url, options: .atomic) } catch { self.error = "模板没有保存：" + error.localizedDescription }
    }

    // MARK: Looking it over

    @ViewBuilder private func ready(_ plan: InvestmentIntake.Plan) -> some View {
        let usable = intake.items.filter { $0.refusal == nil && plan.duplicates[$0.id] == nil }
        let known = intake.items.filter { plan.duplicates[$0.id] != nil }, refused = intake.items.filter { $0.refusal != nil }
        if intake.items.isEmpty { Text("没有找到文件。隐藏文件和链接不会读取。").foregroundStyle(Theme.gold) }
        ForEach(intake.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(Theme.muted) }
        if !usable.isEmpty {
            heading("可以导入　\(usable.count)")
            tools(usable)
            LazyVStack(alignment: .leading, spacing: 0) { ForEach(usable) { row($0, plan) } }
            if plan.needsProject > 0 { Text("还有 \(plan.needsProject) 个文件没有选择项目，不会导入。").foregroundStyle(Theme.gold) }
            settings(plan)
        }
        ForEach(plan.excess, id: \.self) { Text($0 + "请取消勾选一些文件。").foregroundStyle(Theme.gold) }
        if !known.isEmpty {
            DisclosureGroup("不用再导入　\(known.count)") {
                LazyVStack(alignment: .leading, spacing: 0) { ForEach(known) { line($0.file.path, plan.duplicates[$0.id] ?? "") } }
            }
        }
        if !refused.isEmpty {
            DisclosureGroup("不能导入　\(refused.count)") {
                LazyVStack(alignment: .leading, spacing: 0) { ForEach(refused) { line($0.file.path, $0.refusal ?? "") } }
            }
        }
    }

    private func heading(_ text: String) -> some View { Text(text).font(.headline).accessibilityAddTraits(.isHeader) }

    private func line(_ path: String, _ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(path)
            Text(reason).font(.caption).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
    }

    /// Acts on the files marked in the list, or on all of them.
    private func tools(_ usable: [InvestmentIntake.Item]) -> some View {
        let marked = marked.intersection(usable.map(\.id)), ids = marked.isEmpty ? Set(usable.map(\.id)) : marked
        return HStack(spacing: 10) {
            Text(marked.isEmpty ? "点文件名可以多选" : "已选中 \(marked.count) 个").font(.callout).foregroundStyle(Theme.muted)
            Spacer()
            Button(marked.isEmpty ? "全部勾选" : "勾选") { intake.choose(ids, true) }
            Button(marked.isEmpty ? "全部不勾选" : "不勾选") { intake.choose(ids, false) }
            Menu("分类改为") { ForEach(InvestmentSorting.categories) { kind in Button(kind.name) { intake.sort(ids, as: kind.id) } } }.fixedSize().disabled(marked.isEmpty)
            if intake.project == nil {
                Menu("放入项目") { ForEach(intake.targets) { entry in Button(name(entry)) { intake.move(ids, to: entry.id) } } }.fixedSize().disabled(marked.isEmpty)
            }
        }
    }

    private func name(_ entry: InvestmentStore.Entry) -> String { entry.project.info.name + (entry.remote.map { "（" + $0.link.name + "）" } ?? "") }

    private func row(_ item: InvestmentIntake.Item, _ plan: InvestmentIntake.Plan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Toggle("导入" + item.file.name, isOn: Binding(get: { item.chosen }, set: { intake.choose([item.id], $0) })).toggleStyle(.checkbox).labelsHidden()
                Button {
                    if marked.remove(item.id) == nil { marked.insert(item.id) }
                } label: {
                    Text(item.file.name).fontWeight(marked.contains(item.id) ? .semibold : .regular).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(item.file.path).accessibilityAddTraits(marked.contains(item.id) ? .isSelected : [])
                if intake.project == nil {
                    Picker("项目", selection: Binding(get: { item.project }, set: { intake.move([item.id], to: $0) })) {
                        Text("选择项目").tag("")
                        ForEach(intake.targets) { Text(name($0)).tag($0.id) }
                    }.secondaryPicker().labelsHidden().frame(width: 170).accessibilityLabel(item.file.name + "的项目")
                }
                if intake.sorts(item) {
                    Picker("分类", selection: Binding(get: { item.category }, set: { intake.sort([item.id], as: $0) })) {
                        ForEach(InvestmentSorting.categories) { Text($0.name).tag($0.id) }
                    }.secondaryPicker().labelsHidden().frame(width: 140).accessibilityLabel(item.file.name + "的分类")
                } else { Text(item.isMaterial ? "材料" : "数值").foregroundStyle(Theme.muted).frame(width: 140, alignment: .leading) }
            }
            Text(details(item)).font(.caption).foregroundStyle(Theme.muted).padding(.leading, 26)
            if let table = item.table { figures(item, table) }
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
        .background(marked.contains(item.id) ? Theme.selection : .clear, in: .rect(cornerRadius: 6))
    }

    private func details(_ item: InvestmentIntake.Item) -> String {
        let folder = item.file.folders.dropFirst().joined(separator: "/"), date = intake.published(item)
        return [folder.isEmpty ? nil : folder, intake.sorts(item) && !item.categoryBasis.isEmpty ? "分类依据：" + item.categoryBasis : nil,
                item.projectBasis.isEmpty ? nil : "项目依据：" + item.projectBasis, item.isMaterial && !date.isEmpty ? "发布 " + date : nil,
                InvestmentSources.isClosed(item.file.origin) ? "来源的条款不允许交给模型" : nil].compactMap { $0 }.joined(separator: "　·　")
    }

    @ViewBuilder private func figures(_ item: InvestmentIntake.Item, _ table: InvestmentTable) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("读到 \(table.rows.count) 个数值" + (table.problems.isEmpty ? "" : "，\(table.problems.count) 行看不懂") + (table.unused.isEmpty ? "" : "。没有使用这些列：" + table.unused.joined(separator: "、"))).font(.callout)
            InvestmentIntakeProblems(texts: table.problems)
        }.padding(.leading, 26)
    }

    @ViewBuilder private func settings(_ plan: InvestmentIntake.Plan) -> some View {
        ForEach(plan.figures.sorted { $0.key < $1.key }, id: \.key) { id, merge in
            VStack(alignment: .leading, spacing: 4) {
                Text((intake.store.entry(id)?.project.info.name ?? "") + "：将新增 \(merge.added) 个数值" + (merge.same > 0 ? "，\(merge.same) 个已有相同数值" : "") + "。").fontWeight(.medium)
                if !merge.metrics.isEmpty { Text("新建指标：" + merge.metrics.joined(separator: "、") + "。没有写明口径的按合并、单期记录。").font(.callout).foregroundStyle(Theme.muted) }
                // The file doesn't say whose figures these are, so the person has to see where they go.
                if let owned = intake.store.entry(id)?.project.owned(merge), !owned.isEmpty { Text("放进已有的指标：" + owned.joined(separator: "、") + "。请确认是同一个对象。").font(.callout).foregroundStyle(Theme.gold) }
                InvestmentIntakeProblems(texts: merge.problems)
            }
        }
        if !plan.figures.isEmpty {
            Toggle("我已对照原文核对这些数值", isOn: $intake.confirmed)
            Text("不勾选时标为「未确认」，可以查看，但不参与条件和测算。").font(.caption).foregroundStyle(Theme.muted)
        }
        if plan.selected.contains(where: \.isMaterial) {
            VStack(alignment: .leading, spacing: 8) {
                InvestmentLabelled("交给模型处理") {
                    Picker("交给模型处理", selection: $intake.model) {
                        Text(fixed.map { "默认（" + InvestmentLabel.value("model", intake.model(default: $0).rawValue) + "）" } ?? "按各个项目的默认值").tag(InvestmentMaterial.Processing?.none)
                        ForEach(InvestmentMaterial.Processing.allCases, id: \.self) { Text(InvestmentLabel.value("model", $0.rawValue)).tag(Optional($0)) }
                    }.secondaryPicker().labelsHidden().fixedSize()
                }
                Text("从香港交易所网站（hkexnews.hk、hkex.com.hk）下载的文件请选择「" + InvestmentLabel.value("model", "none") + "」。能从下载记录认出来的会自动设为不允许，其余的 Spark 无法判断。").font(.caption).foregroundStyle(Theme.muted)
                Toggle("允许随项目导出", isOn: $intake.export)
                Toggle("没有写明发布日期时，使用文件名里的日期", isOn: $intake.usesNameDates)
                if let fixed { InvestmentAudience(entry: fixed, viewers: $intake.viewers) }
                Text(audience(plan)).font(.caption).foregroundStyle(Theme.muted)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
        }
    }

    private func audience(_ plan: InvestmentIntake.Plan) -> String {
        let entries = Set(plan.selected.map(\.project)).compactMap { intake.store.entry($0) }, places = Set(entries.compactMap { $0.remote?.place }).sorted()
        guard !places.isEmpty else { return "在项目里保存一份当前版本的正文，只有你能看到。以后原文件改动或删除，引用仍显示这一版。" }
        return "正文会从这台 Mac 发送到 " + places.joined(separator: "、") + "。" + (entries.contains(where: \.shared) ? "不限定时，项目的参与人都能看到，包括以后加入的人。" : "")
    }

    // MARK: Results

    @ViewBuilder private var outcomes: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            // What was never tried is said too, once nothing more will happen.
            let done = intake.phase == .finished, shown = intake.items.filter { $0.outcome != nil || done && $0.refusal == nil }
            ForEach(shown.filter { $0.outcome?.isFailed == true } + shown.filter { $0.outcome?.isFailed != true }) { item in
                switch item.outcome {
                case .stored(let text): line(item.file.path, text)
                case .skipped(let text): line(item.file.path, "跳过：" + text)
                case .failed(let text):
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.file.path)
                        Text("没有放入：" + text).font(.caption).foregroundStyle(Theme.gold)
                    }.padding(.vertical, 5)
                case nil: line(item.file.path, item.chosen ? "没有导入：导入中断了" : "没有导入：没有勾选")
                }
                if !item.left.isEmpty { InvestmentIntakeProblems(texts: item.left).padding(.bottom, 6) }
            }
        }
    }

    @ViewBuilder private var finished: some View {
        Text(intake.summary).fontWeight(.medium)
        let refused = intake.items.filter { $0.refusal != nil }
        if !refused.isEmpty {
            DisclosureGroup("不能导入　\(refused.count)") { LazyVStack(alignment: .leading, spacing: 0) { ForEach(refused) { line($0.file.path, $0.refusal ?? "") } } }
        }
        outcomes
    }
}

/// Lines that were left out, a few at first.
private struct InvestmentIntakeProblems: View {
    let texts: [String]
    @State private var shown = 3

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(Array(texts.prefix(shown).enumerated()), id: \.offset) { Text($1).font(.caption).foregroundStyle(Theme.gold) }
            if texts.count > shown {
                Button("还有 \(texts.count - shown) 处，继续显示") { shown += 200 }.buttonStyle(.link).font(.caption).foregroundStyle(Theme.accent)
            }
        }
    }
}
