import SparkCore
import SparkMobile
import SwiftUI

/// Title and Markdown of one of the person's own articles.
struct EditorView: View {
    @State var editor: DocumentEditor
    /// Called with the article to show once something was saved.
    var done: (ShelfItem.Key) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var warning = false
    @State private var discarding = false
    @State private var comparing = false
    @State private var deleting = false
    @State private var dropping = false
    @State private var yielding = false
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        NavigationStack {
            Group {
                if editor.ready { form } else if let problem = editor.problem {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Note(text: problem, action: ("重试", { Task { await editor.open() } }))
                            if editor.isLocked {
                                Button("删除这份修改", role: .destructive) { deleting = true }.buttonStyle(RoomyButton()).foregroundStyle(Color.tone(.warm))
                            }
                        }
                        .padding(21)
                    }
                    .confirmationDialog("删除这份没保存的修改？", isPresented: $deleting, titleVisibility: .visible) {
                        Button("删除", role: .destructive) { editor.discard(); dismiss() }
                    } message: { Text("不能恢复。服务上的报告不受影响。") }
                } else {
                    ProgressView("正在读取…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color.tone(.paper))
            .navigationTitle("编辑").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { if editor.isChanged { discarding = true } else { dismiss() } }.disabled(editor.saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if editor.saving { ProgressView() } else {
                        Button("保存", action: save).disabled(!editor.isChanged && !editor.uncertain || editor.conflict != nil || editor.isOrphan)
                    }
                }
            }
            .confirmationDialog("保存后会停止共享", isPresented: $warning, titleVisibility: .visible) {
                if !editor.isReport { Button("另存为我的副本") { Task { await editor.saveCopy() } } }
                Button("保存并停止共享", role: .destructive) { Task { await editor.save() } }
            } message: {
                Text("这篇正在共享给其他人。保存后他们就看不到了，手机上不能重新共享，要回到 Mac 或网页版再共享一次。")
            }
            .confirmationDialog("放弃你写的，换成另一份？", isPresented: $yielding, titleVisibility: .visible) {
                Button("放弃我的", role: .destructive) { editor.takeTheirs() }
            } message: { Text("你在这里写的会丢掉，不能恢复。") }
            .confirmationDialog("丢掉没保存的修改？", isPresented: $dropping, titleVisibility: .visible) {
                Button("丢掉", role: .destructive) { editor.dropDraft() }
            } message: { Text("不能恢复。") }
            .confirmationDialog("还有没保存的修改", isPresented: $discarding, titleVisibility: .visible) {
                Button("先留在这台设备上") {
                    // Without room the words are only in memory, and the editor says so.
                    if editor.keep() { dismiss() }
                }
                Button("放弃修改", role: .destructive) { editor.discard(); dismiss() }
            } message: { Text("留下的修改，下次打开这篇时可以接着改。") }
        }
        .interactiveDismissDisabled(editor.isChanged || editor.saving)
        .task { await editor.open() }
        .onChange(of: phase) { if phase != .active { editor.keep() } }
        .onDisappear { editor.keep() }
        .onChange(of: editor.saved) { if let key = editor.saved { done(key); dismiss() } }
        .sheet(isPresented: $comparing) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: editor.conflict?.title ?? "").font(.rowTitle)
                        Text(verbatim: editor.conflict?.body ?? "").textSelection(.enabled)
                    }
                    .foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading).padding(21)
                }
                .background(Color.tone(.paper))
                .navigationTitle(editor.isLocal ? "更新后的版本" : "服务上的版本").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { comparing = false } } }
            }
        }
    }

    private func save() {
        switch editor.plan {
        case .warnUnshare, .warnUnshareRequiresPrimaryReshare: warning = true
        case .directSave, .readOnly: Task { await editor.save() }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = editor.draftProblem { Note(text: problem) }
            if let problem = editor.problem { Note(text: problem) }
            if editor.isResumed {
                Note(text: "接着上次没保存的修改。", action: ("丢掉这些修改，回到已保存的版本", { dropping = true }))
            }
            if editor.isOrphan {
                Note(text: "这篇已在废纸篓里，或者已经删除。没保存的修改还在" + (editor.isReport ? "，恢复后可以接着改。" : "，可以另存为一篇新的。"),
                     action: editor.isReport ? nil : ("另存为副本", { Task { await editor.saveCopy() } }))
            }
            if editor.conflict != nil {
                // On a low screen or with very large letters the choices would not fit otherwise.
                ViewThatFits(in: .vertical) { choices; ScrollView { choices } }.layoutPriority(1)
            }
            TextField("标题", text: $editor.title, axis: .vertical).font(.rowTitle).lineLimit(1...(size.isAccessibilitySize ? 2 : 4))
            Color.tone(.rule).frame(height: 1)
            MarkdownField(text: $editor.body).accessibilityLabel("正文").frame(minHeight: 60)
        }
        .foregroundStyle(Color.tone(.ink))
        .disabled(editor.saving)
        .padding(.horizontal, 21).padding(.top, 16)
        .frame(maxWidth: 760).frame(maxWidth: .infinity)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(editor.isLocal ? "编辑期间读到了网页正文，两份都还在。" : "另一台设备改过这篇，两份都还在。").fontWeight(.semibold)
            Button(editor.isLocal ? "看更新后的版本" : "看服务上的版本") { comparing = true }
            Button("用我的版本接着改") { editor.keepMine() }
            if !editor.isReport { Button("把我的另存为副本") { Task { await editor.saveCopy() } } }
            Button(editor.isLocal ? "放弃我的，用更新后的" : "放弃我的，用服务上的", role: .destructive) { yielding = true }.foregroundStyle(Color.tone(.warm))
        }
        .buttonStyle(RoomyButton()).font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// The system's own editor would turn two hyphens into a dash and straight quotes into curly ones, which breaks Markdown.
private struct MarkdownField: UIViewRepresentable {
    @Binding var text: String
    @Environment(\.isEnabled) private var enabled

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        (view.smartDashesType, view.smartQuotesType, view.smartInsertDeleteType) = (.no, .no, .no)
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textColor = UIColor(Color.tone(.ink))
        view.textContainer.lineFragmentPadding = 0
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        view.isEditable = enabled
        // Setting the text ends the composing of a Chinese word, so it happens only when the words came from elsewhere.
        if text != context.coordinator.known {
            view.text = text
            context.coordinator.known = text
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var known: String

        init(text: Binding<String>) { (self.text, known) = (text, text.wrappedValue) }

        func textViewDidChange(_ view: UITextView) {
            known = view.text
            text.wrappedValue = known
        }
    }
}

/// The person's own articles that were taken off the shelf.
struct TrashView: View {
    /// This phone, or the service whose pages are shown.
    let first: Connection
    /// The service beside this phone. What lies in its trash stays there.
    let other: Connection?
    @State private var showsOther = false
    private var connection: Connection { showsOther ? other ?? first : first }

    init(connection: Connection, other: Connection? = nil) { (first, self.other) = (connection, other) }

    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var restoring: String?
    @State private var deleting: DocumentContent?

    var body: some View {
        NavigationStack {
            List {
                if let other, other.canWrite {
                    Picker("位置", selection: $showsOther) { Text("手机").tag(false); Text(other.service.title).tag(true) }.pickerStyle(.segmented).disabled(restoring != nil).plainRow()
                }
                if let words = problem ?? connection.trash.problem {
                    Note(text: words, action: ("重试", { problem = nil; Task { await connection.loadTrash() } })).plainRow()
                }
                if let items = connection.trash.value {
                    if items.isEmpty { Note(text: "废纸篓是空的。").plainRow() }
                    // Not fixed at the edge, where large letters would cover the articles.
                    Text(connection.isLocal ? "向左滑可以彻底删除。" : "恢复后只有你自己能看到，需要的话在 Mac 或网页版重新共享。手机上不能彻底删除。")
                        .font(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
                    ForEach(items, id: \.id) { item in
                        HStack(spacing: 12) {
                            Text(verbatim: item.title).font(.rowTitle).foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading)
                            if restoring == item.id { ProgressView() } else {
                                Button("恢复") { restore(item) }.buttonStyle(RoomyButton()).disabled(restoring != nil)
                                    .accessibilityLabel("恢复「\(item.title)」")
                            }
                        }
                        .plainRow()
                        .swipeActions { if connection.isLocal { Button("彻底删除", role: .destructive) { deleting = item }.tint(.red) } }
                        .contextMenu { if connection.isLocal { Button("彻底删除", role: .destructive) { deleting = item } } }
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
            .confirmationDialog("彻底删除这一篇？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible,
                                presenting: deleting) { item in
                Button("彻底删除", role: .destructive) { Task { problem = await connection.deleteForever(item.id) } }
            } message: { Text("「\($0.title)」和它的划线、笔记会从这台设备上删掉，不能恢复。") }
            .overlay { if connection.trash.loading, connection.trash.value == nil { ProgressView("正在读取…") } }
            .refreshable { await connection.loadTrash() }
            .navigationTitle("废纸篓").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .task(id: showsOther) {
            problem = nil
            await connection.loadTrash()
        }
    }

    private func restore(_ item: DocumentContent) {
        restoring = item.id
        Task {
            problem = await connection.setArchived(false, id: item.id, rev: item.rev)
            restoring = nil
            if problem != nil { await connection.loadTrash() } else if showsOther { await first.refreshGuests() }
        }
    }
}
