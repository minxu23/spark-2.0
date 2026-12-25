import SwiftUI

/// The question to the library. It stands on 「概览」, on the page of the question and below an answer.
struct AskBox: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    @Bindable var jobs: LibraryJobs
    let relationIndex: ContentRelationIndex
    /// Goes on from the open answer.
    var continues = false
    @FocusState private var composing: Bool

    private var isEmpty: Bool { jobs.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let ask = jobs.review.ask
        VStack(alignment: .leading, spacing: 10) {
            TextField(continues ? "继续提问" : "向资料库提问", text: $jobs.question, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 17)).lineLimit(1...6).focused($composing)
                .frame(minHeight: 30, alignment: .topLeading).disabled(jobs.review.pending)
                .accessibilityLabel("问题").accessibilityIdentifier("review.question")
            HStack(spacing: 12) {
                Menu {
                    ForEach(ReviewAsk.Scope.allCases.filter { $0 != .chosen || !workspace.selection.isEmpty || ask.scope == .chosen }, id: \.self) { scope in
                        Button(name(scope)) { choose(scope) }
                    }
                } label: {
                    Text(name(ask.scope)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(prefs.accent).frame(minHeight: 28).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize().disabled(jobs.review.pending)
                .accessibilityLabel("范围，" + ask.scope.rawValue).accessibilityIdentifier("review.scope")
                Spacer(minLength: 0)
                // The page of the question has its own button once the materials are there.
                if continues || workspace.reviewPlace != .ask || !workspace.askIsReady {
                    PageButton("继续") { go() }.disabled(isEmpty || jobs.review.pending || ask.searching)
                        .keyboardShortcut(.return, modifiers: .command).accessibilityIdentifier("review.continue")
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(Theme.soft, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(composing ? prefs.signal.opacity(0.55) : .clear).allowsHitTesting(false) }
    }

    private func name(_ scope: ReviewAsk.Scope) -> String {
        scope == .chosen ? "本次复盘，\(workspace.selection.count) 篇" : scope.rawValue
    }

    private func choose(_ scope: ReviewAsk.Scope) {
        guard workspace.reviewPlace == .ask, !continues, !isEmpty else { return jobs.review.ask.open(scope) }
        workspace.ask(in: scope, continuing: jobs.review.ask.continues, relationIndex: relationIndex)
    }

    private func go() {
        workspace.ask(continuing: continues || workspace.reviewPlace == .ask && jobs.review.ask.continues, relationIndex: relationIndex)
    }
}

/// First what would be sent, then the answer with its sources.
struct AskPage: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    @Bindable var jobs: LibraryJobs
    let relationIndex: ContentRelationIndex
    @Binding var position: String?
    @State private var settings = false

    private var review: ReviewRun { jobs.review }
    private var turn: ReviewTurn? { jobs.answer.isEmpty ? nil : jobs.turns.first { $0.id == jobs.activeTurn } }

    var body: some View {
        PageFrame(position: $position) { shape in
            if jobs.answer.isEmpty { question } else { answer }
            if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
        } side: { side }
        // Another page of 「复盘」 may have left the question of a run that is still going on.
        .onAppear { if jobs.answer.isEmpty, !review.pending, review.ask.scope != .chosen, review.ask.found.isEmpty, !workspace.selection.isEmpty, jobs.question.isEmpty { review.ask.open(.chosen) } }
    }

    // MARK: The materials

    @ViewBuilder private var question: some View {
        let ask = review.ask, materials = workspace.askMaterials
        PageTitle("提问")
        AskBox(workspace: workspace, jobs: jobs, relationIndex: relationIndex).padding(.top, 10)
        if jobs.question.isEmpty, materials.isEmpty { prompts }
        if ask.continues {
            Toggle("接续上次回答", isOn: Binding { ask.continues } set: { ask.continues = $0 })
                .font(.system(size: 14)).padding(.top, 12).disabled(review.pending).help("只带入最近六轮的节选")
        }
        if ask.searching {
            ProgressView("正在查找资料").controlSize(.small).padding(.top, 24)
        } else if !materials.isEmpty || !ask.question.isEmpty {
            PageHeading(text: "将发送的资料") {
                Text("\(workspace.askSelection.count) 篇").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            ForEach(materials) { article in
                AskMaterial(workspace: workspace, article: article, reason: ask.reasons[article.id],
                            isOn: Binding { !ask.excluded.contains(article.id) } set: { on in
                                if on { ask.excluded.remove(article.id) } else { ask.excluded.insert(article.id) }
                            }).disabled(review.pending).id(article.id)
            }
            if materials.isEmpty { Text("没有找到相关资料，请换一种问法或范围。").foregroundStyle(Theme.muted).padding(.vertical, 18) }
            else { sending }
        }
        failure
    }

    @ViewBuilder private var sending: some View {
        let ask = review.ask
        let route = ReviewScope.Targets.review(in: jobs, deepResearch: false)
        let research = ReviewScope.Targets.review(in: jobs, deepResearch: true)
        let isReady = workspace.askIsReady && !jobs.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 10) {
            if ask.continues, route.usesCloud || research.usesCloud {
                if let history = workspace.askHistory, !history.isEmpty {
                    Toggle("同时发送最近六轮问答的节选", isOn: Binding { ask.sendsHistory } set: { ask.sendsHistory = $0 }).font(.system(size: 14))
                    if ask.sendsHistory { DisclosureGroup("预览节选") { Text(history).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.font(.system(size: 13)) }
                } else {
                    Text("上次回答用到的资料不全在清单里，这次不带入问答记录。").font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Button { settings = true } label: {
                    Text(model(route)).font(.system(size: 14)).foregroundStyle(Theme.muted).multilineTextAlignment(.leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("设置模型").accessibilityIdentifier("review.model")
                .popover(isPresented: $settings) { Form { ModelPanel(jobs: jobs) }.formStyle(.grouped).frame(width: 520, height: 570) }
                Spacer(minLength: 0)
                if review.pending {
                    ProgressView().controlSize(.small)
                    Text(review.step).font(.system(size: 14)).foregroundStyle(Theme.muted)
                    PageButton("停止") { review.stop() }
                } else {
                    PageLink("只看摘录") { workspace.sendQuestion(model: false, relationIndex: relationIndex) }.disabled(!isReady || workspace.askSelection.isEmpty)
                        .help("在本机列出这些资料的摘录，不使用模型")
                    PageLink("深度研究") { send(research, deep: true) }.disabled(!isReady || workspace.askProblem(research) != nil)
                    PageButton("发送") { send(route) }.disabled(!isReady || workspace.askProblem(route) != nil)
                        .keyboardShortcut(isReady ? KeyboardShortcut(.return, modifiers: .command) : nil).accessibilityIdentifier("review.send")
                }
            }
            if let problem = workspace.askProblem(route) { Text(problem).font(.system(size: 14)).foregroundStyle(Theme.muted) }
        }.padding(.top, 20)
    }

    private func model(_ route: ReviewScope.Targets) -> String {
        guard route.isConfigured else { return "还没有设置模型" }
        let names = orderedUnique([route.planner?.description ?? "", route.response.description])
        return "发送给\(names.joined(separator: "、"))，最多调用 3 次" + (route.usesCloud ? "，可能产生费用" : "")
    }

    private func send(_ route: ReviewScope.Targets, deep: Bool = false) {
        if route.isConfigured { workspace.sendQuestion(deepResearch: deep, relationIndex: relationIndex) } else { settings = true }
    }

    @ViewBuilder private var failure: some View {
        if !review.failure.isEmpty { Text(review.failure).foregroundStyle(.red).textSelection(.enabled).padding(.top, 14).accessibilityIdentifier("review.failure") }
    }

    private var prompts: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeading("提问示例")
            ForEach(["最近读过的资料有哪些共同主题？", "这些观点有哪些分歧，证据在哪里？", "哪些问题还需要进一步核实？"], id: \.self) { prompt in
                ColumnLine(title: prompt) { _ = AssistantBox.fillExample(prompt, in: $jobs.question) }
            }
        }
    }

    // MARK: The answer

    private var ids: [String] { turn?.sources ?? jobs.sources.map(\.id) }

    /// The numbers of a source as the answer writes them, with the paragraph that each of them means.
    private func citations(_ index: Int) -> [(String, EvidenceAnchor?)] {
        turn?.citations(index).sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending } ?? [(String(index + 1), nil)]
    }

    private func open(_ id: String, _ anchor: EvidenceAnchor?) {
        guard let article = workspace.articles.first(where: { $0.id == id }) else { return }
        if let place = anchor?.locate(in: article) { workspace.cite(article, place) } else { workspace.open(article) }
    }

    @ViewBuilder private var answer: some View {
        let dialogue = turn?.dialogue ?? (question: nil, answer: jobs.answer)
        let ids = ids
        let places = Dictionary(ids.indices.flatMap { index in
            [(String(index + 1), (ids[index], citations(index).first?.1))] + citations(index).map { ($0.0, (ids[index], $0.1)) }
        }) { _, last in last }
        Text(dialogue.question ?? "提问").font(.system(size: 28, weight: .bold)).lineSpacing(6).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 6).accessibilityAddTraits(.isHeader)
        Text("\(ids.count) 篇资料").font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 8).padding(.bottom, 24)
        CitedText(dialogue.answer, numbers: Set(places.keys)) { number in
            if let place = places[number] { open(place.0, place.1) }
        }
        HStack(spacing: 10) {
            PageButton("保存为报告") { workspace.makeReport(ReportDraft(.picked, picked: ids, turn: turn)) }.accessibilityIdentifier("review.answer.save")
            PageButton("重新选择资料") { workspace.reviseQuestion() }
        }.disabled(review.pending || turn == nil).padding(.top, 28)
        PageHeading("继续提问")
        AskBox(workspace: workspace, jobs: jobs, relationIndex: relationIndex, continues: true).padding(.top, 8)
        failure
    }

    // MARK: The right column

    @ViewBuilder private var side: some View {
        if !jobs.answer.isEmpty { sources; ColumnRule() }
        ColumnHeading(text: "最近提问") {
            if !jobs.answer.isEmpty || !jobs.question.isEmpty { PageLink("新提问") { workspace.newQuestion() }.disabled(review.pending) }
        }
        ForEach(jobs.turns) { turn in
            Button { workspace.open(turn) } label: {
                Text(turn.dialogue.question ?? turn.text.components(separatedBy: "\n").first ?? "").font(.system(size: 14)).lineSpacing(3).lineLimit(2)
                    .foregroundStyle(turn.id == self.turn?.id ? prefs.accent : Theme.ink)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(review.pending)
        }
        if jobs.turns.isEmpty { Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        if jobs.answer.isEmpty {
            ColumnRule()
            Toggle("自动补充关联资料", isOn: $jobs.discoversRelated).font(.system(size: 13)).disabled(review.pending).help("查找时最多补充 2 篇有关联的资料")
        }
    }

    @ViewBuilder private var sources: some View {
        ColumnHeading("出处")
        let ids = ids
        ForEach(ids.indices, id: \.self) { index in
            if let article = workspace.articles.first(where: { $0.id == ids[index] }) {
                if let reason = turn?.relationReasons?[article.id] { Text("补充，" + reason).font(.system(size: 12.5)).foregroundStyle(Theme.muted).padding(.top, 8) }
                let links = citations(index)
                ForEach(links.indices, id: \.self) { entry in
                    let (number, anchor) = links[entry]
                    let detail = anchor.map { $0.locate(in: article) == nil ? "段落已变化，打开全文核对" : $0.preview } ?? ArticleLine.facts(article, date: false)
                    SourceLine(number: number, title: article.title, detail: detail) { open(article.id, anchor) }
                }
            } else { SourceLine(number: String(index + 1), title: "原资料已不在当前库中", detail: "") {}.disabled(true) }
        }
    }
}

/// A source in the right column, under its number.
struct SourceLine: View {
    @Environment(ReaderPreferences.self) private var prefs
    let number: String
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(number).font(.system(size: 13).monospacedDigit()).foregroundStyle(prefs.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold)).lineSpacing(3).lineLimit(3).foregroundStyle(hovered ? prefs.accent : Theme.ink)
                    if !detail.isEmpty { Text(detail).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(2) }
                }
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.accessibilityLabel("出处 \(number)，\(title)")
    }
}

/// An article that can be taken out of what is sent.
private struct AskMaterial: View {
    let workspace: Workspace
    let article: Article
    let reason: String?
    @Binding var isOn: Bool

    var body: some View {
        let permission = ReviewPermission.forArticle(article, localLibrary: true)
        VStack(alignment: .leading, spacing: 6) {
            MaterialToggle(article: article, note: permission == .modelAllowed ? reason.map { "补充，" + $0 } : permission == .readOnly ? "仅阅读，不会发送" : "只能在本机使用",
                           isOn: permission == .readOnly ? .constant(false) : $isOn).disabled(permission == .readOnly)
            if isOn, permission != .readOnly {
                DisclosureGroup("预览") {
                    let material = ReviewScope.Material(article, localLibrary: true, excerpts: workspace.extracts(article))
                    VStack(alignment: .leading, spacing: 7) {
                        if !material.summary.isEmpty { Text(material.summary) }
                        if let first = material.paragraphs.first(where: { !$0.isEmpty && Article.localHeading($0) == nil }) { Text(String(first.prefix(380))).textSelection(.enabled) }
                        if !material.notes.isEmpty { Text("批注节选：" + material.notes).textSelection(.enabled) }
                        Text("从正文挑选与问题有关的段落，每篇最多约 1,850 字。").foregroundStyle(Theme.muted)
                        PageLink("打开原文") { workspace.open(article) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }.font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.leading, 26)
            }
        }.padding(.bottom, 12).overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }
}

struct MaterialToggle: View {
    let article: Article
    var note: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(article.title).font(.system(size: 15.5, weight: .semibold))
                Text([ArticleLine.facts(article), note ?? ""].filter { !$0.isEmpty }.joined(separator: "　")).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }.multilineTextAlignment(.leading).padding(.leading, 6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.toggleStyle(.checkbox).padding(.top, 12)
    }
}

// MARK: The sample library

struct SampleAskBox: View {
    @Bindable var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("向资料库提问", text: $workspace.discussionDraft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 17)).lineLimit(1...6).frame(minHeight: 30, alignment: .topLeading)
                .accessibilityLabel("问题").accessibilityIdentifier("review.question")
            HStack {
                Text("示例资料").font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                Spacer()
                if workspace.reviewPlace != .ask {
                    PageButton("继续") { workspace.show(.ask) }
                        .disabled(workspace.discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.frame(minHeight: 28)
        }
        .padding(.horizontal, 18).padding(.vertical, 14).background(Theme.soft, in: .rect(cornerRadius: 14))
    }
}

struct SampleAskPage: View {
    let workspace: Workspace
    @Binding var position: String?
    @State private var excluded = Set<String>()

    private var materials: [Article] { workspace.previewMaterials }
    private var answer: SampleReviewAnswer? { workspace.sampleReview[workspace.continuing] }

    var body: some View {
        PageFrame(position: $position) { shape in
            if let answer {
                Text(answer.question).font(.system(size: 28, weight: .bold)).lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6).accessibilityAddTraits(.isHeader)
                Text("\(answer.sources.count) 篇资料，示例回答").font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 8).padding(.bottom, 24)
                CitedText(answer.text, numbers: Set(answer.sources.indices.map { String($0 + 1) })) { number in
                    if let index = Int(number), answer.sources.indices.contains(index - 1) { workspace.open(answer.sources[index - 1]) }
                }
                HStack(spacing: 10) {
                    PageButton("保存为报告") { workspace.saveSampleReview(answer) }
                    PageButton("重新选择资料") {
                        workspace.discussionDraft = answer.question
                        workspace.sampleReview[workspace.continuing] = nil
                    }
                }.padding(.top, 28)
            } else { question }
            if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
        } side: { side }
    }

    @ViewBuilder private var question: some View {
        let chosen = materials.filter { !excluded.contains($0.id) }
        PageTitle("提问")
        if workspace.continuing, let original = workspace.articles.first(where: { $0.id == "hypothesis" }) {
            PageStatus(text: "接续 12 月 8 日的复盘") { PageLink(original.title) { workspace.open(original) } }
        }
        SampleAskBox(workspace: workspace).padding(.top, 10)
        PageHeading(text: "将发送的资料") { Text("\(chosen.count) 篇").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        ForEach(materials) { article in
            MaterialToggle(article: article, note: ReviewPermission.forArticle(article, localLibrary: false) == .localOnly ? "只能在本机使用" : nil,
                           isOn: Binding { !excluded.contains(article.id) } set: { if $0 { excluded.remove(article.id) } else { excluded.insert(article.id) } })
                .padding(.bottom, 12).overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        }
        HStack {
            Text("示例在本机生成，不会发送").font(.system(size: 14)).foregroundStyle(Theme.muted)
            Spacer()
            PageButton("生成示例") {
                let typed = workspace.discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = chosen.enumerated().map { $0.element.summary + "[\($0.offset + 1)]" }.joined(separator: "\n\n")
                workspace.sampleReview[workspace.continuing] = .init(question: typed.isEmpty ? "这些资料各提供了什么线索？" : typed, text: text, sources: chosen)
                workspace.discussionDraft = ""
            }.disabled(chosen.isEmpty).accessibilityIdentifier("review.send")
        }.padding(.top, 20)
    }

    @ViewBuilder private var side: some View {
        if let answer {
            ColumnHeading("出处")
            ForEach(answer.sources.indices, id: \.self) { index in
                let article = answer.sources[index]
                SourceLine(number: String(index + 1), title: article.title, detail: ArticleLine.facts(article, date: false)) { workspace.open(article) }
            }
        } else {
            ColumnHeading("最近提问")
            Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted)
        }
    }
}
