import SparkCore
import SparkMobile
import SwiftUI

/// Where the person asks something or gives Spark something to do, after the organizer of the Android app (`OrganizerScreen.kt`).
struct AgentView: View {
    @Bindable var organizer: Organizer
    let episodes: Episodes
    @State private var placed = false
    @State private var choosing = false
    @State private var opened: ReaderPage?
    @State private var page: Page?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private enum Page: String, Identifiable, Hashable { case done, refused, asked; var id: String { rawValue } }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if organizer.messages.isEmpty, !organizer.isAsking { start }
                    ForEach(organizer.messages) { message in
                        AgentMessage(message: message, organizer: organizer) { opened = $0 }.id(message.id)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        if organizer.isAsking {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(simplified: organizer.status).foregroundStyle(Color.tone(.muted))
                                Spacer(minLength: 0)
                                Button("停止", action: organizer.stop).buttonStyle(RoomyButton())
                            }
                        }
                        if let problem = organizer.problem { Note(text: problem) }
                    }
                    .id("status")
                }
                .font(.callout)
                .frame(maxWidth: 666, alignment: .leading).padding(21).frame(maxWidth: .infinity)
            }
            .onChange(of: organizer.isAsking) { if $1 { show("status", .bottom, reader) } }
            .onChange(of: organizer.news) {
                // An answer begins at its beginning.
                if organizer.problem == nil, let last = organizer.messages.last { show(last.id, .top, reader) } else { show("status", .bottom, reader) }
            }
            .onAppear {
                // Whoever comes back from an article goes on where they were.
                guard !placed else { return }
                placed = true
                if organizer.isAsking || organizer.problem != nil { reader.scrollTo("status", anchor: .bottom) } else if let last = organizer.messages.last { reader.scrollTo(last.id, anchor: .top) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.tone(.paper).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { entry }
        .smallTitle("提问，或交代一件事").solidTop()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("操作记录", systemImage: "clock.arrow.circlepath") { page = .done }
                Menu("更多", systemImage: "ellipsis") {
                    Button("新对话", systemImage: "square.and.pencil", action: organizer.clear).disabled(organizer.isAsking || organizer.messages.isEmpty)
                    Button("以前的问答", systemImage: "text.bubble") { page = .asked }
                    Button("做不到的事", systemImage: "exclamationmark.bubble") { page = .refused }
                }
            }
        }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(item: $page) { page in
            switch page {
            case .done: OperationsView(organizer: organizer)
            case .refused: RefusalsView(organizer: organizer)
            case .asked: DiscussionView(discussion: episodes.discussion(.library))
            }
        }
        .sheet(isPresented: $choosing) { ModelSheet(assistant: organizer.assistant) { send() } }
        .task { organizer.load() }
    }

    private func show(_ id: some Hashable, _ anchor: UnitPoint, _ reader: ScrollViewProxy) { withAnimation(still ? nil : .default) { reader.scrollTo(id, anchor: anchor) } }

    private static let examples = ["把最近一周的播客放进稍后再读", "把标题里有「Newsletter」的文章折成一组", "整理最近3天的节目", "写一篇近7天的阅读复盘"]

    private var start: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("可以问资料库里的内容，也可以让 Spark 办事：加星标、放进稍后再读、改标签、折叠、改标题和来源、替换文字、收录网址、加订阅、整理节目、写复盘。")
            Text("加星标、稍后再读、标签和折叠会直接做，一次超过\(Organizer.mostDirect)篇时先问你。其他改动先给你看卡片，点了才做。做过的都在「操作记录」里，可以撤销。Spark 不会删除文章，也不会把内容分享出去。")
            Text("每句话会问模型1到4次，提问再加2次。标题、来源、标签和用到的正文片段、划线、笔记会发给模型。")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.examples, id: \.self) { words in
                    Button { (organizer.draft, focused) = (words, true) } label: { Text(simplified: words).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading) }
                        .buttonStyle(RoomyButton()).accessibilityHint("填进输入框，可以再改")
                }
            }
        }
        .foregroundStyle(Color.tone(.muted))
    }

    private var entry: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 12) {
                TextField("提问，或交代一件事", text: $organizer.draft, axis: .vertical).lineLimit(1...4).focused($focused).disabled(organizer.isAsking)
                    .padding(.horizontal, 12).padding(.vertical, 11)
                    .background(Color.tone(.paper), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Button("发送") { if organizer.assistant.choice == nil { choosing = true } else { send() } }
                    .buttonStyle(RoomyButton()).fontWeight(.semibold)
                    .disabled(organizer.isAsking || organizer.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text(simplified: organizer.assistant.choice.map { "发给 \($0.model)，可能产生费用。" } ?? "还没有选模型，发送前先选一个。").font(.meta).foregroundStyle(Color.tone(.muted))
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
            let isAnswered = await organizer.ask(organizer.draft)
            if let words = organizer.problem ?? (isAnswered ? organizer.messages.last?.text : nil) { AccessibilityNotification.Announcement(words).post() }
            end()
        }
    }
}

/// One word of the person, or the answer with its cards.
private struct AgentMessage: View {
    let message: Organizer.Message
    let organizer: Organizer
    let open: (ReaderPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if message.isMine {
                Text(simplified: message.text).font(.rowTitle).foregroundStyle(Color.tone(.ink)).textSelection(.enabled).accessibilityAddTraits(.isHeader)
            } else if let turn = message.turn {
                TurnView(turn: turn, showsQuestion: false) { if let page = organizer.page($0.id, title: $0.title) { open(page) } }
            } else if !message.text.isEmpty {
                Text(simplified: message.text).foregroundStyle(Color.tone(.ink)).textSelection(.enabled)
            }
            ForEach(message.cards) { AgentCard(card: $0, organizer: organizer, open: open) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What Spark would do, or did, with the articles that it is about.
private struct AgentCard: View {
    let card: Organizer.Card
    let organizer: Organizer
    let open: (ReaderPage) -> Void
    @State private var showsAll = false

    private static let few = 3, most = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let preview = card.preview {
                Text(simplified: preview.title).font(.rowTitle).foregroundStyle(Color.tone(card.isDismissed ? .muted : .ink)).accessibilityAddTraits(.isHeader)
                Text(simplified: preview.words).foregroundStyle(Color.tone(.muted)).fixedSize(horizontal: false, vertical: true)
                if !card.isDismissed {
                    if let note = preview.note, !note.isEmpty { Text(simplified: note).foregroundStyle(Color.tone(.ink)).padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(Color.tone(.rule)).frame(width: 2) } }
                    if let earlier = preview.earlier, !earlier.isEmpty, preview.note?.isEmpty == false { Text(simplified: "原来的：" + earlier).font(.meta).foregroundStyle(Color.tone(.muted)).lineLimit(showsAll ? nil : 3) }
                    rows(preview)
                    if let blocked = preview.blocked { Text(simplified: blocked).foregroundStyle(Color.tone(.ink)) }
                }
                foot(preview)
            }
            if let problem = card.problem { Text(simplified: problem).foregroundStyle(Color.tone(.ink)).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private func rows(_ preview: Organizer.Preview) -> some View {
        let rows = preview.rows.prefix(showsAll ? Self.most : Self.few)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    if row.isArticle {
                        Button { if let page = organizer.page(row.id, title: row.title) { open(page) } } label: { AgentRow(row: row) }.buttonStyle(.plain).accessibilityHint("打开这一篇")
                    } else { AgentRow(row: row) }
                }
                if preview.rows.count > Self.few {
                    Button(showsAll ? "收起" : "全部\(preview.rows.count)篇") { showsAll.toggle() }.buttonStyle(RoomyButton())
                    if showsAll, preview.rows.count > Self.most { Text("只列出前\(Self.most)篇。").font(.meta).foregroundStyle(Color.tone(.muted)) }
                }
            }
        }
    }

    @ViewBuilder private func foot(_ preview: Organizer.Preview) -> some View {
        if card.isRunning {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在做…").foregroundStyle(Color.tone(.muted))
            }
        } else if let id = card.operation {
            if let operation = organizer.operations.first(where: { $0.id == id }) { OperationFoot(operation: operation, organizer: organizer, open: open) } else {
                Text("已做，撤销记录已经清理。").foregroundStyle(Color.tone(.muted))
            }
        } else if card.isDismissed {
            Button("还是要这条") { organizer.dismiss(card.id, false) }.buttonStyle(RoomyButton())
        } else if card.canRun {
            HStack(spacing: 24) {
                Button(preview.button) { organizer.run(card.id) }.buttonStyle(RoomyButton()).fontWeight(.semibold)
                Button("不要") { organizer.dismiss(card.id) }.buttonStyle(RoomyButton())
            }
        }
    }
}

private struct AgentRow: View {
    let row: Organizer.Row
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(simplified: row.title).foregroundStyle(Color.tone(.ink)).lineLimit(size.isAccessibilitySize ? nil : 2)
            if !row.about.isEmpty { Text(simplified: row.about).font(.meta).foregroundStyle(Color.tone(.muted)) }
            ForEach(Array(row.samples.enumerated()), id: \.offset) { _, sample in
                Text("\(Text(simplified: sample.before))\(Text(simplified: sample.old).strikethrough())\(sample.old.isEmpty || sample.new.isEmpty ? "" : " → ")\(Text(simplified: sample.new).bold().foregroundStyle(Color.tone(.ink)))\(Text(simplified: sample.after))")
                    .font(.meta).foregroundStyle(Color.tone(.muted)).accessibilityLabel("「\(sample.old)」改成「\(sample.new)」")
            }
        }
        .multilineTextAlignment(.leading).padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
    }
}

/// What came of something that was done, and the way back.
private struct OperationFoot: View {
    let operation: Organizer.Operation
    let organizer: Organizer
    let open: (ReaderPage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(simplified: operation.isUndone ? "已撤销" : [operation.result, organizer.progress(of: operation)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")).foregroundStyle(Color.tone(.ink))
            if !operation.remark.isEmpty { Text(simplified: operation.remark).font(.meta).foregroundStyle(Color.tone(.muted)) }
            if !operation.isUndone {
                HStack(spacing: 24) {
                    if let page = organizer.page(of: operation) { Button("打开") { open(page) }.buttonStyle(RoomyButton()).fontWeight(.semibold) }
                    if organizer.undoing.contains(operation.id) { ProgressView().frame(minHeight: 44) } else { Button("撤销") { organizer.undo(operation.id) }.buttonStyle(RoomyButton()) }
                }
            }
        }
    }
}

/// Everything that Spark did at a word of the person, the newest first.
private struct OperationsView: View {
    let organizer: Organizer
    @State private var opened: ReaderPage?

    var body: some View {
        List {
            if organizer.operations.isEmpty { Text("还没有做过什么。Spark 替你做的每件事都会记在这里，可以撤销。").font(.callout).foregroundStyle(Color.tone(.muted)).plainRow() }
            ForEach(organizer.operations) { one in
                VStack(alignment: .leading, spacing: 6) {
                    Text(simplified: one.title).lettered(.title).foregroundStyle(Color.tone(.ink))
                    Text(simplified: one.about).lettered(.summary).foregroundStyle(Color.tone(.muted))
                    Text(simplified: [one.at.listWords, one.model.isEmpty ? "" : ModelChoice.short(one.model) + "，听懂这句话问了\(one.questions)次"].filter { !$0.isEmpty }.joined(separator: "，")).font(.meta).foregroundStyle(Color.tone(.muted))
                    OperationFoot(operation: one, organizer: organizer) { opened = $0 }.font(.callout)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .linedRow(isLast: one.id == organizer.operations.last?.id)
            }
            if !organizer.operations.isEmpty { Text("只留最近30条。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow() }
        }
        .pageList()
        .smallTitle("操作记录")
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .task { organizer.load() }
    }
}

/// What was asked for and is not possible, so that it is known what is missing.
private struct RefusalsView: View {
    let organizer: Organizer

    var body: some View {
        List {
            if organizer.refusals.isEmpty { Text("还没有。Spark 做不到的要求会记在这里，只存在这台设备上。").font(.callout).foregroundStyle(Color.tone(.muted)).plainRow() }
            ForEach(organizer.refusals) { one in
                VStack(alignment: .leading, spacing: 6) {
                    Text(simplified: one.asked).lettered(.title).foregroundStyle(Color.tone(.ink))
                    Text(simplified: one.reason).lettered(.summary).foregroundStyle(Color.tone(.muted))
                    Text(simplified: one.at.listWords + (one.count > 1 ? "，说过\(one.count)次" : "")).font(.meta).foregroundStyle(Color.tone(.muted))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .linedRow(isLast: one.id == organizer.refusals.last?.id)
                .swipeActions { Button("删掉", role: .destructive) { organizer.forget(refusal: one.id) } }
                .contextMenu { Button("删掉这条记录", role: .destructive) { organizer.forget(refusal: one.id) } }
            }
        }
        .pageList()
        .smallTitle("做不到的事")
        .task { organizer.load() }
    }
}
