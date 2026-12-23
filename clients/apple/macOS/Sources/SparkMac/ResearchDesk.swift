import SwiftUI

struct ResearchDesk: View {
    let workspace:Workspace
    @Bindable var jobs:LibraryJobs
    let name:String
    @Binding var page: String
    var relationIndex = ContentRelationIndex()
    private struct ScopePresentation: Identifiable {
        let id = UUID()
        let snapshot: ReviewScope.Confirmation
        let deepResearch: Bool
    }

    private struct ReportPresentation: Identifiable {
        let id = UUID()
        let snapshot: ReviewScope.Confirmation
        let target: Article?
        let draft: String
    }

    @State private var reportPresentation: ReportPresentation?
    @State private var scopePresentation: ScopePresentation?
    @State private var excluded = Set<String>()
    @State private var useCloud = false
    /// The last choice made by a button or the picker. Materials that keep the cloud away do not change it.
    @State private var wantsCloud = false
    @State private var includeHistory = false
    @State private var scopeError = ""
    private var current: ReviewTurn? { jobs.turns.first { $0.id == jobs.activeTurn } }
    private var reportUsesAnswer: Bool {
        let sources = Set(jobs.sources.map(\.id))
        let automatic = Set(current?.relationReasons?.keys.map { $0 } ?? [])
        return page == "问答" && !sources.isEmpty && (items.isEmpty ||
            (workspace.selection.isSubset(of: sources) && sources.subtracting(automatic).isSubset(of: workspace.selection)))
    }
    @State private var related=[PeriodicReview.Related]()
    @State private var organizing=false
    @State private var followUp=false
    private var review: ReviewRun { jobs.review }
    private var pending: Bool { review.pending }
    private var step: String { review.step }
    private var failure: String { review.failure }

    @Environment(ReaderPreferences.self) private var prefs
    @State private var settings = false
    @State private var history = false
    @FocusState private var composing: Bool
    private var items:[Article] { workspace.selectedMaterials }
    private var reports:[Article] { workspace.articles.filter{$0.kind=="报告"} }
    private var emptyQuestion:Bool { jobs.question.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var cannotAsk: Bool { cannotAsk(deepResearch: false) }

    private func cannotAsk(deepResearch: Bool) -> Bool {
        emptyQuestion || (targets(deepResearch: deepResearch).usesCloud && items.isEmpty)
    }

    private func targets(deepResearch: Bool) -> ReviewScope.Targets {
        .review(in: jobs, deepResearch: deepResearch)
    }

    private func startReview(deepResearch: Bool = false) {
        let route = targets(deepResearch: deepResearch)
        if !route.isConfigured { settings = true }
        else if route.usesCloud { showScope(deepResearch: deepResearch, asksCloud: true) }
        else { run(true, deepResearch: deepResearch) }
    }
    private var reviewContent: some View {
        VStack(alignment:.leading,spacing:16) {
            if page=="问答" {
                dialogue
                materials
                if jobs.answer.isEmpty { prompts }
            }
            else if page=="阅读摘录" { LocalReview(workspace:workspace) }
            else { reportList }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        // Only the scope sheet uses this. Without reading it here, the sheet opens with the value from before the button.
        let _ = useCloud
        GeometryReader { geo in
            let layout = ReviewLayout(width: geo.size.width)
            VStack(alignment:.leading,spacing:0) {
                HStack {
                    Text("复盘").font(.system(size:34,weight:.bold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { organizing=true } label:{Label("整理资料",systemImage:"tray.full")}.disabled(pending)
                    Button { makeReport() } label:{Label("整理成报告",systemImage:"doc.badge.plus")}
                        .padding(.leading,15).foregroundStyle(prefs.accent)
                        .disabled(pending)
                }.font(.system(size:14,weight:.medium)).buttonStyle(.plain).padding(.top,30).padding(.bottom,12)
                SectionTabs(categories:["问答","阅读摘录","复盘报告"],choice:$page)
                if pending && step == "生成报告草稿" {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(step)
                        Button("停止") { review.stop() }
                    }
                }
                if let draft = review.drafts.first, !pending {
                    HStack {
                        Text(review.drafts.count == 1 ? "报告草稿已生成。" : "已生成 \(review.drafts.count) 份报告草稿。")
                        Button("打开草稿") {
                            review.drafts.removeFirst()
                            openReport(draft.text, target: draft.target)
                        }.accessibilityIdentifier("review.report.ready")
                    }.font(.callout).padding(.top,10)
                }
                if let reportError = review.reportError {
                    Text(reportError).font(.callout).foregroundStyle(.red)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.top,10)
                        .accessibilityIdentifier("review.report.error")
                }
                Divider()
                ReviewColumns(compact: layout.isCompact) {
                    reviewContent
                } rail: {
                    ReviewSidebar(workspace: workspace, showNotes: { page = "阅读摘录" },
                                  showReports: { page = "复盘报告" }, showHistory: {
                                      page = "问答"
                                      history = true
                                  }, showOrganization: { organizing = true })
                }.id(page)
            }.padding(.horizontal,layout.margin).frame(maxWidth:1320).frame(maxWidth:.infinity)
        }
        .onAppear { review.visible = true }
        .onDisappear { review.visible = false }
        .onChange(of: page) { review.reportError = nil }
        .onChange(of: workspace.selection) { review.reportError = nil }
        .sheet(isPresented:$organizing){OrganizationSheet(ws:workspace,jobs:jobs)}
        .sheet(item:$scopePresentation) { presentation in
            scopeSheet(presentation)
        }
        .sheet(item: $reportPresentation) { presentation in
            reportSheet(presentation)
        }
    }
    @ViewBuilder private var dialogue:some View {
        HStack(spacing:9) {
            SparkMark().fill(prefs.signal).frame(width:22,height:22).accessibilityHidden(true)
            Text(name).font(.system(size:18,weight:.semibold)).foregroundStyle(prefs.accent).lineLimit(1)
            Spacer()
            if !jobs.answer.isEmpty {
                Button("新对话"){jobs.answer="";jobs.question="";jobs.sources=[];jobs.activeTurn=nil;followUp=false;composing=true}
                    .buttonStyle(.plain).foregroundStyle(prefs.accent).disabled(pending)
            }
            Button { history.toggle() } label: {Label("历史",systemImage:"clock.arrow.circlepath")}
                .buttonStyle(.plain).foregroundStyle(Theme.muted).disabled(jobs.turns.isEmpty || pending)
                .popover(isPresented:$history) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:14) {
                            Text("对话历史").font(.headline)
                            ForEach(jobs.turns){turn in
                                Button {
                                    jobs.activeTurn=turn.id
                                    jobs.answer=turn.text
                                    let index=Dictionary(uniqueKeysWithValues:workspace.articles.map{($0.id,$0)})
                                    jobs.sources=turn.sources.compactMap{index[$0]}
                                    jobs.question="";followUp=true;history=false
                                } label:{
                                    Text(turn.text.components(separatedBy:"\n").first ?? "").lineLimit(2).multilineTextAlignment(.leading)
                                }.buttonStyle(.plain)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(18)
                    }.frame(width:330,height:min(400,CGFloat(jobs.turns.count)*48+68))
                }
        }
        if !jobs.answer.isEmpty { answer }
        VStack(alignment:.leading,spacing:14) {
            TextField(items.isEmpty ? "从资料库中找一个问题的答案…" : "想从这 \(items.count) 篇资料中了解什么？",text:$jobs.question,axis:.vertical)
                .textFieldStyle(.plain).font(.system(size:17)).lineLimit(2...6).focused($composing)
                .frame(minHeight:44,alignment:.topLeading).disabled(pending)
            if !jobs.answer.isEmpty {
                Toggle("接续上次回答",isOn:$followUp).font(.callout).disabled(pending).help("只带入当前分支最近六轮的节选")
            }
            HStack(spacing:14) {
                Button { settings=true } label:{
                    HStack(spacing:5){
                        Image(systemName:"slider.horizontal.3")
                        Text(jobs.target(.answer).description).lineLimit(1).truncationMode(.middle)
                    }.foregroundStyle(Theme.muted)
                }.buttonStyle(.plain).disabled(pending).popover(isPresented:$settings) {
                    Form {ModelPanel(jobs:jobs)}.formStyle(.grouped).frame(width:520,height:570)
                }
                Text("已选 \(items.count) 篇").font(.caption).foregroundStyle(Theme.muted).fixedSize()
                Spacer(minLength:0)
                if pending {
                    ProgressView().controlSize(.small)
                    if step != "生成报告草稿" {
                        Button("停止"){review.stop()}
                    }
                } else {
                    Button("找资料"){run(false)}.buttonStyle(.plain).foregroundStyle(prefs.accent).disabled(emptyQuestion).fixedSize()
                    Button("深度研究") { startReview(deepResearch: true) }
                        .buttonStyle(.plain).foregroundStyle(prefs.accent).fixedSize()
                        .disabled(cannotAsk(deepResearch: true))
                    Button { startReview() } label:{
                        HStack(spacing:6){
                            Text(targets(deepResearch: false).usesCloud ? "云端提问" : "提问")
                            Image(systemName:"arrow.up")
                        }.font(.system(size:14,weight:.medium)).padding(.horizontal,14).frame(height:33)
                        .foregroundStyle(cannotAsk ? Theme.muted : Theme.onControl)
                        .background(cannotAsk ? Theme.paper : prefs.control, in: .rect(cornerRadius:8))
                    }.buttonStyle(.plain).fixedSize().disabled(cannotAsk)
                    .keyboardShortcut(.return,modifiers:.command)
                }
            }
        }.padding(16).background(Theme.paper,in:.rect(cornerRadius:14))
        .overlay { RoundedRectangle(cornerRadius:14).strokeBorder(composing ? prefs.signal.opacity(0.55):Theme.rule).allowsHitTesting(false) }
        if pending { Text(step).foregroundStyle(Theme.muted) }
        if !failure.isEmpty { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
        if items.isEmpty && (targets(deepResearch: false).usesCloud || targets(deepResearch: true).usesCloud) {
            Text("使用云端模型前，请先从书架选择资料。")
                .font(.callout).foregroundStyle(Theme.muted)
        }
    }

    private var prompts: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.bottom, 10)
            Text("从这里开始").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
            ForEach(["最近读过的资料有哪些共同主题？", "这些观点有哪些分歧，证据在哪里？", "哪些问题还需要进一步核实？"], id: \.self) { prompt in
                Button {
                    if AssistantBox.fillExample(prompt, in: $jobs.question) { composing = true }
                } label: {
                    HStack(spacing: 8) {
                        Text(prompt).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "arrow.up.left").foregroundStyle(Theme.muted)
                    }.padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(pending || !emptyQuestion)
            }
        }
    }
    private var answer: some View {
        let dialogue = current?.dialogue ?? (question: nil, answer: jobs.answer)
        return VStack(alignment:.leading, spacing:12) {
            if let question = dialogue.question {
                Text("你").font(.caption).foregroundStyle(Theme.muted)
                Text(question).textSelection(.enabled)
            }
            Label {
                Text(name).fontWeight(.semibold)
            } icon: {
                SparkMark().fill(prefs.signal).frame(width: 15, height: 15)
            }.foregroundStyle(prefs.accent).accessibilityAddTraits(.isHeader)
            Text(dialogue.answer).textSelection(.enabled).lineSpacing(5).font(.system(size:15))
            ReviewCitations(workspace: workspace, ids: current?.sources ?? jobs.sources.map(\.id), turn: current)
            Button("保存报告") { makeReport(usingAnswer: true) }
                .disabled(pending)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var materials:some View {
        VStack(alignment:.leading,spacing:14) {
            Divider()
            ReviewSelection(workspace: workspace, reviewScope: { showScope() }, scopeDisabled: pending)
            if items.isEmpty {
                if !workspace.recentlyRead.isEmpty {
                    Button("加入最近阅读的 \(min(7,workspace.recentlyRead.count)) 篇"){workspace.selection=Set(workspace.recentlyRead.prefix(7))}
                        .buttonStyle(.link)
                }
            }
            Toggle("本机检索和问答自动补充最多 2 篇关联资料", isOn: $jobs.discoversRelated)
                .font(.callout).disabled(pending)
            if !items.isEmpty {
                DisclosureGroup("相关资料") {
                    ForEach(related){ x in
                        HStack {
                            Button { workspace.open(x.item) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(x.item.kind + " · " + x.item.title)
                                    Text(x.reason).font(.caption).foregroundStyle(Theme.muted)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain).multilineTextAlignment(.leading).padding(.vertical, 6)
                            MaterialButton(workspace: workspace, article: x.item).disabled(pending)
                        }
                    }
                    if related.isEmpty {Text("暂无相关资料").font(.caption)}
                }.task(id: relationScope) {
                    related = []
                    let scope = relationScope
                    let seeds = items.filter { ReviewPermission.forArticle($0, localLibrary: true) != .readOnly }
                    guard let library = workspace.local, let focus = seeds.first,
                          let graph = try? await relationIndex.graph(for: library) else { return }
                    let suggestions = graph.suggestions(for: seeds, excluding: scope.hidden)
                    let excluded = scope.hidden.union(scope.selected).union(suggestions.map(\.id))
                    let others = workspace.articles.filter {
                        !excluded.contains($0.id) && ContentRelations.isReadable($0) &&
                            ReviewPermission.forArticle($0, localLibrary: true) != .readOnly
                    }
                    let fallback: [PeriodicReview.Related] = suggestions.count >= 5 ? [] : await PeriodicReview.related(focus, in: others)
                    guard !Task.isCancelled, scope == relationScope else { return }
                    related = suggestions + fallback.prefix(max(0, 5 - suggestions.count))
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private struct RelationScope: Equatable {
        let generation: UUID?
        let selected: Set<String>
        let hidden: Set<String>
    }

    private var relationScope: RelationScope {
        .init(generation: workspace.local?.generation, selected: workspace.selection,
              hidden: Set(jobs.organization.entries.compactMap { $0.value.folded ? $0.key : nil }))
    }

    private var reportList:some View {
        VStack(alignment:.leading,spacing:18) {
            Text("复盘报告").font(.title2.bold())
            if reports.isEmpty {Text("选好资料后，点右上角「整理成报告」创建第一份草稿。").foregroundStyle(Theme.muted)}
            ForEach(reports) { article in
                HStack {
                    ArticleRow(article:article){workspace.open(article)}
                    Button("追加选材…"){makeReport(target:article)}
                        .disabled(pending)
                }
            }
        }
    }
    private func makeReport(target:Article?=nil, usingAnswer: Bool? = nil) {
        guard let library = workspace.local else {
            review.reportError = "请打开本机资料库后重试。"
            return
        }
        let articles = workspace.articles
        let currentTarget = target.flatMap { target in articles.first { $0.id == target.id } }
        if target != nil {
            guard let currentTarget, currentTarget.kind == "报告", currentTarget.documents.count == 1,
                  ReviewPermission.forArticle(currentTarget, localLibrary: true) != .readOnly else {
                review.reportError = "这份报告无法追加选材。请重新打开一份可编辑的单文件报告。"
                return
            }
        }
        let fromAnswer = usingAnswer ?? (target == nil && reportUsesAnswer)
        let ids = (fromAnswer ? jobs.sources : items).map(\.id)
        do {
            let chosen = try Self.reportMaterials(ids: ids, in: articles, excluding: currentTarget?.id)
            let path = currentTarget?.documents.first?.path ?? LibraryWriter.path(library,kind:"报告",title:"复盘")
            review.reportError = nil
            let draft = ReviewReport.draft(chosen, workspace: workspace, turn: fromAnswer ? current : nil, path: path)
            let model = jobs.target(.report)
            if model.model.isEmpty {
                openReport(draft, target: currentTarget)
                return
            }
            let snapshot = reportSnapshot(ids: chosen.map(\.id), target: currentTarget)
            guard let snapshot else {
                review.reportError = "资料库或选材已变化，请重新生成报告。"
                return
            }
            guard snapshot.targets.isConfigured else {
                review.reportError = "请检查报告模型和服务地址。"
                return
            }
            guard !snapshot.targets.usesCloud || snapshot.canSend else {
                review.reportError = "云端报告需要 1 至 8 篇允许发送的资料，请调整选材后重试。"
                return
            }
            let presentation = ReportPresentation(snapshot: snapshot, target: currentTarget, draft: draft)
            if snapshot.targets.usesCloud { reportPresentation = presentation }
            else { generateReport(presentation) }
        } catch {
            review.reportError = fromAnswer
                ? "回答没有可用的报告选材。请重新提问，或从书架另选资料后点「整理成报告」。"
                : error.localizedDescription
        }
    }

    private func openReport(_ draft: String, target: Article?) {
        // The target may have changed while the draft was waiting.
        let target = target.flatMap { target in workspace.articles.first { $0.id == target.id } }
        jobs.reportTarget = target
        jobs.report = draft
        workspace.tools(target == nil ? "收录" : "编辑")
    }

    private func reportSnapshot(ids: [String], target: Article?, approved: Set<String>? = nil) -> ReviewScope.Confirmation? {
        guard let library = workspace.local,
              (try? LibraryLocation(library.location.folder)) == library.location,
              let chosen = try? Self.reportMaterials(ids: ids, in: workspace.articles, excluding: target?.id),
              chosen.map(\.id) == ids else { return nil }
        if let target {
            guard let current = workspace.articles.first(where: { $0.id == target.id }),
                  current.kind == "报告", current.documents.count == 1,
                  current.documents.first?.path == target.documents.first?.path,
                  ReviewPermission.forArticle(current, localLibrary: true) != .readOnly else { return nil }
        }
        return .init(generation: library.generation,
                     selection: ReviewScope.selection(workspace.selection, approved: approved, ids: Set(ids)),
                     materials: chosen.map { .init($0, localLibrary: true, excerpts: workspace.extracts($0)) },
                     targets: .init(planner: nil, response: jobs.target(.report)),
                     question: ReviewReport.modelPrompt, previous: nil, history: "", approvedIDs: Set(ids))
    }

    private func reportSheet(_ presentation: ReportPresentation) -> some View {
        let snapshot = presentation.snapshot
        return ServiceConfirmationSheet(
            title: "确认发送报告资料",
            fields: [
                .init(name: "报告模型", value: snapshot.targets.response.description),
                .init(name: "发送范围", value: snapshot.materials.map(\.title).joined(separator: "、"))
            ],
            note: "发送以上资料的标题、摘要、每篇最多 1,850 字正文和 600 字批注，调用一次，可能计费。对话和目标报告的原文保留在本机。",
            confirmTitle: "发送并生成草稿",
            cancel: { reportPresentation = nil },
            confirm: {
                guard reportPresentation?.id == presentation.id else { return }
                reportPresentation = nil
                generateReport(presentation)
            })
    }

    private func generateReport(_ presentation: ReportPresentation) {
        guard !pending else { return }
        let approval = presentation.snapshot
        let ids = approval.materials.map(\.id)
        review.start("生成报告草稿") {
            do {
                let current: @MainActor () -> ReviewScope.Confirmation? = {
                    reportSnapshot(ids: ids, target: presentation.target, approved: approval.selection)
                }
                let request: @MainActor () async throws -> String = {
                    try await approval.targets.response.ask(approval.question,
                        context: ReviewReport.modelContext(approval.materials))
                }
                let generated: String
                if approval.targets.usesCloud {
                    generated = try await ReviewScope.send(approval, current: current, request: request)
                } else {
                    try Task.checkCancellation()
                    guard current() == approval else { throw LibraryIssue.changed }
                    generated = try await request()
                }
                try Task.checkCancellation()
                guard current() == approval else { throw LibraryIssue.changed }
                let text = generated + "\n\n## 研究资料\n" + ReviewReport.modelSources(approval.materials)
                    + "\n\n" + presentation.draft
                // Don't open an editor over whatever the user is reading now.
                if review.visible { openReport(text, target: presentation.target) }
                else { review.drafts.append(.init(text: text, target: presentation.target)) }
            } catch {
                if !Task.isCancelled {
                    review.reportError = error is LibraryIssue
                        ? "选材、权限或模型已变化，请重新生成报告。"
                        : ((error as? LibraryWriter.Failure)?.errorDescription ?? "报告生成失败，请检查报告模型和服务连接。")
                }
            }
        }
    }

    static func reportMaterials(ids: [String], in articles: [Article], excluding targetID: String?) throws -> [Article] {
        let byID = Dictionary(articles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chosen = ids.compactMap { byID[$0] }.filter {
            $0.id != targetID && ReviewPermission.forArticle($0, localLibrary: true) != .readOnly
        }
        guard !chosen.isEmpty else {
            let advice = targetID == nil ? "请从书架选择可用于复盘的资料后重试。"
                : "请另选至少一篇可用于复盘的资料后重试。"
            throw LibraryWriter.Failure("没有可用的报告选材。" + advice)
        }
        return chosen
    }

    private func snapshot(ids: Set<String>, attachHistory: Bool, deepResearch: Bool,
                          approved: Set<String>? = nil) -> ReviewScope.Confirmation? {
        guard let generation = workspace.local?.generation else { return nil }
        let selected = items.filter { ids.contains($0.id) }
        guard Set(selected.map(\.id)) == ids else { return nil }
        let previous = attachHistory ? current : nil
        guard let history = ReviewScope.history(from: previous, in: jobs.turns, allowed: ids) else { return nil }
        return ReviewScope.Confirmation(
            generation: generation,
            selection: ReviewScope.selection(workspace.selection, approved: approved, ids: ids),
            materials: selected.map {
                ReviewScope.Material($0, localLibrary: true, excerpts: workspace.extracts($0))
            }, targets: targets(deepResearch: deepResearch), question: jobs.question.trimmingCharacters(in: .whitespacesAndNewlines),
            previous: previous?.id, history: history
        )
    }

    private func showScope(deepResearch: Bool = false, asksCloud: Bool = false) {
        let ids = Set(items.map(\.id))
        let approval = snapshot(ids: ids, attachHistory: followUp, deepResearch: deepResearch)
            ?? snapshot(ids: ids, attachHistory: false, deepResearch: deepResearch)
        excluded = []
        wantsCloud = asksCloud
        useCloud = asksCloud && approval?.canSend == true
        includeHistory = false
        scopeError = ""
        scopePresentation = approval.map { ScopePresentation(snapshot: $0, deepResearch: deepResearch) }
    }

    private func scopeSheet(_ presentation: ScopePresentation) -> some View {
        let snapshot = presentation.snapshot
        let chosen = snapshot.materials.filter { !excluded.contains($0.id) }
        let ids = Set(chosen.map(\.id))
        let readOnly = chosen.contains { $0.permission == .readOnly }
        let localOnly = chosen.contains { $0.permission == .localOnly }
        let cloudAllowed = snapshot.targets.usesCloud && snapshot.targets.isConfigured &&
            (1...8).contains(chosen.count) && !readOnly && !localOnly
        let remote = useCloud && cloudAllowed
        let historyAllowed = snapshot.previous != nil &&
            ReviewScope.history(from: current, in: jobs.turns, allowed: ids) == snapshot.history
        return ReviewScopeSheet(materials: chosen, previewPayload: remote,
                                remove: { excluded.insert($0) },
                                cancel: { if scopePresentation?.id == presentation.id { scopePresentation = nil } }) {
            Picker("处理位置", selection: Binding { useCloud } set: { useCloud = $0; wantsCloud = $0 }) {
                Text("本机检索").tag(false)
                if cloudAllowed { Text("使用已配置的模型").tag(true) }
            }.secondaryPicker()
            // Taking out the material that kept the cloud away restores the last choice.
            .onChange(of: cloudAllowed) { useCloud = cloudAllowed && wantsCloud }
            if readOnly {
                Text("请先排除仅允许阅读的资料。").foregroundStyle(Theme.muted)
            } else if localOnly {
                Text("共享材料只允许本机复盘。云端模型不可选。").foregroundStyle(Theme.muted)
            } else if snapshot.targets.usesCloud && chosen.count > 8 {
                Text("云端问答一次最多 8 篇。可在此排除资料。").foregroundStyle(Theme.muted)
            }
            if remote {
                VStack(alignment: .leading, spacing: 8) {
                    Text("确认模型与发送范围").font(.headline)
                    if let planner = snapshot.targets.planner {
                        Text("规划 · " + planner.description)
                        Text("规划接收问题，以及下方勾选的对话节选。").foregroundStyle(Theme.muted)
                    }
                    Text((presentation.deepResearch ? "深度研究 · " : "问答 · ") + snapshot.targets.response.description)
                    Text("此阶段还接收所选资料的标题、摘要、正文和批注节选。引用有误时会向同一模型重发材料及草稿。云端调用可能计费。")
                        .foregroundStyle(Theme.muted)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.sidebar, in: .rect(cornerRadius: 8))
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.gold).frame(width: 2).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                DisclosureGroup("预览问题") {
                    Text(snapshot.question).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                }
                if historyAllowed {
                    Toggle("附带当前分支最近六轮对话节选", isOn: $includeHistory)
                    if includeHistory {
                        DisclosureGroup("预览对话节选") {
                            Text(snapshot.history).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                } else if followUp {
                    Text("现有对话的来源超出选材或已变化，本次发送省略历史。")
                        .foregroundStyle(Theme.muted)
                }
            } else {
                Text("本机检索只处理本次范围。资料仍保留在原选材中。").foregroundStyle(Theme.muted)
            }
            if !scopeError.isEmpty { Text(scopeError).foregroundStyle(.red) }
        } action: {
            Button(remote ? (presentation.deepResearch ? "发送并研究" : "发送并问答") : "在本机检索") {
                guard scopePresentation?.id == presentation.id else { return }
                let original = Set(snapshot.materials.map(\.id))
                guard self.snapshot(ids: original, attachHistory: snapshot.previous != nil, deepResearch: presentation.deepResearch) == snapshot,
                      let current = self.snapshot(ids: ids, attachHistory: remote && includeHistory && historyAllowed, deepResearch: presentation.deepResearch),
                      !remote || current.canSend else {
                    scopeError = "问题、选材、权限或模型已变化。请关闭窗口并重新核对范围。"
                    return
                }
                scopePresentation = nil
                run(remote, selection: items.filter { ids.contains($0.id) }, confirmation: remote ? current : nil,
                    deepResearch: presentation.deepResearch)
            }.buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty || readOnly || snapshot.question.isEmpty)
        }
    }

    private func run(_ model:Bool, selection:[Article]? = nil, confirmation: ReviewScope.Confirmation? = nil,
                     deepResearch: Bool = false) {
        guard !pending else { return }
        let generation=workspace.local?.generation
        let question = jobs.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let route = targets(deepResearch: deepResearch)
        let selected = selection ?? workspace.selectedMaterials
        guard !model || route.isConfigured else { return }
        if model && (route.usesCloud || confirmation != nil) {
            guard let confirmation, confirmation.canSend, confirmation.targets == route else { return }
        }
        let discover = jobs.discoversRelated && selection == nil && confirmation == nil
        guard selected.allSatisfy({ ReviewPermission.forArticle($0, localLibrary: true) != .readOnly }) else {
            review.failure = "选材中有仅阅读资料，请先移除再复盘。"
            return
        }
        let parent = confirmation?.previous ?? (confirmation == nil && model && followUp ? current?.id : nil)
        let history = confirmation?.history ?? (parent == nil ? "" : current?.context(in: jobs.turns) ?? "")
        let prompt = question + (history.isEmpty ? "" : "\n历史对话（仅供理解问题）\n" + history)
        let ids = Set(selected.map(\.id))
        review.failure = ""
        review.start("检索资料") {
            do {
                let result: (String,[Article])
                var paragraphs=[String:Int]()
                var references=[String:EvidenceAnchor]()
                var reasons = [String: String]()
                if model {
                    guard let planner = route.planner else { return }
                    @MainActor func send(_ target: ModelConnection, _ question: String, _ context: String) async throws -> String {
                        if let confirmation {
                            return try await ReviewScope.send(confirmation) {
                                guard let library = workspace.local,
                                      (try? LibraryLocation(library.location.folder)) == library.location else { return nil }
                                return snapshot(ids: ids, attachHistory: confirmation.previous != nil,
                                                deepResearch: deepResearch, approved: confirmation.selection)
                            } request: {
                                try await target.ask(question, context: context)
                            }
                        }
                        try Task.checkCancellation()
                        guard !route.usesCloud, route == targets(deepResearch: deepResearch),
                              generation == workspace.local?.generation else { throw LibraryIssue.changed }
                        return try await target.ask(question, context: context)
                    }
                    result = try await ReviewAgent.answer(prompt, workspace: workspace, selection: selected,
                        discoverLocally: discover, relationIndex: relationIndex, usesCloud: route.usesCloud,
                        deepResearch: deepResearch, plan: { try await send(planner, $0, $1) },
                        discoveries: { reasons = $0 }, evidence: { paragraphs = $0 },
                        references: { references = $0 }, progress: { review.step = $0 }) {
                        try await send(route.response, $0, $1)
                    }
                } else {
                    let materials = try await ReviewAgent.retrieve(question, workspace: workspace, selected: selected,
                                                                    discover: discover, includeSelection: false, relationIndex: relationIndex)
                    let items = materials.items
                    reasons = materials.reasons
                    guard !items.isEmpty else { review.failure = "没有找到相关资料。请更换关键词或调整选材。"; return }
                    result = (items.enumerated().map { index, item in
                        let excerpt = item.summary.isEmpty ? String((item.sections.first ?? item.title).prefix(200)) : item.summary
                        return "[\(index + 1)] " + excerpt
                    }.joined(separator:"\n\n"), items)
                }
                try Task.checkCancellation()
                guard workspace.local?.generation == generation else {
                    throw LibraryWriter.Failure("资料库已更新，请重新提问以核对引用。")
                }
                jobs.sources = result.1
                jobs.answer = question + "\n\n" + result.0
                var anchors=[String:EvidenceAnchor]()
                for article in jobs.sources where !model || paragraphs[article.id] != nil {
                    let block=paragraphs[article.id] ?? article.sections.firstIndex(where:{$0.localizedCaseInsensitiveContains(question)}) ?? 0
                    anchors[article.id]=EvidenceAnchor(article,block:block)
                }
                let turn = ReviewTurn(text:jobs.answer,sources:jobs.sources.map(\.id),parent:parent,paragraphs:paragraphs,anchors:anchors,references:references,question:question,
                                      relationReasons: reasons.isEmpty ? nil : reasons)
                jobs.activeTurn = turn.id
                jobs.turns=Array(([turn]+jobs.turns).prefix(30))
            } catch {
                if !Task.isCancelled {
                    if error is LibraryIssue { review.failure = "资料库已更新，请重新提问以核对引用。" }
                    else { review.failure = (error as? LibraryWriter.Failure)?.errorDescription ?? (route.usesCloud ? "云端复盘失败，请检查网络、服务和模型配置。" : "本机问答失败，请检查 Ollama 和模型名称。") }
                }
            }
        }
    }
}

struct SampleReviewDesk: View {
    @Bindable var workspace: Workspace
    let name: String
    @Binding var answer: SampleReviewAnswer?
    @Binding var showsReports: Bool
    @Environment(ReaderPreferences.self) private var prefs
    @State private var showsScope = false
    @State private var scope = [Article]()
    @State private var scopeQuestion = ""
    @State private var useCloud = false

    var body: some View {
        GeometryReader { geometry in
            let layout = ReviewLayout(width: geometry.size.width)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("复盘").font(.system(size: 34, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text("示例资料").font(.callout).foregroundStyle(Theme.muted)
                }.padding(.top, 32).padding(.bottom, 20)
                ReviewColumns(compact: layout.isCompact) {
                    VStack(alignment: .leading, spacing: 18) {
                        if showsReports { reports }
                        else { dialogue }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } rail: {
                    ReviewSidebar(workspace: workspace, showReports: { showsReports.toggle() })
                }
            }.padding(.horizontal, layout.margin)
                .frame(maxWidth: 1320).frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showsScope) {
            let materials = scope.map { ReviewScope.Material($0, localLibrary: false) }
            let localOnly = materials.contains { $0.permission == .localOnly }
            let readOnly = materials.contains { $0.permission == .readOnly }
            let cloudAllowed = !materials.isEmpty && !localOnly && !readOnly
            ReviewScopeSheet(materials: materials, remove: { id in scope.removeAll { $0.id == id } },
                             cancel: { showsScope = false }) {
                Picker("处理位置", selection: $useCloud) {
                    Text("本机示例").tag(false)
                    if cloudAllowed { Text("云端模型示例").tag(true) }
                }.secondaryPicker().onChange(of: cloudAllowed) { if !cloudAllowed { useCloud = false } }
                if readOnly {
                    Text("请先排除仅允许阅读的资料。").foregroundStyle(Theme.muted)
                } else if localOnly {
                    Text("共享材料只允许本机复盘。云端模型不可选。").foregroundStyle(Theme.muted)
                } else if useCloud && cloudAllowed {
                    Text("云端处理会发送问题和所选资料的标题及相关节选，可能产生费用。")
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.sidebar, in: .rect(cornerRadius: 8))
                }
                Text("示例在本机生成，无网络请求。").foregroundStyle(Theme.muted)
            } action: {
                Button("生成示例复盘") {
                    let text = scope.enumerated().map { "[\($0.offset + 1)] " + $0.element.summary }
                        .joined(separator: "\n\n")
                    answer = SampleReviewAnswer(question: scopeQuestion, text: text, sources: scope)
                    workspace.discussionDraft = ""
                    showsScope = false
                }.buttonStyle(.borderedProminent).disabled(scope.isEmpty || readOnly)
            }
        }
    }

    @ViewBuilder private var dialogue: some View {
        HStack(spacing: 9) {
            SparkMark().fill(prefs.signal).frame(width: 23, height: 23).accessibilityHidden(true)
            Text(name).font(.system(size: 21, weight: .semibold)).foregroundStyle(prefs.accent)
            Spacer()
        }
        if workspace.continuing, let original = workspace.articles.first(where: { $0.id == "hypothesis" }) {
            Button("接续 12 月 8 日的复盘 · " + original.title) { workspace.open(original) }.buttonStyle(.link)
        }
        if let answer {
            Text("你").font(.caption).foregroundStyle(Theme.muted)
            Text(answer.question).textSelection(.enabled)
            Text(name).font(.headline).foregroundStyle(prefs.accent)
            Text(answer.text).textSelection(.enabled)
            ReviewCitations(workspace: workspace, ids: answer.sources.map(\.id))
            Button("保存报告") { workspace.saveSampleReview(answer) }
        }
        VStack(alignment: .leading, spacing: 9) {
            TextField("问\(name)，或输入想研究的问题…", text: $workspace.discussionDraft, axis: .vertical)
                .lineLimit(2...6).textFieldStyle(.plain).font(.system(size: 17))
                .accessibilityLabel("复盘问题")
            HStack {
                Label("已选 \(workspace.selectedMaterials.count) 篇", systemImage: "slider.horizontal.3")
                    .font(.caption).foregroundStyle(Theme.muted)
                Spacer()
                Button("预览复盘范围", systemImage: "arrow.up") { openScope() }
                    .labelStyle(.iconOnly).buttonStyle(.borderedProminent).tint(prefs.control)
                    .disabled(workspace.discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(16).background(Theme.soft, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.rule).allowsHitTesting(false) }
        Divider()
        ReviewSelection(workspace: workspace)
        if !workspace.selectedMaterials.isEmpty {
            Button("复盘选中资料") { openScope() }.buttonStyle(.link)
        }
        Divider()
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 9) { reviewPresets }
            VStack(spacing: 9) { reviewPresets }
        }
    }

    private var reviewPresets: some View {
        ForEach([("阅读复盘", "clock.arrow.circlepath"), ("剪藏复盘", "bookmark"),
                 ("来龙去脉", "number"), ("观点检验", "chart.bar")], id: \.0) { title, icon in
            Button { workspace.previewTitle = title } label: {
                VStack(alignment: .leading, spacing: 9) {
                    Image(systemName: icon).foregroundStyle(prefs.signal)
                    Text(title).fontWeight(.semibold).fixedSize()
                }.padding(12).frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
                    .background(Theme.sidebar, in: .rect(cornerRadius: 8))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private var reports: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button("返回问答") { showsReports = false }.buttonStyle(.link)
            Text("复盘报告").font(.title2.bold())
            ForEach(workspace.articles.filter { $0.kind == "报告" }) { article in
                ArticleRow(article: article) { workspace.open(article) }
            }
        }
    }

    private func openScope() {
        let question = workspace.discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        scope = workspace.previewMaterials
        scopeQuestion = question.isEmpty ? "这些资料各提供了什么线索？" : question
        useCloud = false
        showsScope = true
    }
}

struct ReviewColumns<Main: View, Rail: View>: View {
    let compact: Bool
    @ViewBuilder let main: () -> Main
    @ViewBuilder let rail: () -> Rail

    var body: some View {
        if compact {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    main()
                    Divider()
                    rail()
                }
                .frame(maxWidth: 700)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 20)
            }
        } else {
            HStack(alignment: .top, spacing: 0) {
                ScrollView { main().padding(.top, 20).padding(.bottom, 36) }
                    .frame(maxWidth: .infinity)
                    .padding(.trailing, 46)
                Divider()
                ScrollView { rail().padding(.top, 20).padding(.bottom, 32) }
                    .frame(width: 223)
                    .padding(.leading, 30)
            }
        }
    }
}

struct ReviewSelection: View {
    let workspace: Workspace
    var reviewScope: (() -> Void)?
    var scopeDisabled = false
    @Environment(ReaderPreferences.self) private var prefs
    private var selected: [ReviewScope.Material] {
        workspace.selectedMaterials.map { .init($0, localLibrary: workspace.isLocal) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("复盘材料").font(.headline).accessibilityLabel("本次选材")
                Spacer()
                Button("从书架选择") { workspace.go(.library) }
                    .buttonStyle(.plain).foregroundStyle(prefs.accent)
            }
            if selected.isEmpty {
                Text("在书架用 ＋ 加入资料。").foregroundStyle(Theme.muted)
            }
            ForEach(selected) { material in
                ReviewMaterialRow(material: material, previewPayload: false, open: {
                    if let item = workspace.articles.first(where: { $0.id == material.id }) { workspace.open(item) }
                }, remove: { workspace.selection.remove(material.id) })
                Divider()
            }
            if !selected.isEmpty {
                let summary = Text(ReviewScope.originSummary(selected))
                    .font(.caption).foregroundStyle(Theme.muted)
                if let reviewScope {
                    let button = Button("核对复盘范围…", action: reviewScope)
                        .buttonStyle(.plain).foregroundStyle(prefs.accent).disabled(scopeDisabled)
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            summary.fixedSize()
                            Spacer(minLength: 12)
                            button.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            summary
                            button
                        }
                    }
                } else {
                    summary
                }
            }
        }
    }
}

private struct ReviewMaterialRow: View {
    let material: ReviewScope.Material
    let previewPayload: Bool
    var open: (() -> Void)?
    let remove: () -> Void
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(material.place + "　·　" + material.kind).font(.caption).foregroundStyle(Theme.muted)
                    if let open {
                        Button(material.title, action: open).buttonStyle(.plain).multilineTextAlignment(.leading)
                    } else {
                        Text(material.title)
                    }
                    if material.permission != .modelAllowed {
                        Text(material.permission.rawValue).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                Spacer(minLength: 6)
                Button("排除 " + material.title, systemImage: "xmark", action: remove)
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(prefs.accent)
                    .frame(width: 26, height: 26)
                    .help(open == nil ? "从本次执行范围排除" : "移出复盘材料")
            }
            if previewPayload && material.permission == .modelAllowed {
                DisclosureGroup("预览可发送内容") {
                    VStack(alignment: .leading, spacing: 7) {
                        if !material.summary.isEmpty { Text(material.summary) }
                        Text("从 \(material.paragraphs.count) 段候选正文中检索选段，每篇最多约 1,850 字。")
                        if let preview = material.paragraphs.first(where: { !$0.isEmpty && Article.localHeading($0) == nil }) {
                            Text("候选正文预览")
                                .fontWeight(.semibold)
                            Text(String(preview.prefix(380))).textSelection(.enabled)
                        }
                        if !material.notes.isEmpty {
                            Text("批注节选").fontWeight(.semibold)
                            Text(material.notes).textSelection(.enabled)
                        }
                    }.font(.caption).padding(.top, 6)
                }.font(.caption)
            }
        }.padding(.vertical, 4)
    }
}

private struct ReviewScopeSheet<Options: View, Action: View>: View {
    let materials: [ReviewScope.Material]
    var previewPayload = false
    let remove: (String) -> Void
    let cancel: () -> Void
    @ViewBuilder let options: () -> Options
    @ViewBuilder let action: () -> Action
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("确认复盘范围").font(.title2.bold())
                Spacer()
                Button("关闭", systemImage: "xmark", action: cancel)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if materials.isEmpty {
                        Text("本次范围没有资料。").foregroundStyle(Theme.muted)
                    } else {
                        Text(ReviewScope.originSummary(materials)).foregroundStyle(Theme.muted)
                        ForEach(materials) { item in
                            ReviewMaterialRow(material: item, previewPayload: previewPayload,
                                              remove: { remove(item.id) })
                            Divider()
                        }
                    }
                    options()
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 490)
            Divider()
            HStack {
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                action()
            }
        }.padding(26).frame(width: 510).background(Theme.paper).tint(prefs.control)
    }
}

private struct ReviewCitations: View {
    let workspace: Workspace
    let ids: [String]
    var turn: ReviewTurn?
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        if !ids.isEmpty {
            VStack(alignment: .leading, spacing: 11) {
                Text("引用资料　·　\(ids.count) 篇").font(.callout).foregroundStyle(Theme.muted)
                ForEach(ids.indices, id: \.self) { index in
                    if let item = workspace.articles.first(where: { $0.id == ids[index] }) {
                        if let reason = turn?.relationReasons?[item.id] {
                            Text("本机补充 · " + reason).font(.caption).foregroundStyle(Theme.muted)
                        }
                        let links = turn?.citations(index).sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
                            ?? [(String(index + 1), nil)]
                        ForEach(links.indices, id: \.self) { entry in
                            let (number, anchor) = links[entry]
                            Button {
                                guard let fresh = workspace.articles.first(where: { $0.id == item.id }) else { return }
                                if let target = anchor?.locate(in: fresh) { workspace.cite(fresh, target) }
                                else { workspace.open(fresh) }
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Image(systemName: "doc.text").foregroundStyle(prefs.accent).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("[\(number)]  " + item.title + "　·　" + (workspace.isLocal ? "本机" : item.place))
                                            .foregroundStyle(prefs.accent)
                                        if let anchor {
                                            Text(anchor.preview).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
                                            if anchor.locate(in: item) == nil {
                                                Text("段落已变化或有重复，打开全文核对。").font(.caption).foregroundStyle(Theme.muted)
                                            }
                                        } else {
                                            Text("打开原文核验").font(.caption).foregroundStyle(Theme.muted)
                                        }
                                    }
                                }.multilineTextAlignment(.leading)
                            }.buttonStyle(.plain)
                        }
                    } else {
                        Text("[\(index + 1)]  原资料已不在当前库中。").foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }
}

private struct ReviewSidebar: View {
    let workspace: Workspace
    var showNotes: (() -> Void)?
    let showReports: () -> Void
    var showHistory: (() -> Void)?
    var showOrganization: (() -> Void)?
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        let articles = Dictionary(workspace.articles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let keys = workspace.isLocal ? workspace.recentlyRead : workspace.progress.keys.sorted()
        let recent = Array(keys.lazy.compactMap { articles[$0] }.prefix(7))
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Text("近七天阅读").font(.headline).accessibilityAddTraits(.isHeader)
                TimelineView(.everyMinute) { _ in
                    let calendar = Calendar.autoupdatingCurrent
                    let dates = workspace.journal?.lastReadingDates(for: keys.filter { articles[$0] != nil }) ?? [:]
                    let activity = ReviewReadingActivity(dates: dates, now: Date(), calendar: calendar)
                    if activity.articleIDs.isEmpty {
                        Text("近七天暂无有日期的阅读记录。").foregroundStyle(Theme.muted).font(.callout)
                    } else {
                        let marks = activity.articleIDs.compactMap { articles[$0] }.reduce(0) { total, item in
                            total + workspace.extracts(item).count { $0.label != "读后感" }
                        }
                        ReviewReadingChart(activity: activity, calendar: calendar)
                        Text("\(activity.articleIDs.count) 篇读过 · 含 \(marks) 条划线与批注")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                if !recent.isEmpty {
                    Text("最近阅读").font(.caption).foregroundStyle(Theme.muted).padding(.top, 4)
                }
                ForEach(recent.prefix(3)) { item in
                    Button(item.title) { workspace.open(item) }
                        .buttonStyle(.plain).lineLimit(2).multilineTextAlignment(.leading)
                    if let progress = workspace.progress[item.id] {
                        ProgressView(value: Double(progress), total: 100)
                            .controlSize(.small).tint(prefs.signal).accessibilityLabel("已读 \(progress)%")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("我的笔记").font(.headline).accessibilityAddTraits(.isHeader)
                if workspace.isLocal {
                    let selected = Array(workspace.selectedMaterials.prefix(8))
                    let note = (selected + recent).lazy.compactMap { article in
                        self.workspace.extracts(article).first.map { (article, $0) }
                    }.first
                    if let (item, entry) = note {
                        quote(entry.comment.isEmpty ? entry.text : entry.comment, source: item.source)
                        Button("回到原文", systemImage: "arrow.up.right") { workspace.cite(item, entry) }
                            .buttonStyle(.link)
                    } else {
                        Text("最近打开和选中的资料暂无摘录。").font(.callout).foregroundStyle(Theme.muted)
                    }
                    if let showNotes { Button("查看阅读摘录", action: showNotes).buttonStyle(.link) }
                } else {
                    quote("别把单位成本和总投入混在一起。", source: "示例批注 · " + workspace.evidence.source)
                    Button("回到原文", systemImage: "arrow.up.right") { workspace.open(workspace.evidence, paragraph: 1) }
                        .buttonStyle(.link)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text("管理").font(.headline).accessibilityAddTraits(.isHeader)
                Button("复盘报告", systemImage: "chevron.right", action: showReports).buttonStyle(.plain)
                if let showHistory {
                    Button("历史对话", systemImage: "chevron.right", action: showHistory).buttonStyle(.plain)
                }
                if let showOrganization {
                    Button("整理资料", systemImage: "chevron.right", action: showOrganization).buttonStyle(.plain)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quote(_ text: String, source: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(source).font(.caption).foregroundStyle(Theme.muted)
            Text(text).font(.system(size: 17, design: .serif)).lineSpacing(4).lineLimit(5)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(prefs.accent).frame(width: 1) }
        }
    }
}

private struct ReviewReadingChart: View {
    let activity: ReviewReadingActivity
    let calendar: Calendar
    @Environment(ReaderPreferences.self) private var prefs
    private let weekdays = ["日", "一", "二", "三", "四", "五", "六"]

    var body: some View {
        let peak = max(1, activity.days.map(\.count).max() ?? 0)
        HStack(spacing: 8) {
            ForEach(activity.days) { day in
                let weekday = weekdays[calendar.component(.weekday, from: day.id) - 1]
                let today = day.id == activity.days.last?.id
                let label = "\(calendar.component(.month, from: day.id)) 月 \(calendar.component(.day, from: day.id)) 日，星期\(weekday)"
                VStack(spacing: 4) {
                    UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                        .fill(prefs.signal.opacity(today ? 1 : 0.45))
                        .frame(height: 80 * CGFloat(day.count) / CGFloat(peak))
                        .frame(maxWidth: 25)
                        .frame(height: 80, alignment: .bottom)
                    Text(weekday).font(.caption)
                        .fontWeight(today ? .semibold : .regular)
                        .foregroundStyle(today ? prefs.accent : Theme.muted)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .help("\(label) · \(day.count) 篇")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityValue("\(day.count) 篇")
            }
        }
        .frame(maxWidth: 260)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("按最后阅读日期统计，每篇资料计一次")
    }
}
