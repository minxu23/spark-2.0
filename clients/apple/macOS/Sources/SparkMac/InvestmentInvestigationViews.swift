import SparkCore
import SwiftUI

struct InvestmentInvestigations: View {
    let context: InvestmentContext
    var body: some View {
        let items = context.project.current("investigation").reversed()
        if context.editable && context.workspace.jobs != nil || !items.isEmpty {
            InvestmentHeading("调查") {
                if context.editable, context.workspace.jobs != nil { Button("新建调查…") { context.present(.plan(nil)) } }
            }
            if items.isEmpty { Text("模型先列出计划，你改好并批准后才开始。它只读计划里的材料，每条事实都要对上原文。").foregroundStyle(Theme.muted) }
            ForEach(Array(items)) { InvestmentInvestigationRow(context: context, item: $0); Theme.rule.frame(height: 1) }
        }
    }
}

private struct InvestmentInvestigationRow: View {
    let context: InvestmentContext
    let item: InvestmentRecord
    @State private var expanded = true
    @State private var stopping = false

    var body: some View {
        let project = context.project, state = item.text("state"), steps = item.data?["steps"]?.array ?? []
        let done = steps.filter { ["done", "skipped"].contains($0.text("state")) }.count
        let running = context.store.isInvestigating(context.entry.id, item.id)
        let findings = project.current("finding").filter { $0.text("investigation") == item.id }
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.text("question")).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                InvestmentChip(text: InvestmentLabel.value("investigation", state), strong: state == "paused")
                Spacer()
                controls(state, running)
                InvestmentRecordMenu(context: context, record: item)
            }
            Text(["第 \(min(done + (state == "running" ? 1 : 0), steps.count)) / \(steps.count) 步", "第 \(item.data?["round"]?.integer ?? 1) 轮，最多 \(item.data?["limits"]?["rounds"]?.integer ?? 1) 轮",
                  "用时 \((item.data?["elapsed"]?.integer ?? 0) / 60) 分钟，最多 \(item.data?["limits"]?["minutes"]?.integer ?? 0) 分钟",
                  "费用 $\(item.text("cost"))，最多 $\(item.data?["limits"]?.text("cost") ?? "0")", item.text("model")].joined(separator: "　·　"))
                .font(.caption).foregroundStyle(Theme.muted)
            if let reason = item.data?["reason"]?.string { Text((state == "stopped" ? "已停止：" : "已暂停：") + reason).foregroundStyle(Theme.gold).textSelection(.enabled) }
            if state == "stopped", !running, steps.contains(where: { $0["reserve"] != nil }) { Text("停止时有一次回答还没有回来，费用里没有算上它。").foregroundStyle(Theme.gold) }
            if context.store.runsElsewhere(item) { Text("正在另一台 Mac 上运行。结果存好后会显示在这里。").foregroundStyle(Theme.muted) }
            else if state == "running", !running {
                Text("这台 Mac 没有在运行它。如果上次没有正常退出，可以从停下的地方继续，已完成的步骤不会重做。").foregroundStyle(Theme.gold)
            }
            DisclosureGroup("步骤", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("\(index + 1). " + step.text("question")).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Text(InvestmentLabel.value("step", step.text("state"))).foregroundStyle(step.text("state") == "failed" ? Theme.gold : Theme.muted)
                            }
                            Text((step["round"]?.integer ?? 1 > 1 ? "追问　" : "") + InvestmentPlanSheet.source(step, project)).font(.caption).foregroundStyle(Theme.muted)
                            if let note = step["note"]?.string { Text(note).font(.caption).foregroundStyle(Theme.gold).textSelection(.enabled) }
                        }
                    }
                }.padding(.top, 6).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(["fact", "counter", "inference", "unknown", "next"], id: \.self) { kind in
                let group = findings.filter { $0.text("kind") == kind }
                if !group.isEmpty {
                    Text(InvestmentLabel.value("finding", kind)).font(.system(size: 13, weight: .semibold)).padding(.top, 4)
                    ForEach(group) { finding($0, kind) }
                }
            }
            if state == "completed", !findings.isEmpty {
                Text("以上内容由模型整理，引文和数字已和材料逐字核对，推断没有核实。采用后才成为正式记录。").font(.caption).foregroundStyle(Theme.muted)
            }
        }.padding(.vertical, 12)
    }

    @ViewBuilder private func controls(_ state: String, _ running: Bool) -> some View {
        if running { Button("暂停") { context.store.pause(context.entry.id, item.id) } }
        else if context.editable, context.workspace.jobs != nil {
            if state == "draft" { Button("编辑并批准…") { context.present(.plan(item)) } }
            if ["approved", "paused", "running"].contains(state), !context.store.runsElsewhere(item) {
                Button(state == "approved" ? "开始" : "继续") {
                    context.store.start(context.entry.id, item.id, current: { context.workspace.jobs?.target(.report) })
                }
            }
            if ["approved", "paused", "running"].contains(state) {
                Button("停止…") { stopping = true }
                    .confirmationDialog("停止这次调查？", isPresented: $stopping) {
                        Button("停止", role: .destructive) {
                            context.run {
                                try await context.store.write(context.entry.id, [.init("investigation", item.id, base: item.rev, item.data?.setting("state", "stopped").setting("reason", nil))])
                            }
                        }
                    } message: { Text("停止后不能继续，没有完成的步骤不再运行。已有的结果会保留。") }
            }
        }
    }

    @ViewBuilder private func finding(_ finding: InvestmentRecord, _ kind: String) -> some View {
        let project = context.project, shown = project.isShown(finding), material = finding.data?["material"]?.string.flatMap { project.materials[$0] }
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(shown ? finding.text("text") : context.project.gone).foregroundStyle(shown ? Theme.ink : Theme.muted)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer()
                if finding.data?["used"]?.flag == true { Text("已采用").font(.caption).foregroundStyle(Theme.muted) }
                else if context.editable, shown { adopt(finding, kind) }
            }
            if shown, let material {
                if let quote = context.store.quote(context.entry.id, finding) {
                    Button { context.present(.quote(finding)) } label: { Text("「" + InvestmentPassage.shown(quote) + "」").lineLimit(3).multilineTextAlignment(.leading) }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).help("查看放入时的原文")
                }
                Text([material.title, InvestmentLabel.position(finding.data?["position"]), material.kind == "manual" ? "尚未核对原文" : nil].compactMap { $0 }.joined(separator: "　·　"))
                    .font(.caption).foregroundStyle(Theme.muted)
            }
        }.padding(.vertical, 5).padding(.leading, 12).overlay(alignment: .leading) { Theme.rule.frame(width: 2) }
    }

    /// Nothing the model wrote becomes a record by itself. The form opens with the text filled in.
    private func adopt(_ finding: InvestmentRecord, _ kind: String) -> some View {
        let used: @MainActor (String) -> [InvestmentChange] = { _ in [.init("finding", finding.id, base: finding.rev, finding.data?.setting("used", true))] }
        return HStack {
            switch kind {
            case "fact", "counter":
                Button("存为证据…") {
                    context.present(.form(.init(type: "evidence", preset: ["material": .text(finding.text("material")), "position": finding.data?["position"] ?? .null,
                                                                          "note": .text(finding.text("text"))], title: "存为证据", also: used)))
                }
            case "inference":
                Button("写成判断…") { context.present(.form(.init(type: "thesis", preset: ["statement": .text(finding.text("text"))], title: "写成判断", also: used))) }
            default:
                Button("加入待办…") { context.present(.form(.init(type: "task", preset: ["question": .text(finding.text("text"))], title: "加入待办", also: used))) }
            }
        }
    }
}

/// Writes the plan, with or without the model, and approves it.
struct InvestmentPlanSheet: View {
    private struct Step: Identifiable, Equatable {
        let id = UUID()
        var question = ""
        var kind = "materials"
        var materials: Set<String> = []
        var query = ""
    }

    let workspace: Workspace
    let project: String
    let record: InvestmentRecord?
    @State private var question = ""
    @State private var offered: Set<String> = []
    @State private var steps: [Step] = []
    @State private var rounds = 2
    @State private var minutes = 20
    @State private var cost = "0.5"
    @State private var error = ""
    @State private var work: Task<Void, Never>?
    @State private var started = false
    @State private var key = InvestmentStore.newID("i")
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs
    private var store: InvestmentStore { workspace.research }

    static func source(_ step: InvestmentValue, _ project: InvestmentProject) -> String {
        guard let query = step["query"]?.string else {
            return "材料：" + step.strings("materials").map { project.materials[$0]?.title ?? "材料" }.joined(separator: "、")
        }
        if let form = query.split(separator: "#").dropFirst().first { return "SEC 最近一份 " + form }
        let tag = query.split(separator: "/").suffix(2).joined(separator: "/").replacingOccurrences(of: ".json", with: "")
        return "SEC 数值：" + (InvestmentFilings.concepts.first { $0.tags.contains(tag) }?.name ?? tag) + "（" + tag + "）"
    }

    var body: some View {
        if let entry = store.entry(project), let target = workspace.jobs?.target(.report) {
            let materials = entry.project.availableMaterials.filter { store.refused(entry.project, [$0.id], by: target).isEmpty && entry.project.isReadable($0.id) }
            let closed = entry.project.availableMaterials.count - materials.count
            let sources = InvestmentInvestigation.sources(entry.project)
            let external = steps.contains { $0.kind != "materials" }
            InvestmentFrame(record == nil ? "新建调查" : "编辑调查计划", width: 720, error: error) {
                InvestmentLabelled("要调查的问题") {
                    TextEditor(text: $question).font(.system(size: 13)).scrollContentBackground(.hidden).frame(minHeight: 48, maxHeight: 90).padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("要调查的问题")
                }
                Text("使用的模型　" + target.description).fontWeight(.medium)
                if target.model.isEmpty { Text("还没有设置模型。请到「我的」的「助手与模型」里，为「深度研究与报告」选择模型。").foregroundStyle(Theme.gold) }
                if closed > 0 { Text("有 \(closed) 份材料不允许交给这个模型，没有列出。").font(.caption).foregroundStyle(Theme.muted) }
                if sources.isEmpty {
                    Text(entry.project.info.data["external"]?.flag == true ? "项目还没有对应的 SEC 公司，所以只能用项目里的材料。可以先在「指标」里从 SEC 导入一次。"
                         : "只使用项目里的材料。要让调查读取 SEC 的公开数据，请在项目信息里允许外部查询。").font(.caption).foregroundStyle(Theme.muted)
                }
                drafting(entry, materials, target)
                Theme.rule.frame(height: 1)
                HStack {
                    Text("步骤").font(.headline)
                    Spacer()
                    Button("添加一步") { steps.append(Step()) }.disabled(steps.count >= 12)
                }
                if steps.isEmpty { Text("还没有步骤。可以让模型起草，也可以自己添加。").foregroundStyle(Theme.muted) }
                ForEach($steps) { $step in editor($step, materials, sources, target) }
                if !steps.isEmpty {
                    Text("每一步会把问题和这些材料里最相关的段落发给模型。" + total(target)).font(.caption).foregroundStyle(Theme.muted)
                }
                Theme.rule.frame(height: 1)
                Text("上限").font(.headline)
                HStack(spacing: 18) {
                    Stepper("最多 \(rounds) 轮", value: $rounds, in: 1...3).fixedSize()
                    Stepper("最多 \(minutes) 分钟", value: $minutes, in: 5...240, step: 5).fixedSize()
                    HStack {
                        Text("最多 $")
                        TextField("费用上限（美元）", text: $cost, prompt: Text("0.5")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 70)
                    }
                }
                Text("第一轮之后，模型可以对已批准的材料追问，追问的步骤会显示出来。到达时间或费用上限就停止，并列出没有完成的问题。每步发送前按最高费用核对，本月总预算仍然有效。")
                    .font(.caption).foregroundStyle(Theme.muted)
                if external {
                    Text("外部查询只发往 SEC，内容是下面这些公开地址和你的联系邮箱，不含项目内容：").font(.callout)
                    ForEach(steps.filter { $0.kind != "materials" && !$0.query.isEmpty }) { step in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(step.query.prefix { $0 != "#" }))
                            if step.kind == "filing", let cik = entry.project.cik, let form = step.query.split(separator: "#").last {
                                Text(verbatim: "https://www.sec.gov/Archives/edgar/data/\(Int(cik) ?? 0)/… （上面列出的最近一份 \(form) 原文）")
                            }
                        }.font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                    if store.contact.isEmpty { Text("还没有填写联系邮箱。请先在「指标」里打开「从 SEC 导入…」填写。").foregroundStyle(Theme.gold) }
                }
            } actions: {
                Button("保存草稿") { save(entry, target, approve: false) }.disabled(work != nil || !SparkText.hasVisibleText(question))
                Button("批准并开始") { save(entry, target, approve: true) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                    .disabled(work != nil || !SparkText.hasVisibleText(question) || steps.isEmpty || target.model.isEmpty || external && store.contact.isEmpty)
            }
            .interactiveDismissDisabled()
            .onAppear { begin(materials) }
            .onDisappear { work?.cancel() }
        } else { InvestmentFrame("调查") { Text("请先打开资料库，并在「我的」里配置模型。") } }
    }

    @ViewBuilder private func drafting(_ entry: InvestmentStore.Entry, _ materials: [InvestmentMaterial], _ target: ModelConnection) -> some View {
        let chosen = materials.map(\.id).filter(offered.contains)
        DisclosureGroup("让模型起草步骤") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(materials) { item in
                    Toggle(item.title, isOn: Binding(get: { offered.contains(item.id) }, set: { if $0 { offered.insert(item.id) } else { offered.remove(item.id) } })).toggleStyle(.checkbox)
                }
                if let context = store.planContext(project, question, materials: chosen, target: target) {
                    Text("只发送问题、勾选材料的标题和可用的数据名称，不发送正文。" + InvestmentSuggest.estimate(target, bytes: (InvestmentInvestigation.planning + context).utf8.count))
                        .font(.caption).foregroundStyle(Theme.muted)
                    DisclosureGroup("查看将要发送的全部内容") {
                        ScrollView {
                            Text(InvestmentInvestigation.planning + "\n\n" + context).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: 150).padding(8).background(Theme.soft, in: .rect(cornerRadius: 6))
                    }
                }
                HStack {
                    Button(target.provider == .local ? "起草" : "确认并发送") {
                        error = ""
                        work = Task {
                            defer { work = nil }
                            do {
                                steps = try await store.draftPlan(project, question, materials: chosen, target: target).map(Self.step)
                            } catch is CancellationError {} catch { self.error = InvestmentMessage.text(error, entry.project) }
                        }
                    }.disabled(work != nil || !SparkText.hasVisibleText(question) || target.model.isEmpty)
                    if work != nil { ProgressView("正在等待模型回答…").controlSize(.small) }
                    if !steps.isEmpty { Text("会替换下面已有的步骤。").font(.caption).foregroundStyle(Theme.muted) }
                }
            }.padding(.top, 8)
        }
    }

    private func editor(_ step: Binding<Step>, _ materials: [InvestmentMaterial], _ sources: [InvestmentInvestigation.Source], _ target: ModelConnection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("类型", selection: step.kind) {
                    Text("读项目里的材料").tag("materials")
                    if !sources.isEmpty {
                        Text("读 SEC 财报数值").tag("facts")
                        Text("读 SEC 申报原文").tag("filing")
                    }
                }.secondaryPicker().labelsHidden().fixedSize()
                if step.wrappedValue.kind != "materials" {
                    Picker("数据", selection: step.query) {
                        Text("请选择").tag("")
                        ForEach(sources.filter { $0.kind == step.wrappedValue.kind }, id: \.query) { Text($0.name).tag($0.query) }
                    }.secondaryPicker().labelsHidden()
                }
                Spacer()
                Button("去掉") { steps.removeAll { $0.id == step.wrappedValue.id } }.buttonStyle(.link).foregroundStyle(Theme.accent)
            }
            TextField("这一步的问题", text: step.question, prompt: Text(step.wrappedValue.kind == "filing" ? "问题，末尾用括号附上英文检索词，例如（gross margin, pricing）" : "这一步要回答什么"), axis: .vertical)
                .textFieldStyle(.roundedBorder).labelsHidden()
            if step.wrappedValue.kind == "materials" {
                if materials.isEmpty { Text("项目里还没有可以使用的材料。").foregroundStyle(Theme.gold) }
                ForEach(materials) { item in
                    Toggle(item.title, isOn: Binding(get: { step.wrappedValue.materials.contains(item.id) }, set: {
                        if $0 { step.wrappedValue.materials.insert(item.id) } else { step.wrappedValue.materials.remove(item.id) }
                    })).toggleStyle(.checkbox).font(.callout)
                }
            }
            if let size = size(step.wrappedValue) {
                Text("最多发送约 \(size.letters) 字。" + InvestmentSuggest.estimate(target, bytes: size.bytes) + "。").font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(12).background(Theme.soft, in: .rect(cornerRadius: 8))
        .onChange(of: step.wrappedValue.kind) { step.wrappedValue.query = "" }
    }

    /// The most one step can send. A material that has not been read yet counts in full.
    private func size(_ step: Step) -> (letters: Int, bytes: Int)? {
        guard let entry = store.entry(project), step.kind == "materials" ? !step.materials.isEmpty : !step.query.isEmpty else { return nil }
        let fixed = (InvestmentInvestigation.instruction + question + step.question).utf8.count
        // Filings are in English, where a letter is one byte.
        guard step.kind == "materials" else {
            let letters = step.kind == "filing" ? InvestmentInvestigation.room : 3000
            return (letters, letters + fixed)
        }
        let share = InvestmentInvestigation.room / step.materials.count
        return step.materials.reduce((0, fixed)) { sum, id in
            guard let part = entry.project.materials[id].flatMap({ store.text(project, $0) })?.body.prefix(share) else { return (sum.0 + share, sum.1 + share * 3) }
            return (sum.0 + part.count, sum.1 + part.utf8.count + 200)
        }
    }

    private func total(_ target: ModelConnection) -> String {
        guard target.provider != .local else { return "使用本机模型，不产生费用。" }
        let amounts = steps.compactMap(size).map { InvestmentSuggest.worst(target, bytes: $0.bytes) }
        guard !amounts.isEmpty, !amounts.contains(where: { $0 == nil }) else { return "" }
        return "这些步骤合计最多约 " + InvestmentSuggest.money(amounts.compactMap { $0 }.reduce(0, +)) + "，追问另计，都不超过下面的上限。"
    }

    private static func step(_ value: InvestmentValue) -> Step {
        Step(question: value.text("question"), kind: value.text("kind"), materials: Set(value.strings("materials")), query: value.text("query"))
    }

    private func begin(_ materials: [InvestmentMaterial]) {
        guard !started else { return }
        started = true
        offered = Set(materials.prefix(12).map(\.id))
        guard let data = record?.data else { return }
        question = data.text("question")
        steps = (data["steps"]?.array ?? []).map(Self.step)
        rounds = data["limits"]?["rounds"]?.integer ?? rounds
        minutes = data["limits"]?["minutes"]?.integer ?? minutes
        cost = data["limits"]?.text("cost") ?? cost
    }

    private func save(_ entry: InvestmentStore.Entry, _ target: ModelConnection, approve: Bool) {
        let subject = entry.project.info.data["subjects"]?.array.first?.text("name") ?? ""
        let list = steps.enumerated().map { index, step in
            InvestmentValue.object(["key": .text("s\(index + 1)"), "question": .text(step.question), "kind": .text(step.kind), "round": 1, "state": "pending",
                                    "materials": .list(step.kind == "materials" ? step.materials.sorted().map { .text($0) } : []),
                                    "query": .text(step.kind == "materials" ? "" : step.query)]).tidied
        }
        // An empty list stays, because a draft may have no steps yet.
        let data = InvestmentValue.object([
            "question": .text(question), "state": "draft", "limits": ["rounds": .int(rounds), "minutes": .int(minutes), "cost": .text(cost)],
            "model": .text(target.model.isEmpty ? "未设置" : String(target.description.prefix(200))), "entity": .text(subject), "round": 1, "elapsed": 0, "cost": "0"
        ]).tidied.setting("steps", .list(list))
        error = ""
        work = Task {
            defer { work = nil }
            do {
                let id = record?.id ?? key
                try await store.write(project, [.init("investigation", id, base: store.entry(project)?.project.versions("investigation", id).last?.rev ?? 0, data)])
                if approve {
                    guard let saved = store.entry(project)?.project.record("investigation", id), saved.data == data else {
                        throw LibraryWriter.Failure("暂时连不上服务，计划存成了草稿，还没有开始。")
                    }
                    let base = saved.rev
                    try await store.write(project, [.init("investigation", id, base: base, data.setting("state", "approved"))])
                    store.start(project, id, current: { workspace.jobs?.target(.report) })
                }
                dismiss()
            } catch { self.error = InvestmentMessage.text(error, store.entry(project)?.project) }
        }
    }
}
