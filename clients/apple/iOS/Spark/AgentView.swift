import SparkCore
import SparkMobile
import SwiftUI

/// Where the person asks something or gives Spark something to do, after the organizer of the Android app (`OrganizerScreen.kt`).
struct AgentView: View {
    @Bindable var organizer: Organizer
    let episodes: Episodes
    @Environment(MobileSession.self) private var session
    @State private var choosingArticle = false
    @State private var selectedArticle: ShelfItem?
    @State private var referenceID: String?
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
                    if isStarting { start }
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
        .smallTitle("问 Spark").solidTop()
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
        .navigationDestination(item: $referenceID) { id in
            if session.episodes === episodes, let item = selectedArticle, item.id == id,
               session.local?.isGone(item) == false {
                DiscussionView(discussion: episodes.discussion(.article(id)), answered: { question in
                    guard session.episodes === episodes, selectedArticle?.id == id,
                          organizer.draft == question else { return }
                    organizer.draft = ""
                })
            } else {
                ContentUnavailableView("引用资料不可用", systemImage: "doc")
            }
        }
        .sheet(isPresented: $choosingArticle) {
            if let local = session.local, session.episodes === episodes {
                AgentReferencePicker(connection: local) { item in
                    guard !local.isGone(item), session.local === local, session.episodes === episodes else { return }
                    selectedArticle = item
                    choosingArticle = false
                }
                .presentationDetents([.large])
            }
        }
        .onChange(of: referenceID) { old, new in
            if old != nil && new == nil && organizer.draft.isEmpty { selectedArticle = nil }
        }
        .onChange(of: session.current?.id) { choosingArticle = false; selectedArticle = nil }
        .onChange(of: session.connection?.id) { choosingArticle = false; selectedArticle = nil }
        .onChange(of: session.local?.id) { choosingArticle = false; selectedArticle = nil }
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

    private static let actions = [
        "把最近一周的播客放进稍后再读",
        "把标题里有「Newsletter」的文章折成一组",
        "整理最近3天的节目",
        "写一篇近7天的阅读复盘"
    ]

    private var isStarting: Bool { organizer.messages.isEmpty && !organizer.isAsking }

    private var canSend: Bool {
        !organizer.isAsking && !organizer.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                example("为什么日落时的天空是橙红色的？")
                Divider().overlay(Color.tone(.rule)).accessibilityHidden(true)
                example("帮我找一期讲产品设计的播客")
            }
            DisclosureGroup("可用操作与模型用量") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("可以问资料库里的内容，也可以让 Spark 办事：加星标、放进稍后再读、改标签、折叠、改标题和来源、替换文字、收录网址、加订阅、整理节目、写复盘。")
                    Text("加星标、稍后再读、标签和折叠会直接做，一次超过\(Organizer.mostDirect)篇时先问你。其他改动先给你看卡片，点了才做。做过的都在「操作记录」里，可以撤销。Spark 不会删除文章，也不会把内容分享出去。")
                    Text("每句话会问模型1到4次，提问再加2次。")
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Self.actions, id: \.self) { example($0) }
                    }
                }
                .padding(.top, 8)
            }
        }
        .foregroundStyle(Color.tone(.muted))
    }

    private func example(_ words: String) -> some View {
        Button {
            organizer.draft = words
            focused = true
        } label: {
            HStack(spacing: 12) {
                Text(simplified: words).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.tone(.accent))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .frame(minHeight: 49)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("填进输入框，可以再改")
    }

    private var entry: some View {
        let outline = RoundedRectangle(cornerRadius: 21)

        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                TextField(organizer.messages.isEmpty ? "问任何问题，或交代一件事…" : "继续提问…",
                          text: $organizer.draft, axis: .vertical)
                    .font(.body)
                    .lineLimit(isStarting && !focused ? 3...4 : 1...4)
                    .focused($focused)
                    .disabled(organizer.isAsking)
                    .accessibilityLabel("问题")
                    .padding(.horizontal, 6).padding(.vertical, 12)

                HStack {
                    if session.local != nil, session.episodes === episodes {
                        if let item = selectedArticle {
                            Button { selectedArticle = nil } label: {
                                HStack {
                                    Text(verbatim: item.title).lineLimit(1)
                                    Image(systemName: "xmark.circle")
                                }.font(.subheadline).frame(minHeight: 44)
                            }.accessibilityLabel("移除引用 " + item.title)
                        } else {
                            Button { focused = false; choosingArticle = true } label: {
                                Label("引用资料", systemImage: "plus").font(.subheadline).frame(minHeight: 44)
                            }.disabled(organizer.isAsking)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        if let item = selectedArticle {
                            guard session.local?.isGone(item) == false, session.episodes === episodes else {
                                selectedArticle = nil
                                return
                            }
                            let discussion = episodes.discussion(.article(item.id))
                            if discussion.draft.isEmpty, !discussion.isBusy { discussion.draft = organizer.draft }
                            referenceID = item.id
                            return
                        }
                        if organizer.assistant.choice == nil { choosing = true } else { send() }
                    } label: {
                        Image(systemName: selectedArticle == nil ? "arrow.up" : "arrow.right")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.tone(canSend ? .paper : .muted))
                            .frame(width: 44, height: 44)
                            .background(Color.tone(canSend ? .accent : .soft), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(selectedArticle == nil ? "发送" : "进入单篇追问")
                    .disabled(!canSend)
                }
            }
            .padding(.horizontal, 9).padding(.bottom, 8)
            .background(Color.tone(.paper), in: outline)
            .overlay { outline.strokeBorder(Color.tone(focused ? .accent : .rule)).allowsHitTesting(false) }

            VStack(alignment: .leading, spacing: 3) {
                if let selectedArticle {
                    let discussion = episodes.discussion(.article(selectedArticle.id))
                    Text(discussion.isBusy || !discussion.draft.isEmpty ? "这篇资料已有对话或草稿。进入后可继续，当前问题会保留。" : "下一步进入单篇追问，确认发送后才会使用正文。")
                }
                Text(simplified: organizer.assistant.choice.map { "发给 \($0.model)，可能产生费用。" } ?? "还没有选模型，发送前先选一个。")
                Text("标题、来源、标签和用到的正文片段、划线、笔记会发给模型。")
            }
            .font(.meta)
            .foregroundStyle(Color.tone(.muted))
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


/// Only local documents can be used in an article conversation. No body is
/// copied into a global prompt, and picking an item never invokes a model.
private struct AgentReferencePicker: View {
    let connection: Connection
    let select: (ShelfItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var references: ShelfList?

    var body: some View {
        if let list = references {
            picker(list)
        } else {
            ProgressView().task {
                references = ShelfList.articleReferences(in: connection)
                if references == nil { dismiss() }
            }
        }
    }

    private func picker(_ list: ShelfList) -> some View {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return NavigationStack {
            List {
                if list.accessLost {
                    Text("暂时无法访问这份资料库")
                } else if let problem = list.problem {
                    Button("重试") { Task { await list.reload(query: words) } }
                    Text(problem)
                } else if list.query != words || !list.loaded {
                    ProgressView()
                } else {
                    let rows = list.items.filter { $0.away == nil && $0.kind == .doc && !connection.isGone($0) }
                    if rows.isEmpty && !list.hasMore { Text("没有匹配的本机文章") }
                    ForEach(rows, id: \.key) { item in
                        Button { select(item) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.title).lineLimit(2)
                                Text(verbatim: item.source ?? item.categoryTitle).font(.footnote).foregroundStyle(Color.tone(.muted))
                            }.frame(minHeight: 44)
                        }
                    }
                    if list.hasMore {
                        Button("加载更多") { Task { await list.loadMore() } }
                    }
                }
            }
            .navigationTitle("引用本机资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .searchable(text: $query, prompt: "标题、来源或正文")
            .task(id: words) {
                if !words.isEmpty { try? await Task.sleep(for: .milliseconds(240)) }
                guard !Task.isCancelled else { return }
                await list.reload(query: words)
            }
        }
    }
}
