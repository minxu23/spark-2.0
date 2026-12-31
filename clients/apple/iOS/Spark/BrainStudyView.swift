import SparkCore
import SparkMobile
import SwiftUI

/// Sheet entry used outside Review. A topic pushed from Review uses its existing stack.
struct BrainStudyView: View {
    let episodes: Episodes
    @Environment(\.dismiss) private var dismiss
    @StudyLanguage private var t
    @State private var desk = StudyDesk()

    var body: some View {
        NavigationStack {
            StudyWorkspace(episodes: episodes, desk: desk, standalone: true)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(t("关闭", "Close")) { dismiss() }.disabled(desk.busy)
                    }
                }
        }
        .interactiveDismissDisabled(desk.busy)
        .tint(Color.tone(.accent))
    }
}

struct StudyWorkspace: View {
    let episodes: Episodes
    @Bindable var desk: StudyDesk
    @Environment(\.dismiss) private var dismiss
    var standalone = false
    @Environment(MobileSession.self) private var session
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.scenePhase) private var phase
    @StudyLanguage private var t
    @State private var catalog = StudyCatalog()
    @State private var search = ""
    @State private var samples = [Episodes.ReadingSample]()
    @State private var included = Set<String>()
    @State private var answer = ""
    @State private var progress = ""
    @State private var running: Task<Void, Never>?
    @State private var confirmation = false
    @State private var limit = 40
    @State private var grouped = false
    @State private var joint = false
    @State private var reviewMode = "atomic"
    @State private var verifiedStudy: UUID?

    private var selectedPolicy: ResearchPipeline.ReviewPolicy? {
        switch reviewMode {
        case "atomic": .atomic
        case "convergent": .convergent
        default: nil
        }
    }
    @State private var expanded: String?
    @State private var approved: ModelChoice?
    @State private var editing = false
    @State private var choosing = false
    @State private var showAll = false
    @State private var saved = false
    @State private var verified = false

    private struct RefreshKey: Equatable {
        let available: Bool
        let change: Date?
        let result: UUID?
    }
    private var frame: ResearchDialogue { desk.frame }
    private var live: StudyRun? {
        guard let run = episodes.study, run.id == desk.studyID, run.id == verifiedStudy, available, verified else { return nil }
        return run
    }
    private var selected: [Episodes.ReadingSample] { samples.filter { included.contains($0.id) } }
    private var hasQuestion: Bool { !frame.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var available: Bool { phase == .active && session.current?.isLocal == true && session.episodes === episodes }
    private var archive: ResearchArchive? { verified && available ? desk.archive : nil }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !available || !verified {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if (desk.archiveID != nil && archive == nil) || (desk.studyID != nil && live == nil) {
                        Note(text: t("档案或原段已不可用，请重新查证。", "This archive or its sources are unavailable. Check the sources again."),
                             action: (t("重新核对", "Recheck"), { Task { await reload() } }))
                    } else if desk.choosingSources, live == nil {
                        StudySelection(episodes: episodes, desk: desk).id("topic")
                    } else if desk.listing {
                        StudyTitle(text: t("当前研究", "Current research"))
                        library
                    } else {
                        StudyTitle(text: archive?.studyTitle ?? (hasQuestion ? frame.question : t("研究主题", "Research topic")))
                            .id("topic").padding(.bottom, 13)
                        if !desk.choosingSources { tabs }
                        section.padding(.top, 19)
                        if !standalone, (archive != nil || live != nil), desk.section != .research, !desk.choosingSources {
                            Button(t("新建研究主题", "New topic")) { open(StudyDesk()) }.buttonStyle(RoomyButton()).padding(.top, 18)
                        }
                    }
                }
                .frame(maxWidth: 730, alignment: .leading)
                .padding(.horizontal, margin).padding(.top, 16).padding(.bottom, 32)
                .frame(maxWidth: .infinity)
                .disabled(running != nil)
            }
            .onChange(of: desk.choosingSources) { reader.scrollTo("topic", anchor: .top) }
            .onChange(of: desk.reportPage) { reader.scrollTo("topic", anchor: .top) }
            .onChange(of: desk.section) {
                expanded = nil
                reader.scrollTo("topic", anchor: .top)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color.tone(.ink)).background(Color.tone(.paper).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if available, verified, desk.choosingSources, live == nil,
               desk.archiveID == nil || archive != nil {
                StudySelectionBar(desk: desk).padding(.horizontal, margin).background(Color.tone(.paper))
            } else { status }
        }
        .toolbar(standalone ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if standalone {
                ToolbarItem(placement: .topBarTrailing) {
                    if desk.choosingSources { Button(t("取消选材", "Cancel selection")) { desk.choosingSources = false } }
                    else { workspaceAction }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !standalone {
                StudyBar(back: t("复盘", "Review"), title: t("研究主题", "Research topic"), goBack: { dismiss() }) {
                    if desk.choosingSources {
                        Button(t("取消选材", "Cancel selection")) { desk.choosingSources = false }
                    } else if running != nil || live?.running == true || desk.listing || (archive == nil && hasQuestion) {
                        workspaceAction
                    }
                }
            }
        }
        .navigationDestination(item: $desk.source) { ReaderView(page: $0).toolbar(.visible, for: .navigationBar) }
        .onChange(of: desk.invalidSample) {
            if let id = desk.invalidSample {
                if let live { live.pause(); verifiedStudy = nil }
                if desk.lookupResult?.id == id { desk.lookupResult = nil }
                included.remove(id)
                samples.removeAll { $0.id == id }
                desk.invalidSample = nil
                progress = t("资料已变化，请重新查证。", "Source changed. Search again.")
            }
        }
        .navigationDestination(item: $desk.detail) { detail in
            StudyRecord(episodes: episodes, desk: desk, detail: detail, standalone: standalone)
        }
        .navigationDestination(item: $desk.child) { topic in
            StudyWorkspace(episodes: episodes, desk: topic, standalone: standalone).id(ObjectIdentifier(topic))
        }
        .sheet(isPresented: $choosing) { ModelSheet(assistant: episodes.assistant) {} }
        .confirmationDialog(
            t("将选中的 \(selected.count) 篇标题和所示摘录、研究框架、切磋内容与生成稿发给 \(approved?.title ?? "")，最多 \(limit) 次调用，可能产生费用。",
              "Send \(selected.count) titles and selected excerpts, the plan, discussion and generated text to \(approved?.title ?? "") for up to \(limit) calls. Charges may apply."),
            isPresented: $confirmation, titleVisibility: .visible
        ) {
            Button(t("确认生成并保存本机档案", "Generate and save locally")) { generate() }
            Button(t("取消", "Cancel"), role: .cancel) { approved = nil }
        }
        .task(id: RefreshKey(available: available, change: session.librarySync?.last, result: desk.studyID == nil ? nil : episodes.study?.archiveID)) {
            guard available else { invalidate(); return }
            await reload()
        }
        .onChange(of: desk.archive?.id) { _, value in
            if value == nil, desk.archiveID != nil {
                confirmation = false
                approved = nil
                running?.cancel()
            }
        }
        .onChange(of: desk.lookupWords) { desk.lookupResult = nil }
        .onChange(of: included) { desk.selectedCount = included.count }
        .onChange(of: desk.choosingSources) { _, active in
            if active {
                if desk.picks.isEmpty { desk.picks = selected }
            } else {
                if desk.acceptSelection {
                    let ids = Set(desk.picks.map(\.id))
                    samples = desk.picks + samples.filter { !ids.contains($0.id) }
                    included = ids
                }
                desk.addingSource = nil
                desk.acceptSelection = false
                desk.picks = []
                desk.showingBasket = false
            }
        }
        .onChange(of: desk.frame) { saved = catalog.drafts.contains { $0.dialogue == frame } }
        .onDisappear { running?.cancel() }
        .interactiveDismissDisabled(running != nil)
    }

    @ViewBuilder private var workspaceAction: some View {
        if running != nil { Button(t("暂停", "Pause")) { running?.cancel() } }
        else if let live, live.running {
            Button(t("暂停", "Pause")) { live.pause() }
        } else if desk.listing || archive != nil || saved || live != nil {
            Button(t("新建", "New")) { open(StudyDesk()) }
        } else if hasQuestion {
            Button(t("保存草稿", "Save draft")) { save() }
                .disabled(!available || !verified || desk.archiveID != nil)
        }
    }

    @ViewBuilder private var status: some View {
        if available, !progress.isEmpty {
            HStack(spacing: 10) {
                if running != nil { ProgressView() }
                Text(verbatim: progress).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                if running == nil {
                    Button(t("关闭", "Dismiss"), systemImage: "xmark") { progress = "" }
                        .labelStyle(.iconOnly).buttonStyle(RoomyButton())
                }
            }
            .padding(.horizontal, margin).padding(.vertical, 8)
            .foregroundStyle(Color.tone(.ink)).background(Color.tone(.soft))
        }
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 20) {
                ForEach(StudyDesk.Section.allCases, id: \.self) { tab in
                    let selected = tab == desk.section
                    Button { desk.show(tab) } label: {
                        Text(tabTitle(tab)).font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.tone(selected ? .accent : .muted))
                            .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                            .overlay(alignment: .bottom) { if selected { Color.tone(.accent).frame(height: 2) } }
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }.background(alignment: .bottom) { StudyRule() }
    }

    private func tabTitle(_ tab: StudyDesk.Section) -> String {
        switch tab {
        case .overview: t("概览", "Overview")
        case .research: t("研究", "Research")
        case .materials: t("材料", "Sources")
        case .report: t("报告", "Report")
        }
    }

    @ViewBuilder private var section: some View {
        if let live {
            StudyLive(episodes:episodes, run:live, desk:desk, limit:$limit) {
                approved = live.model
                confirmation = true
            }
        } else { sectionContent }
    }

    @ViewBuilder private var sectionContent: some View {
        switch desk.section {
        case .overview:
            if let archive {
                StudyOverview(archive: archive, desk: desk)
                if archive.inputs?.tracking == true {
                    Button(t("基于本版继续研究", "Continue from this edition")) {
                        var next = ResearchDialogue()
                        next.question = archive.studyTitle
                        next.plan = archive.question.split(separator:"\n").dropFirst().joined(separator:"\n")
                        let child = StudyDesk(draft:next)
                        child.parentReport = archive.id
                        open(child)
                    }.buttonStyle(RoomyButton())
                }
                StudyTopicEvidence(archive:archive,reports:catalog.reports,episodes:episodes,desk:desk) { id in
                    open(StudyDesk(archive:id,section:.overview))
                }.id(archive.id)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    StudyLabel(text: t.step(frame.step))
                    Text(verbatim: hasQuestion ? frame.brief : t("写下一个可以用证据检验的问题。", "Start with a question you can test against evidence."))
                        .lineSpacing(6).textSelection(.enabled)
                    Button(t("编辑研究框架", "Edit plan")) { desk.show(.research) }.buttonStyle(StudyAction())
                    library
                }
            }
        case .research:
            research
        case .materials:
            VStack(alignment: .leading, spacing: 14) {
                if let archive { StudyMaterials(episodes: episodes, desk: desk, archive: archive) }
                lookup
            }
        case .report:
            if let archive {
                StudyReport(episodes: episodes, desk: desk, archive: archive)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    StudyLabel(text: t.step(frame.step))
                    FormWords(episodes.studyModelAvailable ?
                        t("完成研究框架并核对材料后，可确认生成报告。", "Complete your plan and check sources before generating a report.") :
                        t("此版本尚未开放云端研究写作，可以查证原段、保存草稿和查看已有档案。", "Cloud research writing is unavailable. You can still verify passages, save drafts and read archives."))
                    Button(t("继续研究", "Continue research")) { desk.show(.research) }.buttonStyle(StudyAction())
                    library
                }
            }
        }
    }

    @ViewBuilder private var library: some View {
        StudyHeading(text: t("本机草稿与档案", "Drafts and archives"))
        if catalog.failed { FormWords(t("读取本机档案失败。", "Could not load local archives.")) }
        StudyTopics(catalog: catalog, all: $showAll, open: open)
        if !catalog.failed, catalog.drafts.isEmpty, catalog.reports.isEmpty { FormWords(t("尚无可用记录。", "No records available.")) }
    }

    private var research: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                StudyHeading(text: t("研究框架", "Research plan"))
                if !frame.plan.isEmpty || editing {
                    Button(editing ? t("完成", "Done") : t("编辑", "Edit")) { editing.toggle() }
                        .buttonStyle(RoomyButton()).layoutPriority(1)
                }
            }
            if desk.parentReport != nil {
                Text(verbatim:frame.question).font(.headline)
                FormWords(t("沿用研究问题，重新选择资料。新稿单独保存，旧稿不发给模型。",
                            "Choose sources again. This edition is saved separately. The old report stays local."))
            } else if frame.step == .outline && (archive == nil || editing) {
                StudyField(title: t("要研究的问题", "Research question"), value: $desk.frame.question)
            }
            if frame.plan.isEmpty || editing {
                StudyField(title: t("研究框架、替代解释和仍缺的对照", "Plan, alternative explanations and missing comparisons"), value: $desk.frame.plan, lines: 3)
            } else {
                Text(verbatim: frame.plan).font(.callout).lineSpacing(8).textSelection(.enabled)
            }
            if frame.step != .writing {
                StudyActions {
                    option(t.step(.clarify), on: $desk.frame.clarify)
                    option(t.step(.debate), on: $desk.frame.debate)
                }.disabled(frame.step != .outline)
            }
            FormWords(t("查证只读本机正文。选材不会发送资料，外部深度调研尚未接入。", "Lookup uses local articles only. Selecting sources sends nothing. External research is unavailable."))
                .font(.subheadline)
            if let sample = desk.lookupResult, let text = sample.paragraphs.first {
                StudyLabel(text: desk.lookupWords)
                StudyPassage(episodes: episodes, desk: desk, sample: sample, text: text)
                    .id(sample.id)
            }
            ForEach(frame.turns.indices, id: \.self) { index in
                StudyQuote(label: t.step(frame.turns[index].step), text: frame.turns[index].answer)
            }
            if frame.step == .clarify || frame.step == .debate { followup }
            if frame.step == .outline {
                StudyField(title: t("向 Spark 提问", "Ask Spark"), value: $desk.lookupWords, lines: 1)
                Button(t("查阅本机材料", "Search local sources")) {
                    let query = desk.lookupWords
                    desk.lookupResult = nil
                    work(t("正在查证…", "Searching…")) {
                        let results = try await episodes.researchSamples(query)
                        guard !Task.isCancelled, available, desk.lookupWords == query else { return }
                        desk.lookupResult = results.first
                        if results.isEmpty { progress = t("未找到相关原段。", "No matching passages.") }
                    }
                }.buttonStyle(RoomyButton()).disabled(desk.lookupWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button(t("查证原段 · 已选 \(included.count) 篇", "Check passages · \(included.count) selected")) {
                if search.isEmpty { search = frame.draft.isEmpty ? frame.question : frame.draft }
                desk.show(.materials)
            }
                .buttonStyle(RoomyButton())
            if frame.step == .outline || frame.step == .writing { writing }
            if hasQuestion {
                StudyActions {
                    Button(t("保存本机草稿", "Save local draft")) { save() }.buttonStyle(RoomyButton())
                    if saved { Button(t("新建研究主题", "New topic")) { open(StudyDesk()) }.buttonStyle(RoomyButton()) }
                }
            }
            if archive != nil && !saved && !standalone {
                Button(t("新建研究主题", "New topic")) { open(StudyDesk()) }.buttonStyle(RoomyButton())
            }
            if standalone || !hasQuestion { library }
        }
    }

    private func option(_ label: String, on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            HStack(spacing: 6) { Text(label); Image(systemName: on.wrappedValue ? "checkmark" : "plus").accessibilityHidden(true) }
        }
        .buttonStyle(StudyAction(selected: on.wrappedValue, primary: false))
        .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }

    @ViewBuilder private var followup: some View {
        let prompt = frame.step == .clarify ?
            t(frame.prompt, "What outcome, baseline, time period and conditions define success?") :
            t(frame.prompt, "What alternative explanation could fit? What evidence would change your mind?")
        StudyQuote(label: t.step(frame.step), text: answer.isEmpty ? prompt : answer)
        StudyField(title: t("补充、质疑或提出另一种解释", "Add context, challenge or suggest an alternative"), value: $desk.frame.draft)
        if episodes.studyModelAvailable, let model = episodes.assistant.choice {
            Button(t("只发送框架与补充给 \(model.title)，请它追问", "Send only the plan and replies to \(model.title) for a follow-up")) {
                work(t("正在追问…", "Asking…")) {
                    let reply = try await episodes.researchFollowup(frame, model: model)
                    try Task.checkCancellation()
                    if available { answer = reply }
                }
            }.buttonStyle(RoomyButton())
        }
        StudyActions {
            Button(t("继续", "Continue")) { next(false) }.buttonStyle(StudyAction())
                .disabled(frame.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(t("跳过", "Skip")) { next(true) }.buttonStyle(RoomyButton())
        }
    }

    @ViewBuilder private var writing: some View {
        if episodes.studyModelAvailable {
            Picker(t("审阅策略", "Review policy"), selection: $reviewMode) {
                Text(t("原子证据与分级发布", "Atomic & graded")).tag("atomic")
                Text(t("收敛审阅", "Convergent")).tag("convergent")
                Text(t("传统审阅", "Classic")).tag("legacy")
            }.pickerStyle(.menu)
            if reviewMode == "legacy" {
                Toggle(t("分批核查命题并保留独立反证（实验）", "Group claim checks with independent objections (experimental)"), isOn:$grouped)
                if grouped {
                    Toggle(t("检查联合引文与可替代来源", "Check jointly supporting and alternative sources"),isOn:$joint)
                }
            }
            Stepper(t("报告调用上限 \(limit) 次", "Call limit: \(limit)"), value: $limit, in: 8...256, step: 8)
            if episodes.assistant.choice == nil {
                Button(t("选择助手与模型", "Choose a model")) { choosing = true }.buttonStyle(RoomyButton())
            }
        }
        if !episodes.studyModelAvailable && frame.step == .writing {
            FormWords(t("框架已确定。可继续核对原段，云端写作尚未开放。", "Plan confirmed. You can verify sources. Cloud writing is unavailable."))
            Text(verbatim: frame.brief).textSelection(.enabled)
        } else {
            if frame.step == .writing {
                preview
                if !selected.isEmpty, let model = episodes.assistant.choice, episodes.study?.running != true {
                    Button(t("只读本机断点", "Read local checkpoint")) {
                        work(t("正在核对断点…", "Checking checkpoint…")) {
                            let run = try await episodes.previewStudy(frame,samples:selected,model:model,limit:limit,grouped:grouped,joint:grouped && joint,parent:desk.parentReport,policy:selectedPolicy)
                            try Task.checkCancellation()
                            guard available else { return }
                            verifiedStudy = run.id
                            desk.studyID = run.id
                            desk.show(.report)
                        }
                    }.buttonStyle(RoomyButton())
                }
            }
            Button(frame.step == .writing ? t("核对材料与模型", "Review sources and model") : t("确认研究框架", "Confirm plan")) {
                next(false)
            }.buttonStyle(StudyAction()).disabled(!hasQuestion || episodes.study?.running == true)
        }
    }

    @ViewBuilder private var preview: some View {
        ForEach(selected) { sample in
            DisclosureGroup(sample.title) {
                ForEach(sample.paragraphs.indices, id: \.self) { n in
                    Text(verbatim: sample.paragraphs[n]).passageFace().lineSpacing(5).textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private var lookup: some View {
        if archive == nil {
            Button(t("从书架选材", "Choose sources")) { desk.choosingSources = true }.buttonStyle(RoomyButton())
        }
        StudyHeading(text: t("从书架选材 · 已选 \(included.count) 篇", "Library · \(included.count) selected"))
        StudyField(title: t("查本机正文，多个检索词用空格分开", "Search local articles with space-separated terms"), value: $search, lines: 1)
        StudyActions {
            Button(t("查证原段", "Find passages")) { find() }.buttonStyle(StudyAction())
                .disabled(search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button(t("返回研究", "Back to research")) { desk.show(.research) }.buttonStyle(RoomyButton())
        }
        FormWords(t("查证只在本机进行。展开资料，核对摘录后再选择。", "Search stays on this device. Open each result to check the excerpts before selecting it."))
        ForEach(samples) { item in
            StudyLine(label: included.contains(item.id) ? t("已选", "Selected") : t("本机资料", "Local source"),
                      title: item.title, icon: expanded == item.id ? "chevron.down" : "chevron.right") {
                expand(item)
            }
            if expanded == item.id {
                ForEach(item.paragraphs.indices, id: \.self) { i in
                    StudyPassage(episodes: episodes, desk: desk, sample: item, text: item.paragraphs[i])
                }
                Button {
                    if included.contains(item.id) { included.remove(item.id) } else { included.insert(item.id) }
                } label: {
                    Label(included.contains(item.id) ? t("取消选用", "Deselect") : t("用于本次研究", "Use for research"),
                          systemImage: included.contains(item.id) ? "checkmark.circle.fill" : "circle")
                }.buttonStyle(RoomyButton())
            }
        }
        if !samples.isEmpty {
            Button(t("返回当前研究步骤", "Return to current step")) { desk.show(.research) }.buttonStyle(StudyAction())
        }
    }

    private func find() {
        expanded = nil
        work(t("正在查找原段…", "Searching…")) {
            let found = try await episodes.researchSamples(search)
            try Task.checkCancellation()
            guard available else { return }
            samples = selected + found.filter { !included.contains($0.id) }
            if found.isEmpty { progress = t("未找到原段，请换用更具体的检索词。", "No matches. Try more specific terms.") }
        }
    }

    private func expand(_ item: Episodes.ReadingSample) {
        if expanded == item.id { expanded = nil; return }
        expanded = nil
        work(t("核对来源…", "Checking source…")) {
            guard await episodes.readableSample(item) else {
                included.remove(item.id)
                samples.removeAll { $0.id == item.id }
                throw ResearchFailure(t("来源不可用，请重新查证。", "Source unavailable. Search again."))
            }
            try Task.checkCancellation()
            if available { expanded = item.id }
        }
    }

    private func save() {
        guard available, hasQuestion, desk.archiveID == nil || archive != nil else { return }
        do {
            _ = try episodes.saveStudyFrame(frame)
            saved = true
            progress = t("已保存框架和补充，重新打开时请再确认原段。", "Plan and replies saved. Reconfirm sources when reopening.")
            Task { if available { await catalog.load(episodes) } }
        } catch { progress = t("草稿未能保存，请检查本机存储。", "Could not save the draft. Check device storage.") }
    }

    private func open(_ topic: StudyDesk) {
        guard available, !desk.busy, verified else { return }
        if desk.listing || (frame != ResearchDialogue() && !saved) || !included.isEmpty || desk.archiveID != nil {
            desk.child = topic
        } else {
            desk.studyID = topic.studyID
            desk.frame = topic.frame
            desk.reportPage = .summary
            desk.initialized = false
            desk.archiveID = topic.archiveID
            desk.parentReport = topic.parentReport
            desk.archive = nil
            verified = false
            desk.show(topic.section)
            desk.lookupResult = nil; desk.lookupWords = ""; desk.decisions = []
            search = ""; answer = ""; progress = ""; expanded = nil
            approved = nil; confirmation = false; editing = false
            samples = []; included = []
            Task { await reload() }
        }
    }

    private func next(_ skip: Bool) {
        progress = ""
        answer = ""
        desk.frame.advance(skip: skip)
        guard frame.step == .writing, episodes.studyModelAvailable else { return }
        guard !selected.isEmpty else { progress = t("请先展开原段，选择用于研究的材料。", "Open and select at least one source first."); return }
        guard let model = episodes.assistant.choice else { choosing = true; return }
        approved = model
        confirmation = true
    }

    private func work(_ label: String, _ action: @escaping @MainActor () async throws -> Void) {
        guard available, running == nil, verified, desk.archiveID == nil || archive != nil else { return }
        progress = label
        desk.busy = true
        running = Task { @MainActor in
            defer { running = nil; desk.busy = false }
            do {
                try Task.checkCancellation()
                try await action()
                if progress == label { progress = "" }
            } catch {
                progress = Task.isCancelled ? t("已暂停。", "Paused.") : label + " " + error.localizedDescription
            }
        }
    }

    private func generate() {
        guard let approved, approved == episodes.assistant.choice, available, !selected.isEmpty else {
            progress = t("资料或模型已变化，请重新确认。", "Sources or model changed. Confirm again.")
            return
        }
        guard verified else { return }
        do {
            if let live {
                guard live.frame == frame, live.samples == selected, live.model == approved else { return }
                try episodes.resumeStudy(live, limit:limit)
            } else {
                guard desk.studyID == nil else { return }
                let run = try episodes.startStudy(frame, samples:selected, model:approved, limit:limit, grouped:grouped,joint:grouped && joint,parent:desk.parentReport,policy:selectedPolicy)
                verifiedStudy = run.id
                desk.studyID = run.id
            }
            desk.reportPage = .summary
            desk.show(.report)
            progress = ""
        } catch { progress = error.localizedDescription }
    }

    private func invalidate() {
        running?.cancel()
        verified = false
        verifiedStudy = nil
        desk.archive = nil
        desk.decisions = []
        desk.lookupResult = nil
        desk.picks = []
        desk.showingBasket = false
        expanded = nil; samples = []; included = []; approved = nil
        confirmation = false; progress = ""; answer = ""
        catalog.clear()
    }

    private func reload() async {
        guard available else { return }
        verified = false
        if let studyID = desk.studyID {
            verifiedStudy = nil
            guard let run = episodes.study, studyID == run.id, await run.readable(in:episodes),
                  !Task.isCancelled, available, desk.studyID == studyID else {
                if !Task.isCancelled && available { verified = true }
                return
            }
            if let result = run.archiveID {
                desk.archiveID = result
                desk.parentReport = nil
                desk.studyID = nil
                desk.initialized = false
                samples = []; included = []
            } else {
                verifiedStudy = run.id
                samples = run.samples
                included = Set(run.samples.map(\.id))
                desk.frame = run.frame
                limit = run.limit
                grouped = run.grouped
                joint = run.joint
                reviewMode = switch run.policy {
                case .atomic: "atomic"
                case .convergent: "convergent"
                default: "legacy"
                }
                desk.parentReport = run.parent
            }
        }
        let id = desk.archiveID
        await catalog.load(episodes)
        guard !Task.isCancelled, available, id == desk.archiveID else { return }
        if let id {
            desk.archive = catalog.reports.first { $0.id == id }
            if let archive = desk.archive {
                let entries = try? await episodes.studyDecisions(archive)
                guard !Task.isCancelled, available, desk.archiveID == id else { return }
                desk.decisions = entries ?? []
                if entries == nil { progress = t("未能读取本机判断记录。", "Could not load local decisions.") }
            }
            if let archive = desk.archive, !desk.initialized {
                desk.frame.question = archive.studyTitle
                desk.frame.plan = archive.question.split(separator: "\n").dropFirst().joined(separator: "\n")
                desk.initialized = true
            }
        }
        if desk.listing { showAll = true }
        if let sample = desk.lookupResult, !(await episodes.readableSample(sample)) {
            guard !Task.isCancelled, available, desk.archiveID == id else { return }
            desk.lookupResult = nil
        }
        for sample in desk.picks where !(await episodes.readableSample(sample)) {
            guard !Task.isCancelled, available, desk.archiveID == id else { return }
            desk.picks.removeAll { $0.id == sample.id }
        }
        for sample in samples {
            if await episodes.readableSample(sample) { continue }
            guard !Task.isCancelled, available, desk.archiveID == id else { return }
            if included.contains(sample.id) {
                running?.cancel()
                approved = nil
                confirmation = false
            }
            included.remove(sample.id)
            samples.removeAll { $0.id == sample.id }
            if expanded == sample.id { expanded = nil }
        }
        guard !Task.isCancelled, available, desk.archiveID == id else { return }
        saved = catalog.drafts.contains { $0.dialogue == frame }
        verified = true
        if desk.archive != nil, let detail = desk.pendingDetail {
            desk.pendingDetail = nil
            desk.detail = detail
        }
    }
}
