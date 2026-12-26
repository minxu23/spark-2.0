import SparkCore
import SparkMobile
import SwiftUI

/// 「最近关注」 at the top of 「研究项目」: up to three blue cards like the one of 「读书笔记」, or why there are none.
/// It is one row of the list. `open` shows the page of a topic, `FocusPage`.
struct RecentFocusRow: View {
    let open: (String) -> Void
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var isSetting = false
    @State private var shown: String?
    @State private var width: CGFloat = 0

    var body: some View {
        let topics = session.focusTopics
        VStack(spacing: 10) {
            if !topics.isEmpty { cards(topics) }
            footer()
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task { await session.updateFocus() }
        .onChange(of: phase) { if phase == .active { Task { await session.updateFocus() } } }
        .sheet(isPresented: $isSetting) { FocusSettings() }
        // It reaches to the edges, so that the next card peeks in.
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
    }

    @ViewBuilder private func cards(_ topics: [FocusTopic]) -> some View {
        if width >= 880 {
            // Side by side on a wide window.
            HStack(alignment: .top, spacing: 12) { ForEach(topics) { card($0) } }
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 21)
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(topics) { topic in card(topic).containerRelativeFrame(.horizontal) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned).scrollPosition(id: $shown).scrollIndicators(.hidden)
            .contentMargins(.horizontal, 21, for: .scrollContent)
            if topics.count > 1 {
                HStack(spacing: 8) {
                    ForEach(topics) { topic in
                        Circle().fill(Color.tone(topic.id == (shown ?? topics.first?.id) ? .accent : .muted).opacity(topic.id == (shown ?? topics.first?.id) ? 1 : 0.35))
                            .frame(width: 6, height: 6)
                    }
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func card(_ topic: FocusTopic) -> some View {
        Button { open(topic.name) } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("最近关注")
                    Spacer()
                    Text(verbatim: "读过\(topic.read)篇")
                }
                .font(.footnote).foregroundStyle(.white.opacity(0.74))
                Text(simplified: topic.name).font(.title2.weight(.bold)).padding(.top, 14)
                ForEach(topic.lines) { line in
                    Text(simplified: line.text).font(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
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
                    Text(simplified: "每天最多认一次。近两周读过和剪藏的文章的标题、开头和你的划线，会发给你在「助手与模型」里为今日简报选的模型，费用记在你的密钥上。关掉后，认出的主题会清除。")
                }
                if session.recentFocus.isOn {
                    Section {
                        Toggle("联网查近况", isOn: Binding(get: { session.recentFocus.usesWeb }, set: { session.setFocus(web: $0) }))
                            .toggleStyle(.palette).disabled(!session.focusCanSearch && !session.recentFocus.usesWeb)
                    } footer: {
                        Text(simplified: session.focusCanSearch
                             ? "用所选模型服务自带的联网搜索和GitHub搜索。搜索时只给主题名和关键词，不给文章内容。搜索另外收费：按标价估算，Sonnet一天约0.2到0.5美元。"
                             : "现在的模型服务没有联网搜索。换成Anthropic或OpenRouter后可以打开。")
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
        .onAppear { session.openFocus() }
    }
}

/// One topic: the changes with their sources, a first judgement and new projects on GitHub.
struct FocusPage: View {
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
