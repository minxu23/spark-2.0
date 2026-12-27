import SparkCore
import SparkMobile
import SwiftUI

/// What stands on one of the blue cards.
private struct BlueCard: Identifiable {
    let id, label, aside: String
    var title: String
    let lines: [String]
}

/// 「最近关注」 at the top of 「研究项目」: up to three blue cards like the one of 「读书笔记」, one for 「机构观点」, or why there are none.
/// It is one row of the list. `open` shows the page of a topic, `FocusPage`.
struct RecentFocusRow: View {
    let open: (String) -> Void
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var isSetting = false
    @State private var isSpending = false
    @State private var shown: String?
    @State private var width: CGFloat = 0

    var body: some View {
        let all = deck
        VStack(spacing: 10) {
            if !all.isEmpty { cards(all) }
            footer()
            cost
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task { await update() }
        .onChange(of: phase) { if phase == .active { Task { await update() } } }
        .sheet(isPresented: $isSetting) { FocusSettings() }
        .sheet(isPresented: $isSpending) { SpendingSheet() }
        // It reaches to the edges, so that the next card peeks in.
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
    }

    private func update() async {
        await session.updateFocus()
        await session.updateOrgViews()
    }

    private var deck: [BlueCard] {
        var all = session.focusTopics.map { BlueCard(id: $0.name, label: "最近关注", aside: "读过\($0.read)篇", title: $0.name, lines: $0.lines.map(\.text)) }
        let orgs = session.followedOrgs
        if !orgs.isEmpty {
            // The institutions take turns.
            var lines = [String]()
            for index in 0..<3 {
                for org in orgs where org.changes.indices.contains(index) && lines.count < 3 { lines.append("\(org.name)：\(org.changes[index].summary.trimmingCharacters(in: CharacterSet(charactersIn: "。")))。") }
            }
            let count = orgs.reduce(0) { $0 + $1.changes.count }
            // A check that did not work must not look like a quiet week.
            if lines.isEmpty {
                lines = [orgs.compactMap(\.problem).first ?? session.orgViews.step
                    ?? (orgs.contains { $0.checked != nil } ? "还没有发现说法变化，每周检查一次。" : "还没有检查，每周检查一次。")]
            }
            all.append(BlueCard(id: OrgPage.name, label: "定期跟踪", aside: count > 0 ? "\(count)处变化" : "", title: OrgPage.name, lines: lines))
        }
        return all
    }

    @ViewBuilder private func cards(_ all: [BlueCard]) -> some View {
        let isWide = width >= 880
        if isWide && all.count <= 3 {
            // Side by side on a wide window.
            HStack(alignment: .top, spacing: 12) { ForEach(all) { card($0) } }
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 21)
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(all) { one in
                        if isWide { card(one).frame(width: max(240, (width - 21 - 3 * 12) / 3.2)) } else { card(one).containerRelativeFrame(.horizontal) }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned).scrollPosition(id: $shown).scrollIndicators(.hidden)
            .contentMargins(.horizontal, 21, for: .scrollContent)
            if !isWide && all.count > 1 {
                HStack(spacing: 8) {
                    ForEach(all) { one in
                        let isShown = one.id == (shown ?? all.first?.id)
                        Circle().fill(Color.tone(isShown ? .accent : .muted).opacity(isShown ? 1 : 0.35)).frame(width: 6, height: 6)
                    }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func card(_ one: BlueCard) -> some View {
        Button { open(one.id) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(simplified: one.label)
                    Spacer()
                    Text(verbatim: one.aside)
                }
                .font(.footnote).foregroundStyle(.white.opacity(0.74))
                Text(simplified: one.title).font(.title2.weight(.bold)).padding(.top, 14)
                ForEach(Array(one.lines.enumerated()), id: \.offset) { line in
                    Text(simplified: line.element).font(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white).multilineTextAlignment(.leading)
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: 212, maxHeight: .infinity, alignment: .topLeading)
            .background { ZStack { Color.noteCard; TopLight() }.clipShape(RoundedRectangle(cornerRadius: BlueTopMeasure.radius, style: .continuous)) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func footer() -> some View {
        switch session.focusStatus {
        case .off:
            Note(text: "打开「最近关注」后，从你近两周读过和剪藏的文章里认出最多三个主题。", action: ("打开…", { isSetting = true })).padding(.horizontal, 21)
        case .needsModel:
            Note(text: "「最近关注」要用模型。请到「我的」里的「助手与模型」选好。", action: ("「最近关注」设置", { isSetting = true })).padding(.horizontal, 21)
        case .needsSpending:
            Note(text: "要先打开「联网与花费」并确认每日上限。", action: ("「联网与花费」", { isSpending = true })).padding(.horizontal, 21)
        case .working(let step):
            HStack(spacing: 8) {
                ProgressView()
                Text(simplified: step).font(.footnote).foregroundStyle(Color.tone(.muted))
            }
        case .failed(let problem):
            Note(text: problem, action: ("重试", { session.retryFocus() })).padding(.horizontal, 21)
            settingsButton
        case .tooFew:
            Note(text: "近两周读过和剪藏的文章里，还认不出常看的主题。", action: ("「最近关注」设置", { isSetting = true })).padding(.horizontal, 21)
        case .ready:
            settingsButton
        }
    }

    /// What today cost, where something may cost.
    @ViewBuilder private var cost: some View {
        if session.spending.isOn, session.recentFocus.isOn || !session.followedOrgs.isEmpty {
            Button(session.spending.words()) { isSpending = true }
                .buttonStyle(.plain).font(.footnote).foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.center)
                .frame(minHeight: 44).contentShape(.rect).padding(.horizontal, 21)
        }
    }

    private var settingsButton: some View {
        Button("「最近关注」设置") { isSetting = true }
            .buttonStyle(.plain).font(.footnote).foregroundStyle(Color.tone(.muted)).frame(minHeight: 44).contentShape(.rect)
    }
}

private struct FocusSettings: View {
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("最近关注", isOn: Binding(get: { session.recentFocus.isOn }, set: { session.setFocus(on: $0) })).toggleStyle(.palette)
                } footer: {
                    Text(simplified: "每天最多认一次。近两周读过和剪藏的文章的标题、开头和你的划线，会发给你在「助手与模型」里为今日简报选的模型。联网搜索只给主题名和关键词。费用记在你的密钥上。关掉后，认出的主题会清除。")
                }
                Section {
                    NavigationLink("联网与花费") { SpendingPage() }
                } footer: {
                    Text(simplified: (session.spending.isOn ? session.spending.words() : "打开后才会运行。") + (session.focusModel == nil || session.focusCanSearch ? "" : "现在的模型服务没有联网搜索，换成Anthropic或OpenRouter后才能查网上的近况。"))
                }
                if session.recentFocus.isOn {
                    Section {
                        Picker("GitHub项目", selection: Binding(get: { session.recentFocus.order }, set: { session.recentFocus.order = $0 })) {
                            ForEach(ProjectOrder.allCases) { Text(simplified: $0.title).tag($0) }
                        }
                    } footer: {
                        Text(simplified: "涨得快：三个月内新建的，按平均每天涨的星数。新项目总星数多：三个月内新建的，按总星数。成熟常用：不限新旧、近三个月还在更新的，按总星数。下次更新时生效。")
                    }
                    if !session.recentFocus.dropped.isEmpty {
                        Section("不关注的主题") {
                            ForEach(session.recentFocus.dropped, id: \.self) { name in
                                HStack {
                                    Text(simplified: name)
                                    Spacer()
                                    Button("恢复") { session.recentFocus.restore(name) }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
            }
            .smallTitle("最近关注")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .onAppear { session.openOrgViews() }
    }
}

/// The page behind a card: one topic, or what the followed institutions changed.
struct FocusPage: View {
    let name: String

    var body: some View {
        if name == OrgPage.name { OrgPage() } else { TopicPage(name: name) }
    }
}

/// One topic: the changes with their sources, a first judgement and new projects on GitHub.
private struct TopicPage: View {
    let name: String
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var opened: ReaderPage?
    @State private var isGone = false

    var body: some View {
        List {
            if let topic = session.focusTopics.first(where: { $0.name == name }) {
                Text(simplified: "近两周读过\(topic.read)篇，剪藏\(topic.clipped)篇" + (topic.words.isEmpty ? "" : "，常出现：" + topic.words.joined(separator: "、")))
                    .lettered(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
                card("近期变化", session.recentFocus.made.map { $0.syncWords + "更新" } ?? "") {
                    ForEach(topic.lines) { line in
                        if line.id != topic.lines.first?.id { rule }
                        Button { follow(line) } label: {
                            row(line.text, line.date.isEmpty ? line.source : "\(line.source)，\(line.date)")
                        }
                        .buttonStyle(.plain)
                    }
                }
                if !topic.judgement.isEmpty {
                    card("初步判断", "由智能体写") {
                        Text(simplified: topic.judgement).font(.callout).foregroundStyle(Color.tone(.ink))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
                    }
                }
                card("GitHub上的新项目", "") {
                    if topic.projects.isEmpty {
                        Text(simplified: session.recentFocus.fromWeb ? "没有查到近期出圈的项目。" : "没有联网查。").font(.callout).foregroundStyle(Color.tone(.muted))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
                    }
                    ForEach(topic.projects) { project in
                        if project.id != topic.projects.first?.id { rule }
                        Button { openURL(project.link) } label: { row(project.name, project.about) }.buttonStyle(.plain)
                    }
                }
                Button("不关注这个") {
                    session.recentFocus.drop(name)
                    dismiss()
                }
                .buttonStyle(.plain).font(.callout).foregroundStyle(Color.tone(.muted))
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect).plainRow()
            } else {
                Note(text: "主题不可用。").plainRow()
            }
        }
        .pageList().centred().solidTop().smallTitle(name).subPage()
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .alert("这篇文章已经不在了。", isPresented: $isGone) {}
    }

    private func follow(_ line: FocusTopic.Line) {
        if let link = line.link { openURL(link) }
        if let article = line.article {
            Task {
                opened = await session.focusPage(article)
                isGone = opened == nil
            }
        }
    }

    /// One part of the page on a card of its own, as a row of the list.
    private func card(_ title: String, _ aside: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(simplified: title).font(.headline).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text(simplified: aside).lettered(.meta).foregroundStyle(Color.tone(.muted))
            }
            .frame(minHeight: 46)
            content()
        }
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .listRowInsets(EdgeInsets(top: 6, leading: BlueTopMeasure.margin, bottom: 6, trailing: BlueTopMeasure.margin))
        .listRowSeparator(.hidden).listRowBackground(PageRowGround())
    }

    private var rule: some View { Rectangle().fill(Color.tone(.rule)).frame(height: 1) }

    private func row(_ title: String, _ about: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(simplified: title).font(.body).foregroundStyle(Color.tone(.ink))
            if !about.isEmpty { Text(simplified: about).lettered(.meta).foregroundStyle(Color.tone(.muted)) }
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).contentShape(.rect)
    }
}

/// 「机构观点」: by institution, each change with what was said before above what is said now.
private struct OrgPage: View {
    static let name = "机构观点"

    @Environment(MobileSession.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var opened: ReaderPage?
    @State private var isGone = false
    @State private var width: CGFloat = 0

    var body: some View {
        List {
            let orgs = session.followedOrgs
            if let step = session.orgViews.step {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(simplified: step).lettered(.meta).foregroundStyle(Color.tone(.muted))
                }
                .plainRow()
            }
            if orgs.isEmpty { Note(text: "还没有跟踪的机构").plainRow() }
            ForEach(orgs) { org in
                Section {
                    if let problem = org.problem {
                        Note(text: problem, action: ("重试", {
                            session.orgViews.retry(org.id)
                            Task { await session.updateOrgViews() }
                        })).plainRow()
                    } else if org.changes.isEmpty {
                        Text(simplified: org.checked == nil ? "还没有检查" : "还没有发现说法变化").font(.callout).foregroundStyle(Color.tone(.muted)).linedRow(isLast: true)
                    }
                    if !org.changes.isEmpty {
                        // Two columns on a wide window.
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: width >= 620 ? 2 : 1), spacing: 12) {
                            ForEach(org.changes) { card($0) }
                        }
                        .plainRow()
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(simplified: org.name).lettered(.section).foregroundStyle(Color.tone(.ink))
                        Spacer()
                        if !org.changes.isEmpty { Text(verbatim: "\(org.changes.count)处变化").lettered(.meta).foregroundStyle(Color.tone(.muted)) }
                    }
                    .textCase(nil)
                }
            }
            Text("每周检查一次，只列前后说法不同的地方，并写明是谁说的。这些机构可能投资了相关公司，看法会偏向自己。")
                .lettered(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .pageList().centred().solidTop().smallTitle(Self.name).subPage()
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .alert("这篇文章已经不在了。", isPresented: $isGone) {}
        .task { await session.updateOrgViews() }
    }

    private func card(_ change: OrgChange) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(simplified: change.who).font(.body.weight(.semibold)).foregroundStyle(Color.tone(.ink))
                Spacer()
                Text(simplified: change.kind).lettered(.meta).foregroundStyle(Color.tone(.muted))
            }
            said(change.kind == OrgChange.split ? "一说" : "以前", change.before)
            said(change.kind == OrgChange.split ? "另说" : "现在", change.after)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func said(_ label: String, _ one: OrgChange.Said) -> some View {
        Button {
            if let link = one.link { openURL(link) }
            if let article = one.article {
                Task {
                    opened = await session.focusPage(article)
                    isGone = opened == nil
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(simplified: label).lettered(.meta).foregroundStyle(Color.tone(.muted))
                VStack(alignment: .leading, spacing: 2) {
                    Text(simplified: one.text).font(.callout).foregroundStyle(Color.tone(.ink))
                    Text(simplified: one.date.isEmpty ? one.source : "\(one.source)，\(one.date)").lettered(.meta).foregroundStyle(Color.tone(.muted))
                }
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 「跟踪的机构」, from the plus of 「研究项目」. None is there until the person adds it.
struct OrgSheet: View {
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var problem: String?
    @State private var removed: Org?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(session.followedOrgs) { org in
                        HStack {
                            Text(simplified: org.name)
                            Spacer()
                            Button("移除") {
                                removed = org
                                session.orgViews.remove(org.id)
                            }
                            .buttonStyle(.borderless).accessibilityLabel("不再跟踪\(org.name)")
                        }
                    }
                    if let removed {
                        Button("撤销移除「\(removed.name)」") {
                            session.orgViews.restore(removed)
                            self.removed = nil
                        }
                    }
                    TextField("机构名称或网址", text: $typed).submitLabel(.done).onSubmit(add)
                    Button("添加", action: add).disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text(simplified: problem ?? "每周检查一次。资料库里提到这家机构的文章会发给你为今日简报选的模型比较前后说法，费用记在你的密钥上。还会联网搜索它的名称。要先打开「联网与花费」，花费算在每日上限里。")
                }
            }
            .smallTitle("跟踪的机构")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .onAppear { session.openOrgViews() }
    }

    private func add() {
        problem = session.addOrg(typed)
        if problem == nil { typed = "" }
    }
}
