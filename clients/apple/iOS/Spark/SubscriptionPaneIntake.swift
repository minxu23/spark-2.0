import PDFKit
import SparkCore
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// Uses the same attachment limit as the share inbox, with a bounded read even if the file's size changes.
enum SubscriptionPaneFile {
    static func read(_ url: URL, limit: Int) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
            throw InboxFolder.Problem.tooLarge
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: min(64 * 1024, limit - data.count + 1)), !chunk.isEmpty {
            guard data.count <= limit - chunk.count else { throw InboxFolder.Problem.tooLarge }
            data.append(chunk)
        }
        return data
    }
}

struct SubscriptionPaneIntake: View {
    enum Route { case episode, paper }

    let connection: Connection
    let route: Route
    var initialAddress = ""
    var revealPaper: ((ShelfItem.Key) -> Void)?

    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @Environment(Inbox.self) private var inbox
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @State private var address = ""
    @State private var title = ""
    @State private var episode: Episode?
    @State private var showName = ""
    @State private var learning = false
    @State private var pdf: PDF?
    @State private var problem: String?
    @State private var busy = false
    @State private var height = PresentationDetent.height(300)
    @State private var picking = false
    @State private var closing = false
    @State private var subscribing = false
    @State private var review: Review?
    @State private var completed: ShelfItem.Key?
    @State private var opened: ShelfItem.Key?
    @State private var fallbackTitle: String?
    @State private var pending: UUID?

    private struct Review: Identifiable {
        let id: UUID
        let episode: Bool
    }

    private struct Episode {
        let url: URL
        let video: String?
        let knownTitle: String?
        let known: ShelfItem.Key?
    }

    private struct PDF {
        let name: String
        let data: Data
        let pages: Int
        let thumbnail: UIImage?
    }

    private var active: Bool { session.current === connection }
    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var edited: Bool { !address.isEmpty || pdf != nil }
    private var name: String { route == .paper ? t("导入论文 PDF", "Import paper PDF") : t("收录播客单集", "Collect podcast episode") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if completed != nil {
                        result
                    } else {
                        if let problem { Note(text: problem) }
                        switch route {
                        case .episode: episodeForm
                        case .paper: paperForm
                        }
                    }
                }
                .padding(.horizontal, margin)
                .padding(.vertical, 16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if route == .episode, let episode, episode.knownTitle == nil, pending == nil, completed == nil, connection.isLocal {
                    Button(t("收录这一期", "Save episode")) { saveEpisode(episode, forProcessing: false) }
                        .buttonStyle(SubscriptionAction()).disabled(busy || !active)
                        .padding(.horizontal, margin).padding(.vertical, 10).background(Color.tone(.paper))
                }
            }
            .background(Color.tone(.paper))
            .foregroundStyle(Color.tone(.ink))
            .tint(Color.tone(.accent))
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(completed != nil ? t("完成", "Done") : t("取消", "Cancel")) {
                        if edited, completed == nil, pending == nil { closing = true } else { dismiss() }
                    }.disabled(busy)
                }
            }
            .navigationDestination(item: $opened) { key in
                if active, connection.isLocal {
                    let page = connection.page(kind: key.kind, id: key.id, title: fallbackTitle ?? "", updated: 0)
                    ReaderView(page: page, openPDF: route == .paper)
                }
            }
            .confirmationDialog(t("退出这次收录？", "Discard this preview?"), isPresented: $closing, titleVisibility: .visible) {
                Button(t("退出", "Discard"), role: .destructive) { dismiss() }
            } message: { Text(t("退出后会清空当前预览。", "The current preview will be cleared.")) }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { choice in
                if case .success(let url) = choice { previewPDF(url) }
            }
            .sheet(item: $review, onDismiss: reloadPending) {
                SubmitView(connection: connection, id: $0.id, asEpisode: $0.episode)
            }
            .sheet(isPresented: $subscribing) {
                if active, connection.isLocal, let subscriptions = session.subscriptions,
                   let episode, let show = Self.podcastShow(for: episode.url) {
                    FollowPodcast(feeds: subscriptions, show: show, name: showName)
                }
            }
            .onAppear {
                if address.isEmpty, episode == nil, route == .episode { address = initialAddress }
            }
            .onChange(of: address) {
                if !busy { episode = nil; problem = nil; showName = ""; title = ""; learning = false }
            }
            .onChange(of: session.current?.id) { if !active { dismiss() } }
        }
        .modifier(IntakeSheet(form: form, fittedHeight: sheetHeight, compact: route == .episode, height: $height))
        .onChange(of: sheetHeight, initial: true) {
            height = sheetHeight <= 310 ? .height(300) : .large
        }
        .interactiveDismissDisabled(busy || edited && completed == nil && pending == nil)
    }

    private var sheetHeight: CGFloat {
        if opened != nil || route == .paper { return 636 }
        if completed != nil { return 290 }
        return episode == nil ? 310 : 560
    }

    private var episodeForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            if pending == nil, episode == nil {
                FormWords(t("只收录这一期，不会自动订阅。", "Save one episode without following the show.")).font(.footnote)
                SubscriptionPaneCard {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(t("单集链接", "Episode link"), text: $address, axis: .vertical)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().lineLimit(2...4)
                            .frame(minHeight: 44)
                        if address.isEmpty {
                            PasteButton(payloadType: String.self) { values in
                                Task { @MainActor in if let value = values.first { address = value } }
                            }.tint(Color.tone(.accent))
                        }
                    }.padding(.horizontal, 15).padding(.vertical, 6)
                }
                .disabled(busy)
                Button(busy ? t("正在核对…", "Checking…") : t("预览单集", "Preview episode"), action: previewEpisode)
                    .buttonStyle(SubscriptionAction())
                    .disabled(busy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !active)
            }
            if let episode {
                SubscriptionPaneCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: episode.knownTitle ?? (!cleanTitle.isEmpty ? cleanTitle : episode.video == nil ? t("单集链接", "Episode link") : t("YouTube 单集", "YouTube episode")))
                            .font(.headline)
                        Text(episode.url.host() ?? episode.url.absoluteString).font(.footnote).foregroundStyle(Color.tone(.muted)).lineLimit(2).textSelection(.enabled)
                        if pending == nil {
                            Button(t("更换链接", "Change link")) { self.episode = nil; problem = nil }
                                .buttonStyle(RoomyButton()).disabled(busy)
                        }
                        if episode.knownTitle == nil, pending == nil {
                            TextField(t("节目标题（可选）", "Episode title (optional)"), text: $title, axis: .vertical)
                                .lineLimit(1...3).frame(minHeight: 44)
                            if connection.isLocal {
                                Divider()
                                TextField(t("所属节目（可选）", "Show (optional)"), text: $showName)
                                    .frame(minHeight: 44)
                                Toggle(t("加入「零星学习」", "Add to Learning playlist"), isOn: $learning)
                                    .toggleStyle(.palette).frame(minHeight: 44)
                            }
                        }
                    }
                    .padding(14)
                }
                if let knownTitle = episode.knownTitle {
                    if let key = episode.known {
                        Button(t("打开已有资料", "Open existing item")) { fallbackTitle = knownTitle; opened = key }.buttonStyle(SubscriptionAction())
                    } else {
                        Note(text: t("书架已有「\(knownTitle)」，当前无法定位这一条资料。", "Your library already contains “\(knownTitle)”. The item could not be opened from here."))
                    }
                } else if let pending, let item = inbox.items.first(where: { $0.id == pending }) {
                    pendingActions(item, episode: episode)
                } else {
                    episodeActions(episode)
                }
                if episode.knownTitle == nil, pending == nil, connection.isLocal,
                   session.subscriptions != nil, Self.podcastShow(for: episode.url) != nil {
                    Button(t("订阅节目", "Subscribe to show")) { subscribing = true }.buttonStyle(RoomyButton())
                }
            }
        }
    }

    @ViewBuilder private func episodeActions(_ episode: Episode) -> some View {
        if episode.video != nil, !connection.isLocal, connection.canSubmitEpisodes {
            FormWords(t("继续时会向 \(connection.service.title) 查询这期的整理条件。", "Continue to check the processing terms with \(connection.service.title)."))
                .font(.footnote)
            Button(t("核对整理条件", "Check processing terms")) { saveEpisode(episode, forProcessing: true) }
                .buttonStyle(SubscriptionAction()).disabled(busy || !active)
            Button(t("只存原链接", "Keep the link only")) { saveEpisode(episode, forProcessing: false) }
                .buttonStyle(RoomyButton()).disabled(busy || !active)
        } else {
            FormWords(connection.isLocal
                      ? t("只收录这一期的链接，保存在「播客 · 单集收录」。不会订阅整档节目或自动转写。", "Save this link to Podcasts without subscribing or transcribing.")
                      : t("可把原链接保存到这台设备的「待提交」。", "You can keep the link in this device’s inbox."))
                .font(.footnote)
            if !connection.isLocal {
                Button(t("保存链接", "Save link")) { saveEpisode(episode, forProcessing: false) }
                    .buttonStyle(SubscriptionAction()).disabled(busy || !active)
            }
        }
    }

    @ViewBuilder private func pendingActions(_ item: InboxItem, episode: Episode) -> some View {
        switch item.submission?.state {
        case .sent:
            Note(text: item.submission?.task == nil ? t("此链接已提交。", "This link has been submitted.") : t("这期已提交。", "This episode has been submitted."))
            if item.submission?.task != nil, active, connection.hasTasks, inbox.belongs(item, to: connection) {
                NavigationLink(t("查看任务中心", "Open Task Center")) { TasksView(connection: connection) }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            }
        case .asked:
            Button(t("核对提交回执", "Check submission")) { review = Review(id: item.id, episode: false) }
                .buttonStyle(SubscriptionAction()).disabled(busy || !active || !connection.canWrite)
        case nil:
            Note(text: t("这个链接已在「待提交」。", "This link is already in the inbox."))
            if connection.isLocal {
                Button(t("存进本机资料库", "Save to local library")) {
                    if keepForExplicitCollection(item.id) { collect(item.id, title: item.title) }
                }
                    .buttonStyle(SubscriptionAction()).disabled(busy || !active)
            } else {
                let processing = episode.video != nil && connection.canSubmitEpisodes
                Button(processing ? t("核对整理条件", "Check processing terms") : t("查看待提交内容", "View inbox item")) { review = Review(id: item.id, episode: processing) }
                    .buttonStyle(SubscriptionAction()).disabled(busy || !active)
            }
        }
    }

    private var paperForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.hasLibrary {
                Note(text: t("这台设备的资料库不可用。", "The local library is unavailable."))
            } else if let pdf {
                SubscriptionPaneCard {
                    VStack(alignment: .leading, spacing: 7) {
                        TextField(t("论文标题", "Paper title"), text: $title, axis: .vertical)
                            .font(.headline).lineLimit(1...3).frame(minHeight: 44)
                            .disabled(pending != nil || busy)
                        Text(verbatim: pdf.name).font(.footnote).foregroundStyle(Color.tone(.muted)).lineLimit(2)
                        let size = Int64(pdf.data.count).formatted(.byteCount(style: .file))
                        Text(t("\(pdf.pages) 页 · \(size)", "\(pdf.pages) pages · \(size)"))
                            .font(.footnote).foregroundStyle(Color.tone(.muted))
                        if let thumbnail = pdf.thumbnail {
                            Image(uiImage: thumbnail).resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 310)
                                .accessibilityLabel(t("PDF 首页预览", "Preview of the first PDF page"))
                        }
                    }.padding(15)
                }
                FormWords(paperDestination).font(.footnote)
                if pending == nil {
                    Button(t("换一份 PDF", "Choose another PDF")) { picking = true }.buttonStyle(RoomyButton()).disabled(busy)
                }
                Button(busy ? t("正在存入…", "Saving…") : pending == nil ? t("导入论文", "Import paper") : t("重试存入", "Retry import"), action: savePDF)
                    .buttonStyle(SubscriptionAction()).disabled(busy || cleanTitle.isEmpty || !active)
            } else {
                Note(text: t("选择一份 PDF。先核对标题与原页，再存进本机的论文书架。", "Choose a PDF, then check the title and first page before importing it into your local library."))
                Button(t("选择 PDF", "Choose PDF"), systemImage: "doc.badge.plus") { picking = true }
                    .buttonStyle(SubscriptionAction()).disabled(!active)
                FormWords(t("文件上限 10 MB。", "Maximum file size is 10 MB.")).font(.footnote)
            }
        }
    }

    private var paperDestination: String {
        let name = session.connection?.service.title ?? t("服务", "the service")
        let sync = session.librarySync?.isOn == true
            ? t("已开启资料库同步，此论文也会同步到 \(name)。", "Library sync is on. This paper will also sync to \(name).")
            : t("保存到本机论文书架。", "The paper will be saved to your local library.")
        return sync + t("首页有 arXiv 编号时，会用编号查询作者和日期。", " If the first page has an arXiv ID, Spark uses the ID to look up the authors and date.")
    }

    private var result: some View {
        VStack(alignment: .leading, spacing: 12) {
            Note(text: route == .paper ? t("论文已存进本机书架。", "The paper is in your local library.") : t("已收录这一期 · 播客 / 单集收录", "Saved in Podcasts / Saved episodes"))
            if route == .episode, let fallbackTitle {
                Text(verbatim: fallbackTitle).font(.headline)
            }
            if connection.isLocal, let completed {
                Button(route == .paper ? t("查看 PDF 原页", "View PDF") : t("打开资料", "Open item")) { reveal(completed) }
                    .buttonStyle(SubscriptionAction())
            }
        }
    }

    private func reveal(_ key: ShelfItem.Key) {
        guard active, connection.isLocal else { return }
        if route == .paper, let revealPaper {
            _ = connection.page(kind: key.kind, id: key.id, title: fallbackTitle ?? "", updated: 0)
            revealPaper(key)
            dismiss()
        } else { opened = key }
    }

    private func previewEpisode() {
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let pasted = LinkText.only(in: raw)
        guard let url = (raw.contains(where: \.isWhitespace) ? pasted?.address : raw).flatMap(ArticleBlock.webAddress),
              url.user == nil, url.password == nil else {
            problem = t("请粘贴一个完整的单集链接。", "Paste a complete episode URL.")
            return
        }
        let video = InboxItem(title: "", address: url.absoluteString).video
        if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be"].contains(url.host()?.lowercased() ?? ""), video == nil {
            problem = t("请使用这期节目的链接。", "Use a link to a specific episode.")
            return
        }
        if url.host()?.lowercased() == "podcasts.apple.com",
           Self.podcastShow(for: url) == nil {
            problem = t("这个链接指向整档节目。请从该单集分享链接，或在订阅管理添加节目。", "This URL points to a show. Share an episode URL or add the show in Subscriptions.")
            return
        }
        guard active, !busy else { return }
        (problem, busy, episode) = (nil, true, nil)
        let givenTitle = pasted?.rest ?? ""
        Task {
            let known = connection.isLocal ? await session.collected(url.absoluteString) : nil
            let key: ShelfItem.Key?
            if let known, active {
                key = await findCollected(url, titled: known)
            } else { key = nil }
            guard active, address.trimmingCharacters(in: .whitespacesAndNewlines) == raw else { busy = false; return }
            episode = Episode(url: url, video: video, knownTitle: known, known: key)
            if let show = Self.podcastShow(for: url), let path = URL(string: show)?.deletingLastPathComponent().lastPathComponent,
               !path.isEmpty, path != "podcast" { showName = path.replacing("-", with: " ") }
            title = givenTitle
            pending = matching(url)?.id
            if let video, known == nil, pending == nil, let name = await VideoName.read(video) {
                guard active, address.trimmingCharacters(in: .whitespacesAndNewlines) == raw else { busy = false; return }
                if cleanTitle.isEmpty { title = name.title }
                if showName.isEmpty { showName = name.channel }
            }
            busy = false
        }
    }

    /// Apple Podcasts episode shares identify both their show path and the single episode.
    static func podcastShow(for episode: URL) -> String? {
        guard episode.host()?.lowercased() == "podcasts.apple.com",
              episode.pathComponents.contains("podcast"),
              let id = episode.pathComponents.last, id.hasPrefix("id"),
              !id.dropFirst(2).isEmpty, id.dropFirst(2).allSatisfy(\.isNumber),
              var url = URLComponents(url: episode, resolvingAgainstBaseURL: false),
              url.queryItems?.contains(where: { item in
                  item.name == "i" && item.value.flatMap { UInt64($0) } != nil
              }) == true else { return nil }
        (url.query, url.fragment) = (nil, nil)
        return url.string
    }

    /// The public duplicate lookup returns the title. Confirm the source URL before routing to any result.
    private func findCollected(_ url: URL, titled title: String) async -> ShelfItem.Key? {
        let query = String(title.prefix(80))
        var cursor = ""
        var seen = Set<String>()
        repeat {
            guard active, let page = try? await connection.client.shelf(query: query, after: cursor) else { return nil }
            if let row = page.items.first(where: { $0.link.map { sameLink($0, url) } == true }) { return row.key }
            guard let next = page.next, seen.insert(next).inserted else { return nil }
            cursor = next
        } while !Task.isCancelled
        return nil
    }

    private func matching(_ url: URL) -> InboxItem? {
        inbox.items.first { item in
            guard let link = item.address, sameLink(link, url) else { return false }
            return item.submission == nil || (!connection.isLocal && inbox.belongs(item, to: connection))
        }
    }

    private func sameLink(_ address: String, _ other: URL) -> Bool {
        if let video = InboxItem(title: "", address: address).video {
            return video == InboxItem(title: "", address: other.absoluteString).video
        }
        func identity(_ url: URL) -> String? {
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            parts.scheme = "https"
            parts.host = parts.host?.lowercased()
            if parts.port == 80 || parts.port == 443 { parts.port = nil }
            if let fragment = parts.fragment, !fragment.hasPrefix("/"), !fragment.hasPrefix("!") { parts.fragment = nil }
            parts.queryItems = parts.queryItems?.filter {
                let name = $0.name.lowercased()
                return !name.hasPrefix("utm_") && !["fbclid", "gclid", "spm"].contains(name)
            }
            if parts.queryItems?.isEmpty == true { parts.query = nil }
            return parts.string
        }
        guard let url = URL(string: address), let value = identity(url) else { return false }
        return value == identity(other)
    }

    private func saveEpisode(_ preview: Episode, forProcessing: Bool) {
        guard !busy, active, preview.knownTitle == nil,
              !forProcessing || (connection.canSubmitEpisodes && !connection.isLocal && preview.video != nil) else { return }
        (busy, problem) = (true, nil)
        let requestedTitle = cleanTitle.isEmpty ? (preview.video == nil ? preview.url.host() ?? t("单集链接", "Episode link") : t("YouTube 单集", "YouTube episode")) : cleanTitle
        Task {
            defer { busy = false }
            if connection.isLocal, let known = await session.collected(preview.url.absoluteString) {
                let key = await findCollected(preview.url, titled: known)
                guard active else { return }
                episode = Episode(url: preview.url, video: preview.video, knownTitle: known, known: key)
                return
            }
            guard active else { return }
            if let item = matching(preview.url) {
                pending = item.id
                if forProcessing, item.submission?.state != .sent { review = Review(id: item.id, episode: true) }
                return
            }
            guard let id = inbox.store(title: requestedTitle, address: preview.url.absoluteString,
                                       episodeSource: connection.isLocal ? showName : nil) else {
                problem = inbox.problem ?? t("链接没有存下。", "Could not save the link.")
                return
            }
            pending = id
            if forProcessing { review = Review(id: id, episode: true) }
            else if connection.isLocal {
                guard keepForExplicitCollection(id) else { return }
                await collectNow(id, title: requestedTitle)
            }
        }
    }

    private func previewPDF(_ url: URL) {
        guard active, !busy, pending == nil else { return }
        problem = nil
        do {
            let data = try SubscriptionPaneFile.read(url, limit: InboxFolder.maxBytes)
            guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
                problem = t("这个 PDF 打不开，可能已损坏或设了密码。", "This PDF may be damaged or password protected.")
                return
            }
            let page = document.page(at: 0)
            let thumbnail = page?.thumbnail(of: CGSize(width: 540, height: 700), for: .cropBox)
            let value = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = value == url.lastPathComponent || value == url.deletingPathExtension().lastPathComponent ? "" : value
            let name = url.pathExtension.lowercased() == "pdf" ? url.lastPathComponent : url.lastPathComponent + ".pdf"
            pdf = PDF(name: name, data: data, pages: document.pageCount, thumbnail: thumbnail)
        } catch let limit as InboxFolder.Problem {
            problem = Inbox.message(limit)
        } catch {
            problem = t("没有读到这份 PDF，请重新选择。", "Could not read the PDF. Choose the file again.")
        }
    }

    private func savePDF() {
        guard let pdf, active, !busy, session.hasLibrary, !cleanTitle.isEmpty else { return }
        problem = nil
        guard let id = pending ?? inbox.store(title: cleanTitle, files: [(pdf.name, pdf.data)]) else {
            problem = inbox.problem ?? t("PDF 没有存下。", "Could not save the PDF.")
            return
        }
        pending = id
        guard keepForExplicitCollection(id) else { return }
        collect(id, title: cleanTitle)
    }

    private func keepForExplicitCollection(_ id: UUID) -> Bool {
        // Do not let the share-import loop pick up this item while this screen is collecting it.
        if inbox.edit(id, { item in
            item.staysHere = true
            if route == .episode { item.markEpisode(source: showName, learning: learning) }
        }) { return true }
        problem = inbox.problem ?? t("请在「待提交」核对这份资料。", "Check this item in the inbox.")
        return false
    }

    private func collect(_ id: UUID, title: String) {
        guard !busy, active else { return }
        busy = true
        Task {
            defer { busy = false }
            await collectNow(id, title: title)
        }
    }

    private func collectNow(_ id: UUID, title: String) async {
        guard active else { return }
        let saved = await session.collectWithReceipt(id, from: inbox)
        guard active else { return }
        if let saved {
            fallbackTitle = title
            completed = ShelfItem.Key(kind: .doc, id: saved)
        } else if inbox.items.contains(where: { $0.id == id }) {
            problem = inbox.problem ?? t("资料仍在「待提交」。可稍后重试。", "This item is in the inbox. You can retry later.")
        } else {
            problem = t("这条待提交记录已变化，请关闭后到书架或待提交核对。", "This inbox item has changed. Check the library or inbox.")
        }
    }

    private func reloadPending() {
        inbox.reload()
        if let pending, !inbox.items.contains(where: { $0.id == pending }) { self.pending = nil }
    }
}

private struct IntakeSheet: ViewModifier {
    let form: SparkForm
    let fittedHeight: CGFloat
    let compact: Bool
    @Binding var height: PresentationDetent

    func body(content: Content) -> some View {
        if form == .pad || !compact {
            content.catalogPresentation(in: form, height: fittedHeight, detents: [.large])
        } else {
            content.presentationDetents([.height(300), .large], selection: $height)
                .presentationBackground(Color.tone(.paper))
                .presentationDragIndicator(.hidden)
        }
    }
}
