import SparkCore
import SparkMobile
import SwiftUI

/// Questions about one article or about the whole library, as in Spark 1.0 (`DiscussView.swift`).
struct DiscussionView: View {
    @Bindable var discussion: Discussion
    var answered: ((String) -> Void)? = nil
    @State private var clearing = false
    @State private var placed = false
    @State private var choosing = false
    @State private var opened: ReaderPage?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private var isLibrary: Bool { if case .article = discussion.subject { false } else { true } }
    private var topic: String? { if case .tag(let name) = discussion.subject { name } else { nil } }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if discussion.turns.isEmpty, discussion.asking == nil { Text(simplified: hint).foregroundStyle(Color.tone(.muted)) }
                    ForEach(discussion.turns) { turn in
                        TurnView(turn: turn) { opened = discussion.page($0.id, title: $0.title) }.id(turn.id)
                    }
                    if let asking = discussion.asking { Text(simplified: asking).font(.rowTitle).foregroundStyle(Color.tone(.ink)) }
                    VStack(alignment: .leading, spacing: 12) {
                        if !discussion.status.isEmpty {
                            HStack(spacing: 10) {
                                if discussion.asking != nil { ProgressView() }
                                Text(simplified: discussion.status).foregroundStyle(Color.tone(.muted))
                                Spacer(minLength: 0)
                                if discussion.asking != nil { Button("停止", action: discussion.stop).buttonStyle(RoomyButton()) }
                                if let report = discussion.report { Button("打开") { opened = discussion.page(report, title: "") }.buttonStyle(RoomyButton()) }
                            }
                        }
                        if let problem = discussion.problem { Note(text: problem) }
                    }
                    .id("status")
                }
                .font(.callout)
                .frame(maxWidth: 666, alignment: .leading).padding(21).frame(maxWidth: .infinity)
            }
            .onChange(of: discussion.turns.count) {
                guard $1 > $0, let last = discussion.turns.last else { return }
                withAnimation(still ? nil : .default) { reader.scrollTo(last.id, anchor: .top) }
            }
            .onChange(of: discussion.asking) { if $1 != nil { showStatus(reader) } }
            // What became of a tap stands below a long answer.
            .onChange(of: discussion.news) { showStatus(reader) }
            .onAppear {
                // Whoever comes back from a source goes on where they were.
                guard !placed else { return }
                placed = true
                if discussion.asking != nil || discussion.problem != nil { reader.scrollTo("status", anchor: .bottom) } else if let last = discussion.turns.last { reader.scrollTo(last.id, anchor: .top) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.tone(.paper).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { entry }
        .smallTitle(topic.map { "讨论：" + $0 } ?? (isLibrary ? "讨论" : "追问")).solidTop()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !discussion.turns.isEmpty {
                    Button(isLibrary ? "存成复盘" : "存进本文") { Task {
                        await discussion.keep()
                        AccessibilityNotification.Announcement(discussion.problem ?? discussion.status).post()
                    } }.disabled(!discussion.canKeep)
                    Button("重新开始", systemImage: "arrow.counterclockwise") { clearing = true }.disabled(discussion.isBusy)
                }
            }
        }
        .confirmationDialog("清空这次对话？", isPresented: $clearing, titleVisibility: .visible) {
            Button("清空", role: .destructive) { Task { await discussion.clear() } }
        } message: {
            let left = discussion.turns.count - discussion.kept
            Text(left > 0 ? "有\(left)组问答还没有存，清空后找不回来。" : "存过的内容不受影响。")
        }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .sheet(isPresented: $choosing) { ModelSheet(assistant: discussion.assistant) { send() } }
        .task { await discussion.load() }
    }

    private func showStatus(_ reader: ScrollViewProxy) { withAnimation(still ? nil : .default) { reader.scrollTo("status", anchor: .bottom) } }

    private var hint: String {
        isLibrary ? (topic.map { "只在「\($0)」这个主题下的文章里找，再回答。" } ?? "在资料库里找相关的内容，再回答。") + "回答里的 [编号] 对应下面列出的出处，点出处打开原文。每个问题会问两次模型：先定检索词，再根据找到的内容回答，最多用\(Discussion.mostTexts)篇的片段；问「有哪些」时，最多用 \(Discussion.mostTitles) 篇的标题、来源和一句摘要。片段里可能有你的划线和笔记，之前的问答也可能带上。对话只存在这台设备上。"
            : "根据这一篇的内容回答。每个问题都会把正文发给模型，也可能带上之前的问答；对复盘追问时，还会带上它用到的原文。对话只存在这台设备上，点「存进本文」才写到文章末尾。"
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 12) {
                TextField("输入问题", text: $discussion.draft, axis: .vertical).lineLimit(1...4).focused($focused).disabled(discussion.isBusy)
                    .padding(.horizontal, 12).padding(.vertical, 11)
                    .background(Color.tone(.paper), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Button("发送") { if discussion.assistant.choice == nil { choosing = true } else { send() } }
                    .buttonStyle(RoomyButton()).fontWeight(.semibold)
                    .disabled(discussion.isBusy || discussion.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text(simplified: discussion.assistant.choice.map { "发给 \($0.model)，可能产生费用。" } ?? "还没有选模型，发送前先选一个。").font(.meta).foregroundStyle(Color.tone(.muted))
        }
        .foregroundStyle(Color.tone(.ink))
        .frame(maxWidth: 666).padding(.horizontal, 21).padding(.vertical, 10).frame(maxWidth: .infinity)
        .background(Color.tone(.bar).ignoresSafeArea())
    }

    private func send() {
        focused = false
        // Who looks at something else for a moment should not lose an answer that is paid for.
        let app = UIApplication.shared
        var time = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor @Sendable () -> Void = { if time != .invalid { app.endBackgroundTask(time); time = .invalid } }
        time = app.beginBackgroundTask(expirationHandler: end)
        Task {
            let question = discussion.draft
            let isAnswered = await discussion.ask(question)
            if isAnswered { answered?(question) }
            // That an answer could not be stored matters more than that it came.
            if let words = discussion.problem ?? (isAnswered ? "回答写好了" : nil) { AccessibilityNotification.Announcement(words).post() }
            end()
        }
    }
}

struct TurnView: View {
    let turn: Discussion.Turn
    /// False where the question stands above it already.
    var showsQuestion = true
    let open: (Discussion.Source) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsQuestion { Text(simplified: turn.question).font(.rowTitle).textSelection(.enabled).accessibilityAddTraits(.isHeader) }
            AnswerView(text: turn.answer)
            if !turn.remark.isEmpty { Text(simplified: turn.remark).font(.meta).foregroundStyle(Color.tone(.muted)) }
            if !turn.sources.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("出处").font(.meta.weight(.semibold)).foregroundStyle(Color.tone(.muted))
                    ForEach(turn.sources) { source in
                        Button { open(source) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("[\(source.number)]").monospacedDigit().foregroundStyle(Color.tone(.muted))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(simplified: source.title)
                                    Text(simplified: source.about).font(.meta).foregroundStyle(Color.tone(.muted))
                                }
                                .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityHint("打开这一篇")
                    }
                }
            }
            Color.tone(.rule).frame(height: 1).accessibilityHidden(true)
        }
        .foregroundStyle(Color.tone(.ink))
    }
}

/// An answer of a model. It is no article, so nothing in it can be marked, and no picture is loaded.
private struct AnswerView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { ForEach(ArticleBlock.parse(text)) { AnswerBlock(block: $0) } }.textSelection(.enabled)
    }
}

private struct AnswerBlock: View {
    let block: ArticleBlock

    var body: some View {
        switch block.kind {
        case .heading(_, let text): words(text).fontWeight(.semibold).padding(.top, 6)
        case .paragraph(let text): words(text)
        case .item(let text, let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).foregroundStyle(Color.tone(.muted)).monospacedDigit()
                words(text)
            }
            .padding(.leading, Double(depth) * 18)
        case .quote(let blocks):
            VStack(alignment: .leading, spacing: 8) { ForEach(blocks) { AnyView(AnswerBlock(block: $0)) } }
                .padding(.leading, 14).overlay(alignment: .leading) { Rectangle().fill(Color.tone(.rule)).frame(width: 2) }
        case .code(let text), .formula(let text):
            ScrollView(.horizontal, showsIndicators: false) { Text(verbatim: text).font(.system(.footnote, design: .monospaced)).padding(12) }
                .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .table(let header, let rows):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    words(row.enumerated().map { ($0.offset < header.count && !header[$0.offset].isEmpty ? header[$0.offset] + "：" : "") + $0.element }.joined(separator: "；"))
                }
            }
        case .image(let alt, _): words(alt)
        case .rule: Color.tone(.rule).frame(height: 1)
        case .footnote(let label, let text): words(label + " " + text).font(.meta)
        }
    }

    private func words(_ text: String) -> Text {
        var words = ArticleText.inline(text)
        // A sheet does not know the language of the app.
        words.languageIdentifier = "zh-Hans"
        return Text(words)
    }
}

/// Lets the person choose a model on the way to something that needs one.
struct ModelSheet: View {
    let assistant: Assistant
    let chosen: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AssistantView(assistant: assistant) {
                dismiss()
                chosen()
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
