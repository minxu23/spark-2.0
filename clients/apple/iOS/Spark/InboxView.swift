import SparkCore
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// 「待提交」: what was collected on this phone. Every item shows one state.
struct InboxView: View {
    /// Without one the items can still be read, exported and deleted.
    let connection: Connection?
    @Environment(Inbox.self) private var inbox
    @Environment(MobileSession.self) private var session
    @State private var checking: Checked?
    @State private var removing: InboxItem?

    private struct Checked: Identifiable { let id: UUID }

    var body: some View {
        let waiting = inbox.items.filter { $0.place == .waiting }
        let here = inbox.items.filter { $0.place == .here }, sent = inbox.items.filter { item in
            // What another account sent is none of this one's business.
            item.place == .sent && (connection.map { $0.isLocal || inbox.belongs(item, to: $0) } ?? true)
        }
        List {
            if let problem = inbox.problem { Note(text: problem).plainRow() }
            if inbox.damaged > 0 { Note(text: "有\(inbox.damaged)项暂时读不出来，内容仍在这台设备上。").plainRow() }
            if inbox.items.isEmpty {
                Note(text: session.connection == nil && session.hasLibrary && !session.isExpired ? "没有待提交的内容。没有连接服务时，收录的内容直接进本机资料库。" : "还没有待提交的内容。在其他 App 里点「分享」，选「Spark」，或在「今天」点＋。").plainRow()
            }
            part("等你核对", waiting)
            part("只存在这台设备", here)
            part("已提交", sent)
        }
        .pageList()
        .sparkDetailColumn(.plainRows)
        .smallTitle("待提交")
        .toolbar {
            if !waiting.isEmpty || !here.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink("导出全部文字", item: (waiting + here).map(\.exported).joined(separator: "\n---\n\n"))
                }
            }
        }
        .onAppear { inbox.reload() }
        .refreshable { inbox.reload() }
        .sheet(item: $checking) { SubmitView(connection: connection, id: $0.id).environment(inbox) }
        .confirmationDialog("删除这一项？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible,
                            presenting: removing) { item in
            Button("删除", role: .destructive) { inbox.remove(item.id) }
        } message: { item in
            Text(item.submission?.state == .asked ? "它可能已经提交成功。删除后不能再核对，服务上的资料不受影响。"
                 : item.submission?.state == .sent ? "只删除这条记录，服务上的资料不受影响。" : "它只存在这台设备上，删除后不能恢复。")
        }
    }

    @ViewBuilder private func part(_ title: String, _ items: [InboxItem]) -> some View {
        if !items.isEmpty {
            TitledSection {
                ForEach(items) { item in
                    Button { checking = .init(id: item.id) } label: {
                        PlainRow(item.title, state(item), tone: item.submission?.state == .asked ? .warm : .muted)
                    }
                    .buttonStyle(.plain)
                    .itemRow(item.id, selected: false, isLast: item.id == items.last?.id)
                    .swipeActions { Button("删除", role: .destructive) { removing = item }.tint(.red) }
                    .contextMenu { Button("删除", role: .destructive) { removing = item } }
                }
            } header: {
                SectionTitle(title)
            }
        }
    }

    private func state(_ item: InboxItem) -> String {
        if inbox.sending.contains(item.id) { return item.kindTitle + " · 正在提交" }
        switch item.submission?.state {
        case .sent: return item.kindTitle + " · " + (item.submission?.at.momentWords ?? "") + " 已提交"
        case .asked: return item.kindTitle + " · 结果不明，点开核对"
        case nil: return item.kindTitle + " · 已存本机"
        }
    }
}

/// Shows one item and where it goes. Only for an episode the service is asked before, about its conditions.
struct SubmitView: View {
    let connection: Connection?
    let id: UUID
    @Environment(Inbox.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var remark = ""
    @State private var text = ""
    @State private var hadText = false
    /// Chosen by the person, because asking for the conditions already tells the service which video it is.
    @State var asEpisode = false
    @State private var allowAudio = false
    @State private var offer: WritingClient.EpisodeOffer?
    @State private var problem: String?
    @State private var collecting = false
    @Environment(MobileSession.self) private var session

    private var item: InboxItem? { inbox.items.first { $0.id == id } }
    private var episode: Bool { item?.video != nil && asEpisode && connection?.canSubmitEpisodes == true }
    /// What was cleared is not sent as it was before.
    private var blank: Bool {
        !SparkText.hasVisibleText(title) || hadText && item?.address == nil && item?.files.isEmpty == true && !SparkText.hasVisibleText(text)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let item {
                    content(item).listRowBackground(Color.tone(.soft))
                    if item.submission?.state != .sent {
                        if session.hasLibrary, item.submission == nil { keeping.listRowBackground(Color.tone(.soft)) }
                        if let connection, !connection.isLocal {
                            target(item, connection).listRowBackground(Color.tone(.soft))
                        } else if !session.hasLibrary || item.submission != nil {
                            Section { Text(connection == nil ? "连接服务后才能提交。" : "切换到原来的服务后才能核对。").foregroundStyle(Color.tone(.muted)) }.listRowBackground(Color.tone(.soft))
                        }
                    }
                    if let problem = problem ?? inbox.problem { Section { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }.listRowBackground(Color.tone(.soft)) }
                }
            }
            .formPage(appearance.palette)
            .smallTitle(item?.kindTitle ?? "待提交")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { keep(); dismiss() } } }
        }
        .onAppear {
            inbox.forgetProblem()
            (title, remark, text) = (item?.title ?? "", item?.remark ?? "", item?.text ?? "")
            hadText = !text.isEmpty
        }
        // Saved as it is typed, so nothing is lost when the app is ended.
        .onChange(of: [title, remark, text]) { keep() }
        .onDisappear { inbox.forgetProblem(); keep() }
        .task(id: [episode, allowAudio]) { await ask() }
    }

    private func keep() {
        inbox.edit(id) {
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { $0.title = title }
            $0.remark = remark.trimmingCharacters(in: .whitespacesAndNewlines)
            if SparkText.hasVisibleText(text) || $0.address != nil || !$0.files.isEmpty { $0.text = text }
        }
    }

    @ViewBuilder private func content(_ item: InboxItem) -> some View {
        let fixed = item.submission != nil || collecting
        Section {
            TextField("标题", text: $title, axis: .vertical).disabled(fixed)
            if let address = item.address { Text(verbatim: address).font(.meta).foregroundStyle(Color.tone(.muted)).textSelection(.enabled) }
            if hadText { TextField("内容", text: $text, axis: .vertical).lineLimit(1...14).disabled(fixed) }
            ForEach(item.files, id: \.name) { file in
                LabeledContent(file.name) { Text(Int64(file.size), format: .byteCount(style: .file)).foregroundStyle(Color.tone(.muted)) }
            }
            // An episode becomes a task and no article.
            if !fixed, !episode { Toggle("稍后再读", isOn: Binding(get: { item.later == true }, set: { on in inbox.edit(id) { $0.later = on ? true : nil } })).toggleStyle(.palette) }
            if !fixed || !remark.isEmpty { TextField("备注（可选）", text: $remark, axis: .vertical).lineLimit(1...8).disabled(fixed) }
        }
        Section {
            ShareLink("导出文字", item: item.exported)
            if item.submission?.state != .sent, !item.files.isEmpty, let folder = inbox.folder {
                ShareLink("导出文件", items: item.files.map { folder.url($0, of: item.id) })
            }
        }
    }

    private var keeping: some View {
        Section {
            Button("存进本机资料库") {
                keep()
                collecting = true
                Task {
                    let isThere = await session.collect(id, from: inbox)
                    collecting = false
                    if isThere { dismiss() }
                }
            }
            .fontWeight(.semibold).disabled(collecting || busy || blank)
        } footer: {
            FormWords((session.librarySync?.isOn == true ? "存在这台设备上。你打开了资料库同步，所以也会存到 \(session.connection?.service.title ?? "服务")，只有你能看到。" : "只存在这台设备上，不会发给任何服务。") + (item?.address == nil && item?.files.count == 1 && item?.files[0].name.lowercased().hasSuffix(".pdf") == true ? "PDF 第一页印着 arXiv 编号的，会用编号向 arXiv 查作者和日期。" : "") + (item?.address != nil && item?.text.isEmpty == true && item?.video == nil ? "会读取网页正文。" + (SitePages.notice(for: item?.address) ?? "") : ""))
        }
    }

    @ViewBuilder private func target(_ item: InboxItem, _ connection: Connection) -> some View {
        let service = connection.service.title
        if item.submission != nil {
            Section {
                Button("核对") { send() }.disabled(busy || !inbox.belongs(item, to: connection))
            } footer: {
                FormWords(busy ? "" : inbox.belongs(item, to: connection) ? "上次没有收到 \(service) 的答复。核对会重发同一个请求，已经提交过的不会再提交一次。"
                     : "这一项是用另一个账号提交的，请连接原来的账号后再核对。")
            }
        } else {
            if item.video != nil, connection.canSubmitEpisodes {
                Section {
                    Picker("提交为", selection: $asEpisode) {
                        Text("只存链接").tag(false)
                        Text("节目").tag(true)
                    }
                    if asEpisode { Toggle("没有字幕时，用音轨转写", isOn: $allowAudio).toggleStyle(.palette) }
                } footer: {
                    if asEpisode {
                        if let offer, offer.isAcceptable {
                            FormWords("在 \(service) 上整理成小结和文稿，结果只有你能看，" + (offer.ownModel.map { "翻译和小结用你选的\($0)，费用由模型服务商向你收取。" } ?? "不产生模型费用。") + "标题和备注只留在这台设备上。24小时内还能提交\(offer.remaining)次。")
                        } else if offer == nil, problem == nil {
                            FormWords("正在向 \(service) 核对处理条件…")
                        }
                    }
                }
            }
            Section {
                Button("提交到 \(service)") { send() }.fontWeight(.semibold)
                    .disabled(busy || blank || !connection.canWrite || episode && (offer.map { !$0.isAcceptable || $0.remaining < 1 } ?? true))
                if item.staysHere {
                    Button("移到「等你核对」") { inbox.edit(id) { $0.staysHere = false } }
                } else {
                    Button("只存在这台设备") { keep(); inbox.edit(id) { $0.staysHere = true }; dismiss() }
                }
            } footer: {
                FormWords(connection.canWrite ? (episode ? "" : "会新建一篇只有你能看的资料。" + (item.address != nil && item.text.isEmpty ? "只存链接，不抓取正文。" : ""))
                     : "当前身份不能提交资料。")
            }
        }
        if busy { Section { HStack { Spacer(); ProgressView("正在提交…"); Spacer() } } }
    }

    private var busy: Bool { inbox.sending.contains(id) }

    private func ask() async {
        (offer, problem) = (nil, nil)
        guard episode, let connection, item?.submission == nil, let video = item?.video else { return }
        do {
            let new = try await connection.offer(video, allowAudio: allowAudio)
            guard !Task.isCancelled else { return }
            offer = new
            if !new.isAcceptable { problem = "这个服务处理节目会收取费用、上传音频或让别人看到结果。手机上不能提交，请在电脑上操作。" }
        } catch {
            if !Task.isCancelled { problem = "没有问到处理条件，请检查网络后重新打开。" }
        }
    }

    private func send() {
        guard let connection else { return }
        keep()
        Task { if await inbox.submit(id, to: connection, asEpisode: episode, allowAudio: allowAudio, model: offer?.ownModel) { dismiss() } else { await ask() } }
    }
}

/// ＋: a link, a note or files. They go to the same list as things shared from other apps.
struct AddView: View {
    let connection: Connection
    var start = Adding.note
    @Environment(\.sparkForm) private var form
    @FocusState private var writing: Bool
    @Environment(Inbox.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var files = [URL]()
    @State private var problem: String?
    @State private var saved = false
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The title of the article that was already made from this address.
    @State private var known: String?
    @State private var stored: ShelfItem?
    @State private var opened: ReaderPage?
    /// Waits for the service to say on what conditions it works on the episode.
    @State private var submitting: Submitting?
    @Environment(MobileSession.self) private var session

    private struct Submitting: Identifiable { let id: UUID }

    /// A service beside this phone that can work on the episode.
    private var worker: Connection? { connection.isLocal && address.flatMap(InboxItem.video(in:)) != nil && session.connection?.canSubmitEpisodes == true ? session.connection : nil }

    private var quick: Bool {
        start == .note && !expanded && files.isEmpty && address == nil && !typeSize.isAccessibilitySize
    }

    private var jot: some View {
        @Bindable var inbox = inbox
        return ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text("随手记").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .buttonStyle(.plain).accessibilityLabel("关闭并保留草稿")
                }
                TextField("此刻的想法", text: $inbox.draft, axis: .vertical)
                    .lineLimit(4...12).focused($writing).font(.body)
                    .padding(14).background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 12))
                if let problem = problem ?? inbox.problem {
                    Text(simplified: problem).foregroundStyle(Color.tone(.warm))
                }
                Button("存到书架") { save() }.buttonStyle(SubscriptionAction())
                    .disabled(saved || trimmed.isEmpty)
                HStack {
                    Button("链接与附件") { expanded = true }.buttonStyle(RoomyButton())
                    Spacer()
                    Text("草稿自动保留").foregroundStyle(Color.tone(.muted))
                }.font(.footnote)
            }.padding(.horizontal, 21).padding(.vertical, 12)
        }.scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color.tone(.ink)).background(Color.tone(.paper))
        .onAppear { inbox.forgetProblem() }
    }

    var body: some View {
        if quick {
            jot.catalogPresentation(in: form, height: 358, detents: [.height(326), .large])
        } else {
            fullForm
        }
    }

    private var fullForm: some View {
        @Bindable var inbox = inbox
        return NavigationStack {
            Form {
                Section {
                    TextField(start == .link ? "贴一个链接" : "写一条随手记，或贴一个链接", text: $inbox.draft, axis: .vertical).lineLimit(5...16).focused($writing)
                    // Its own button of the system, so nothing is read from the clipboard before the tap.
                    if trimmed.isEmpty { PasteButton(payloadType: String.self) { texts in Task { @MainActor in inbox.draft = texts.first ?? "" } }.labelStyle(.titleAndIcon).tint(Color.tone(.accent)) }
                } footer: {
                    FormWords(address == nil ? "没写完也会留在这里。" : (remark.isEmpty ? "会作为链接收录。" : "会收录里面的链接，旁边的文字记成备注。") + (known.map { "资料库里已经有这一篇：「\($0)」。" } ?? "")
                        + (connection.isLocal ? SitePages.notice(for: address) ?? "" : ""))
                }
                .listRowBackground(Color.tone(.soft))
                if let stored, session.current?.id == connection.id {
                    Section {
                        Button("打开已存文章") { opened = connection.page(stored) }
                    }.listRowBackground(Color.tone(.soft))
                }
                if let worker {
                    Section { Button("交给 \(worker.service.title) 整理…") { save(for: worker) }.disabled(saved) } footer: { FormWords("先核对处理条件，确认后才提交。只想存下链接，点「存下」。") }
                        .listRowBackground(Color.tone(.soft))
                }
                Section {
                    ForEach(files, id: \.self) { Text(verbatim: $0.lastPathComponent) }.onDelete { files.remove(atOffsets: $0) }
                    Button("选择文件") { picking = true }
                } footer: {
                    FormWords("文件合计不超过10 MB，点「存下」后才会留在这台设备上。" + (connection.isLocal ? "单独存一份 PDF，会在手机上取出文字，记成论文。第一页印着 arXiv 编号的，会用编号向 arXiv 查作者和日期。" : ""))
                }
                .listRowBackground(Color.tone(.soft))
                if let problem = problem ?? inbox.problem { Section { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }.listRowBackground(Color.tone(.soft)) }
            }
            .formPage(appearance.palette)
            .smallTitle("收录")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("存下") { save() }.disabled(saved || trimmed.isEmpty && files.isEmpty) }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { files += urls.filter { !files.contains($0) } }
            }
            .onAppear { inbox.forgetProblem(); (writing, picking) = (start == .note || start == .link, start == .file) }
            .task(id: address) {
                known = nil
                stored = nil
                guard connection.isLocal, let address else { return }
                let name = await session.collected(address)
                let article = await session.savedArticle(address)
                guard !Task.isCancelled, session.current?.id == connection.id else { return }
                known = name
                stored = article
            }
            .navigationDestination(item: $opened) { page in
                if session.current?.id == connection.id { ReaderView(page: page) }
            }
            .onChange(of: files) { problem = nil }
            .sheet(item: $submitting, onDismiss: { dismiss() }) { SubmitView(connection: session.connection, id: $0.id, asEpisode: true) }
        }
        .modifier(ModalReadingTools())
    }

    private var trimmed: String { inbox.draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var address: String? {
        if !trimmed.contains(where: \.isWhitespace), ArticleBlock.webAddress(trimmed) != nil { return trimmed }
        return LinkText.only(in: trimmed)?.address
    }

    /// What stands beside the address stays as a remark.
    private var remark: String { trimmed == address ? "" : LinkText.only(in: trimmed)?.rest ?? "" }

    /// With `worker` it waits in 「待提交」 until the person has agreed.
    private func save(for worker: Connection? = nil) {
        guard !saved else { return }
        problem = nil
        var read = [(name: String, data: Data)](), size = 0
        for url in files {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            size += bytes
            guard size <= InboxFolder.maxBytes else { return problem = Inbox.message(InboxFolder.Problem.tooLarge) }
            guard let data = try? Data(contentsOf: url) else { return problem = "「\(url.lastPathComponent)」读不出来，没有存下。" }
            read.append((url.lastPathComponent, data))
        }
        let line = DefaultTitle.note(trimmed)
        let title = address.flatMap(DefaultTitle.link) ?? (line.isEmpty ? nil : line)
            ?? read.first?.name ?? "未命名"
        if let id = inbox.store(title: title, address: address, text: address == nil ? trimmed : "", remark: address == nil ? "" : remark, files: read) {
            (inbox.draft, saved) = ("", true)
            if worker != nil { return submitting = Submitting(id: id) }
            // Where the person is reading, it is on the list at once. If that fails it stays in 「待提交」.
            if connection.isLocal { Task { await session.collect(id, from: inbox) } }
            dismiss()
        }
    }
}
