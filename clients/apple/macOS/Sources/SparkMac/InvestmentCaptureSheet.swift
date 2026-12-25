import SparkCore
import SwiftUI

struct InvestmentCaptureSheet: View {
    private enum Purpose: String, CaseIterable {
        case supports = "支持一个判断", opposes = "反驳一个判断", figure = "录入或佐证一个数值", condition = "用于核实一个条件", promise = "用于核对管理层承诺",
             task = "关闭一个待办", report = "存为项目报告", context = "仅作背景"
    }

    let workspace: Workspace
    let capture: InvestmentCapture
    @State private var project = ""
    @State private var source: InvestmentSource?
    @State private var material: InvestmentStore.NewMaterial?
    @State private var position: InvestmentValue?
    @State private var search = ""
    @State private var purpose = Purpose.context
    @State private var target = ""
    @State private var evidence: InvestmentValue = ["nature": "disclosed"]
    @State private var figure: InvestmentValue = ["kind": "actual", "confirmed": false]
    @State private var metric: InvestmentValue = ["name": "", "unit": "", "scope": "consolidated", "span": "single"]
    @State private var newMetric = false
    @State private var closing = ""
    @State private var cited = Set<String>()
    @State private var model = InvestmentMaterial.Processing.external
    @State private var export = false
    @State private var viewers: [String]?
    @State private var creating = false
    @State private var adding: InvestmentForm.Request?
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    private var store: InvestmentStore { workspace.research }
    private var article: Article? { capture.articles.count == 1 ? capture.articles.first : nil }
    private var entry: InvestmentStore.Entry? { store.entry(project) }

    private var existing: InvestmentMaterial? {
        guard var material else { return nil }
        material.viewers = viewers
        return store.existing(project, material)
    }

    var body: some View {
        InvestmentFrame("加入研究项目", width: 600, error: error) {
            if targets.isEmpty {
                Text("还没有可以写入的研究项目。").foregroundStyle(Theme.muted)
                Button("新建研究项目…") { creating = true }
            } else {
                InvestmentLabelled("项目") {
                    HStack {
                        Picker("项目", selection: $project) { ForEach(targets) { Text(label($0)).tag($0.id) } }.secondaryPicker().labelsHidden()
                        Button("新建…") { creating = true }
                    }
                }
            }
            if let article { single(article) } else {
                Text("\(capture.articles.count) 篇资料会作为背景材料放入。之后可以在项目里逐段引用。")
                ForEach(capture.articles) { Text("· " + $0.title).lineLimit(1) }
                permissions
            }
        } actions: {
            Button("加入", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                .disabled(saving || !ready)
        }
        .task {
            await store.load()
            if project.isEmpty { project = [store.reviewing, store.lastUsed].compactMap { $0 }.first { id in targets.contains { $0.id == id } } ?? targets.first?.id ?? "" }
            model = entry?.defaultModel ?? store.defaultModel
            guard source == nil, let article else { return }
            let sources = InvestmentSource.all(article)
            source = sources.first { $0.part == capture.part && !$0.pdf } ?? sources.first
            if !capture.quote.isEmpty { purpose = .supports } else if article.kind == "报告" { purpose = .report }
        }
        .task(id: source) { await freeze() }
        .onChange(of: project) {
            pickOnlyThesis()
            cited = []
            // It names a company of the project chosen before.
            metric = metric.setting("subject", nil)
            viewers = nil
            model = entry?.defaultModel ?? store.defaultModel
        }
        .onChange(of: purpose) { pickOnlyThesis() }
        .sheet(item: $adding, onDismiss: pickOnlyThesis) { InvestmentForm(store: store, project: project, request: $0) }
        .sheet(isPresented: $creating) { InvestmentInfoForm(store: store, entry: nil) { project = $0 } }
    }

    /// With one judgement in the project there is nothing to choose.
    private func pickOnlyThesis() {
        let theses = entry?.project.current("thesis") ?? []
        target = [.supports, .opposes].contains(purpose) && theses.count == 1 ? theses[0].id : ""
    }

    private var targets: [InvestmentStore.Entry] { store.active.filter(\.editable) }

    private func label(_ entry: InvestmentStore.Entry) -> String {
        entry.project.info.name + (entry.remote.map { "（" + $0.link.name + "）" } ?? "")
    }

    private var audience: String {
        guard let entry, let remote = entry.remote else { return "只有你能看到这个本机项目。" }
        let sent = "正文会从这台 Mac 发送到 " + remote.place + "。"
        return sent + (entry.shared ? (entry.reviews ? "不限定时，" : "") + "项目的参与人都能看到，包括以后加入的人。你离开 Team 后，它仍会留在项目里，由负责人撤回。" : "只有你能看到这个项目。")
    }

    private var ready: Bool {
        guard entry != nil else { return false }
        guard article != nil else { return true }
        guard material != nil else { return false }
        switch purpose {
        case .context: return true
        case .report: return true
        case .supports, .opposes, .condition, .promise: return position != nil && !target.isEmpty
        case .task: return position != nil && !target.isEmpty && SparkText.hasVisibleText(closing)
        case .figure: return position != nil
        }
    }

    // MARK: One article

    @ViewBuilder private func single(_ article: Article) -> some View {
        let sources = InvestmentSource.all(article)
        VStack(alignment: .leading, spacing: 6) {
            Text(article.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            if sources.count > 1 {
                InvestmentLabelled("引用哪一份") {
                    Picker("引用哪一份", selection: $source) { ForEach(sources) { Text($0.label).tag(Optional($0)) } }.secondaryPicker().labelsHidden()
                }
            }
            if sources.isEmpty { Text("这篇资料没有可以引用的正文。").foregroundStyle(Theme.gold) }
        }
        if let entry, let material {
            let purposes = Purpose.allCases.filter { ($0 != .report || article.kind == "报告") && ($0 != .promise || entry.analysis) }
            InvestmentLabelled("用途") {
                Picker("用途", selection: $purpose) { ForEach(purposes, id: \.self) { Text($0.rawValue).tag($0) } }.secondaryPicker().labelsHidden()
            }
            switch purpose {
            case .context: Text("只放入材料，以后可以在项目里逐段引用。").foregroundStyle(Theme.muted)
            case .report: reportFields(entry)
            default:
                passage(material)
                targetFields(entry)
                InvestmentFields(type: "evidence", fields: InvestmentField.all("evidence", editing: false).filter {
                    ["nature", "informant", "published"].contains($0.key) || purpose == .condition && ["subject", "verdict"].contains($0.key)
                }, draft: $evidence, entry: entry)
            }
            if existing != nil { Text("这一版已经在项目里，会直接引用。").font(.callout).foregroundStyle(Theme.muted) }
            else {
                if entry.project.availableMaterials.contains(where: { $0.resource == material.resource }) {
                    Text("项目里有这份资料较早的版本。这次会作为另一份材料放入，原来的引用不变。").font(.callout).foregroundStyle(Theme.gold)
                }
                permissions
            }
        } else if error.isEmpty && !sources.isEmpty { ProgressView("正在读取正文…").controlSize(.small) }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("第一次放入时，会在项目里保存一份当前版本的正文。以后原文改动或删除，引用仍显示这一版。").font(.callout)
            Text(audience + "私人批注和阅读记录不会带入。").font(.caption).foregroundStyle(entry?.remote == nil ? Theme.muted : Theme.gold)
            InvestmentPermissions(model: $model, export: $export)
            if let entry { InvestmentAudience(entry: entry, viewers: $viewers) }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
    }

    private struct Passage: Identifiable {
        let id: Int
        let text: String
        let position: InvestmentValue
    }

    @ViewBuilder private func passage(_ material: InvestmentStore.NewMaterial) -> some View {
        if let position, let quote = material.text.quote(position) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("引用　" + InvestmentLabel.position(position)).font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button("换一段") { self.position = nil }.buttonStyle(.link).foregroundStyle(Theme.accent)
                }
                if !capture.quote.isEmpty, position["start"] == nil, InvestmentPassage.plain(quote) != InvestmentPassage.plain(capture.quote) {
                    Text(position["page"] == nil ? "选中的文字不能精确定位，这里引用的是整段。" : "PDF 按整页引用。").font(.caption).foregroundStyle(Theme.gold)
                }
                Text(InvestmentPassage.shown(quote)).lineLimit(8).lineSpacing(3).textSelection(.enabled)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text(capture.quote.isEmpty ? "选择要引用的段落" : "没有找到与选中文字完全对应的唯一段落，请确认是哪一段").font(.system(size: 12, weight: .medium))
                TextField("输入段落里的文字查找", text: $search).textFieldStyle(.roundedBorder)
                let wanted = InvestmentPassage.plain(search)
                let matches = passages(material).filter { wanted.isEmpty || InvestmentPassage.plain($0.text).localizedCaseInsensitiveContains(wanted) }
                ForEach(matches.prefix(8)) { item in
                    Button { position = item.position } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text(InvestmentLabel.position(item.position)).font(.caption).foregroundStyle(Theme.muted).frame(width: 82, alignment: .leading)
                            Text(InvestmentPassage.shown(item.text)).lineLimit(2).multilineTextAlignment(.leading)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if matches.count > 8 { Text("另有 \(matches.count - 8) 段，请输入文字缩小范围。").font(.caption).foregroundStyle(Theme.muted) }
                if matches.isEmpty { Text("没有包含这些文字的段落。").foregroundStyle(Theme.muted) }
            }
        }
    }

    private func passages(_ material: InvestmentStore.NewMaterial) -> [Passage] {
        if material.kind == "pdf" {
            return material.text.pages.enumerated().filter { SparkText.hasVisibleText($0.element) }
                .map { .init(id: $0.offset, text: $0.element, position: ["page": .int($0.offset + 1)]) }
        }
        return material.text.paragraphs("body").enumerated().map {
            .init(id: $0.offset, text: $0.element, position: ["section": "body", "paragraph": .int($0.offset)])
        }
    }

    // MARK: Purpose

    @ViewBuilder private func targetFields(_ entry: InvestmentStore.Entry) -> some View {
        let records = entry.project
        switch purpose {
        case .supports, .opposes: choose("判断", records.current("thesis"), records, missing: "项目里还没有判断。可以现在新增，也可以选择「仅作背景」。")
            if records.current("thesis").isEmpty { Button("新增判断…") { adding = .init(type: "thesis") } }
        case .condition: choose("条件", records.current("condition").filter { $0.text("kind") != "metric" }, records, missing: "项目里没有计数条件或人工条件。")
        case .promise:
            choose("管理层承诺", records.current("promise"), records, missing: "项目里还没有记录管理层承诺。")
            if records.current("promise").isEmpty { Button("记录承诺…") { adding = .init(type: "promise") } }
        case .task:
            choose("待办", records.current("task").filter { $0.text("state") == "open" }, records, missing: "没有未关闭的待办。")
            InvestmentLabelled("关闭说明") {
                TextField("关闭说明", text: $closing, prompt: Text("")).textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel("关闭说明")
            }
        case .figure:
            let figures = records.current("observation")
            if !figures.isEmpty {
                InvestmentLabelled("数值") {
                    Picker("数值", selection: $target) {
                        Text("录入新的数值").tag("")
                        ForEach(figures) { item in
                            Text("佐证已有的：" + records.label(item) + "　" + InvestmentLabel.figure(item, metric: records.record("metric", item.text("metric")))).tag(item.id)
                        }
                    }.secondaryPicker().labelsHidden()
                }
            }
            if target.isEmpty {
                let metrics = records.current("metric")
                if !metrics.isEmpty { Toggle("新建一个指标", isOn: $newMetric) }
                if newMetric || metrics.isEmpty {
                    InvestmentFields(type: "metric", fields: InvestmentField.all("metric", editing: false).filter { $0.key != "note" }, draft: $metric, entry: entry)
                }
                InvestmentFields(type: "observation", fields: InvestmentField.all("observation", editing: false).filter {
                    $0.key != "note" && !($0.key == "metric" && (newMetric || metrics.isEmpty))
                }, draft: $figure, entry: entry)
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private func choose(_ label: String, _ items: [InvestmentRecord], _ project: InvestmentProject, missing: String) -> some View {
        if items.isEmpty { Text(missing).foregroundStyle(Theme.gold) }
        else {
            InvestmentLabelled(label) {
                Picker(label, selection: $target) {
                    Text("请选择").tag("")
                    ForEach(items) { Text(project.label($0)).tag($0.id) }
                }.secondaryPicker().labelsHidden()
            }
        }
    }

    @ViewBuilder private func reportFields(_ entry: InvestmentStore.Entry) -> some View {
        let materials = entry.project.availableMaterials
        Text("报告会冻结一份放进项目。以后撤回它引用的材料，项目里的这份报告也会锁定。").foregroundStyle(Theme.muted)
        if !materials.isEmpty {
            Text("它引用了哪些项目材料").font(.system(size: 12, weight: .medium))
            ForEach(materials) { item in
                Toggle(item.title, isOn: Binding(get: { cited.contains(item.id) }, set: { if $0 { cited.insert(item.id) } else { cited.remove(item.id) } }))
            }
        }
    }

    // MARK: Freezing and saving

    private func freeze() async {
        material = nil
        position = nil
        guard let source, let article, let library = workspace.local else { return }
        error = ""
        do {
            let value = try await source.freeze(article, in: library)
            guard !Task.isCancelled else { return }
            material = value
            evidence = evidence.setting("published", value.published.isEmpty ? nil : .text(value.published))
            guard !capture.quote.isEmpty else { return }
            if value.kind == "pdf" {
                let wanted = InvestmentPassage.plain(capture.quote)
                let pages = value.text.pages.indices.filter { InvestmentPassage.plain(value.text.pages[$0]).contains(wanted) }
                if pages.count == 1 { position = ["page": .int(pages[0] + 1)] }
            } else {
                position = InvestmentPassage.locate(capture.quote, before: capture.before, after: capture.after, in: value.text)
            }
            search = position == nil ? String(capture.quote.prefix(12)) : ""
            if purpose == .report { cited = links(in: value, from: article) }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    /// Project materials the report links to. Only exact paths count.
    private func links(in report: InvestmentStore.NewMaterial, from article: Article) -> Set<String> {
        let targets = Set(report.text.body.matches(of: /\]\((?:<([^>]+)>|([^)\s]+))\)/).compactMap { match in
            (match.output.1 ?? match.output.2).flatMap { LibraryAsset.resolve(String($0), from: report.resource) }
        })
        return Set(entry?.project.availableMaterials.filter { targets.contains($0.resource) }.map(\.id) ?? [])
    }

    private func changes(_ material: String) -> [InvestmentChange] {
        if purpose == .context { return [] }
        if purpose == .report {
            return [.init("report", InvestmentStore.newID("r"), [
                "title": .text(String((article?.title ?? "报告").prefix(200))), "path": .text(self.material?.resource ?? ""), "material": .text(material),
                "materials": .list(cited.sorted().map { .text($0) }),
                "asOf": .text(InvestmentClock.day(InvestmentStore.today, in: entry?.project.info.zone ?? .current))
            ])]
        }
        var result: [InvestmentChange] = []
        var type = "thesis", id = target
        switch purpose {
        case .condition: type = "condition"
        case .promise: type = "promise"
        case .task:
            type = "task"
            if let task = entry?.project.record("task", target) {
                result.append(.init("task", task.id, base: task.rev, task.data?.setting("state", "closed").setting("closing", .text(closing))))
            }
        case .figure:
            type = "observation"
            guard target.isEmpty else { break }
            id = InvestmentStore.newID("o")
            var value = figure
            if newMetric || entry?.project.current("metric").isEmpty != false {
                let key = InvestmentStore.newID("i")
                // The subject may have been chosen while another project was selected.
                let known = entry?.outlook == true && entry?.project.subjects.contains { $0.id == metric.text("subject") } == true
                result.append(.init("metric", key, (known ? metric : metric.setting("subject", nil)).tidied))
                value = value.setting("metric", .text(key))
            }
            result.append(.init("observation", id, value.tidied))
        default: break
        }
        let key = InvestmentStore.newID("e")
        let evidence = entry?.outlook == true ? evidence : evidence.setting("informant", nil)
        result.append(.init("evidence", key, evidence.setting("material", .text(material)).setting("position", position).tidied))
        result.append(.init("link", InvestmentStore.newID("l"), [
            "evidence": .text(key), "target": ["type": .text(type), "id": .text(id)], "relation": purpose == .opposes ? "opposes" : "supports"
        ]))
        return result
    }

    private func save() {
        guard let entry else { return }
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do {
                if article != nil, var material {
                    material.model = model
                    material.export = export
                    material.viewers = viewers
                    let id = existing?.id ?? InvestmentStore.newID("m")
                    try await store.write(entry.id, changes(id), material: material, materialID: id)
                } else if let library = workspace.local {
                    for item in capture.articles {
                        guard let source = InvestmentSource.all(item).first(where: { !$0.pdf }) else { continue }
                        var value = try await source.freeze(item, in: library)
                        value.model = model
                        value.export = export
                        value.viewers = viewers
                        try await store.write(entry.id, [], material: value)
                    }
                }
                store.lastUsed = entry.id
                let waiting = !store.drafts(entry.id).isEmpty
                store.notice = .init(project: entry.id, text: waiting ? "暂时连不上服务，已在「\(entry.project.info.name)」里留作草稿" : "已加入「\(entry.project.info.name)」")
                dismiss()
            } catch { self.error = InvestmentMessage.text(error, store.entry(entry.id)?.project) }
        }
    }
}

/// Stays above the text the person was reading, so adding evidence never moves them.
struct InvestmentNoticeBar: View {
    let workspace: Workspace
    var body: some View {
        if let notice = workspace.research.notice {
            HStack {
                Text(notice.text)
                Button("查看") {
                    workspace.research.notice = nil
                    workspace.open(project: notice.project)
                }.buttonStyle(.link).foregroundStyle(Theme.accent)
                Spacer()
                Button("关闭提示", systemImage: "xmark") { workspace.research.notice = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
            }
            .font(.callout).padding(.horizontal, 22).padding(.vertical, 8).background(Theme.soft)
            .task(id: notice) {
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled, workspace.research.notice == notice { workspace.research.notice = nil }
            }
        }
    }
}

struct InvestmentToday: View {
    let workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        let rows = workspace.research.active.compactMap { entry -> (entry: InvestmentStore.Entry, review: InvestmentReview, gaps: [InvestmentTracking])? in
            let day = InvestmentClock.day(InvestmentStore.today, in: entry.project.info.zone)
            let review = entry.project.review(on: day, viewer: entry.me)
            let gaps = workspace.research.tracking(entry).filter { !$0.gap.isEmpty }
            return review.isEmpty && gaps.isEmpty ? nil : (entry, review, gaps)
        }.sorted { rank($0.review, $0.gaps) < rank($1.review, $1.gaps) }
        if rows.isEmpty { Color.clear.frame(height: 0).task { await workspace.research.reloadIfOld() } } else {
            VStack(alignment: .leading, spacing: 0) {
                Text("研究复核").font(.system(size: 18, weight: .bold)).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                ForEach(rows, id: \.entry.id) { row in
                    Button { workspace.open(project: row.entry.id) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Circle().fill(row.review.signals.isEmpty ? Theme.rule : prefs.signal).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(row.entry.project.info.name).fontWeight(.semibold).lineLimit(1)
                            Text(summary(row.review, row.gaps, row.entry.project)).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }.padding(.vertical, 10).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("today.investment." + row.entry.id)
                    Theme.rule.frame(height: 1)
                }
            }.padding(.bottom, 26).task { await workspace.research.reloadIfOld() }
        }
    }

    private func rank(_ review: InvestmentReview, _ gaps: [InvestmentTracking]) -> Int {
        !review.signals.isEmpty ? 0 : !review.due.isEmpty ? 1 : !gaps.isEmpty ? 2 : 3
    }

    private func summary(_ review: InvestmentReview, _ gaps: [InvestmentTracking], _ project: InvestmentProject) -> String {
        var parts: [String] = []
        if let first = review.signals.first {
            parts.append(InvestmentLabel.value("result", first.text("result")) + "：" + project.label(first))
            if review.signals.count > 1 { parts.append("另有 \(review.signals.count - 1) 条提醒") }
        }
        if !review.due.isEmpty { parts.append(review.due.count == 1 ? (project.isReady(review.due[0]) ? "条件已满足：" : "到期：") + project.label(review.due[0].record) : "\(review.due.count) 项到期") }
        if let gap = gaps.first { parts.append(gap.name + gap.gapText) }
        if !review.updates.isEmpty { parts.append("来源有 \(review.updates.count) 条新内容") }
        return parts.joined(separator: "　·　")
    }
}

/// Hidden while there are no projects, so a library without research looks as it did before.
struct InvestmentSidebar<Heading: View, Row: View>: View {
    let workspace: Workspace
    @ViewBuilder let heading: () -> Heading
    @ViewBuilder let row: (InvestmentStore.Entry) -> Row

    var body: some View {
        let store = workspace.research
        if store.available || !store.entries.isEmpty || !store.unreadable.isEmpty {
            heading()
            ForEach(store.active) { row($0) }
            if !store.archived.isEmpty {
                DisclosureGroup("已归档 \(store.archived.count)") { ForEach(store.archived) { row($0) } }
                    .font(.system(size: 12)).foregroundStyle(Theme.muted).padding(.horizontal, 10).padding(.vertical, 6)
            }
            ForEach(store.unreadable.sorted { $0.key < $1.key }, id: \.key) { name, reason in
                Text(name + " 无法读取").font(.system(size: 12)).foregroundStyle(Theme.gold).lineLimit(1)
                    .padding(.horizontal, 10).padding(.vertical, 6).help(reason)
            }
        }
    }
}
