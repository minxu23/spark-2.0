import SparkMobile
import SwiftUI

/// The links in a text, one on each line: pages, and videos or playlists whose words are collected.
struct LinkIntake: Equatable {
    private(set) var pages = [URL]()
    private(set) var episodes = [URL]()
    /// The first line that can't be read, in words for the person.
    private(set) var problem = ""

    init(_ text: String) {
        var seen = Set<String>()
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty {
            let short = line.count > 28 ? line.prefix(28) + "…" : line[...]
            guard let parsed = URL(string: line), LocalTasks.valid(parsed) else {
                if problem.isEmpty { problem = "「\(short)」不是网页链接，地址以 https:// 开头" }
                continue
            }
            let url = SitePages.articleURL(parsed) ?? parsed
            if YouTubeGate.handles(url) {
                guard let episode = MeetingSource.links(line).first else {
                    if problem.isEmpty { problem = "「\(short)」不是视频或播放列表" }
                    continue
                }
                if seen.insert(episode.absoluteString).inserted { episodes.append(episode) }
            } else if seen.insert(Self.pageKey(url)).inserted { pages.append(url) }
        }
    }

    var isReady: Bool { problem.isEmpty && !(pages.isEmpty && episodes.isEmpty) }

    var summary: String {
        if !problem.isEmpty { return problem }
        let lists = episodes.filter { $0.path == "/playlist" }.count, videos = episodes.count - lists
        let parts = [pages.isEmpty ? "" : "\(pages.count)个网页", videos == 0 ? "" : "\(videos)期节目", lists == 0 ? "" : "\(lists)个播放列表"]
        return isReady ? parts.filter { !$0.isEmpty }.joined(separator: "，") : "每行一个链接"
    }

    /// The same key for a submitted link and one that was saved by an older version.
    static func pageKey(_ url: URL) -> String {
        if let article = SitePages.articleURL(url), var parts = URLComponents(url: article, resolvingAgainstBaseURL: false) {
            parts.host = "mp.weixin.qq.com"
            if parts.port == 443 { parts.port = nil }
            parts.fragment = nil
            return parts.string ?? article.absoluteString
        }
        return EpisodeIndex.address(url.absoluteString) ?? url.absoluteString
    }

    /// A PDF is kept as a paper, with the file beside the text.
    static func isPaper(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return url.pathExtension.lowercased() == "pdf" || (host == "arxiv.org" || host.hasSuffix(".arxiv.org")) && url.path.hasPrefix("/pdf/")
    }
}

/// How the links of one submission are kept.
struct LinkFiling {
    var kind = "剪藏", source = "", keepsPictures = false, weChatPictures = true, postPictures = true

    func savesPictures(_ url: URL) -> Bool {
        if SitePages.isPost(url) { return postPictures }
        return SitePages.articleURL(url) != nil ? weChatPictures : keepsPictures
    }
    var episodeKind = "播客", show = "", mode = EpisodeMode.subtitles, summarizes = true

    /// The model that gets the words of the episodes, when it is not on this Mac.
    @MainActor func approval(_ jobs: LibraryJobs) -> ModelConnection? {
        summarizes && mode != .link && jobs.episodeTarget.provider != .local ? jobs.episodeTarget : nil
    }
}

extension LibraryJobs {
    /// Collects pages one after the other, then the episodes. What could not be read goes back into the draft of links.
    func collect(_ links: LinkIntake, _ filing: LinkFiling, workspace: Workspace, approval: ModelConnection?,
                 read: @escaping @MainActor (URL) async throws -> WebCapture.ArchivePage = { try await WebCapture().readForArchive($0) },
                 pictureFetch: @escaping OfflineCapture.PictureFetch = OfflineCapture.download,
                 videos: @escaping MeetingSource.List = MeetingSource.list) {
        guard let library = workspace.local, accepts(library.location), links.isReady else { return }
        guard links.episodes.isEmpty || filing.approval(self) == approval else { importSummary = "模型已变化，请重新确认。"; return }
        guard links.episodes.isEmpty || approval?.model.isEmpty != true else { importSummary = "请在「我的 → 助手与模型」填写节目整理的模型名称。"; return }
        busy = true
        total = 0
        importSummary = ""
        importProgress = "正在读取链接"
        task = Task {
            let unread = await collectPages(links.pages, filing, library: library, read: read, pictureFetch: pictureFetch)
            var found: MeetingSource?, kept = false
            if let first = links.episodes.first, !Task.isCancelled {
                importProgress = "正在读取节目"
                do {
                    let source = try await MeetingSource.read(links.episodes, list: videos, progress: { self.importProgress = $0 })
                    for problem in source.problems { log.insert(problem, at: 0) }
                    if source.topics.isEmpty { throw LibraryWriter.Failure("没有找到可以收录的节目。") }
                    found = source
                } catch {
                    log.insert((first.host ?? "") + " · " + error.localizedDescription, at: 0)
                    keepLinks(links.episodes)
                    kept = true
                }
            }
            keepLinks(unread)
            if !links.pages.isEmpty, service.permits(library.location), workspace.jobs === self {
                // Shows what was saved, also after stopping.
                let fresh = try? await Task { try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library) }.value
                if let fresh, workspace.jobs === self { workspace.reload(fresh) }
            }
            saveStatus()
            let stopped = Task.isCancelled
            busy = false
            importProgress = ""
            task = nil
            // The episodes are a task of their own, which starts in the same turn.
            guard let found, let first = links.episodes.first, !stopped, workspace.jobs === self else {
                // Stopped or gone before the episodes started: their links stay.
                if !kept { keepLinks(links.episodes) }
                return
            }
            let show = filing.show.trimmingCharacters(in: .whitespacesAndNewlines)
            let own = found.title.isEmpty && filing.episodeKind == "播客" ? found.channel : found.title
            let name = show.isEmpty ? (own.isEmpty ? "单期节目" : own) : show
            collectMeeting(found.topics, name: name, source: first, mode: filing.mode, workspace: workspace, approval: approval,
                           feed: Subscription(title: name, kind: filing.episodeKind, url: first, format: "youtube"), summarizes: filing.summarizes, done: { [weak self] _, collected in
                self?.keepLinks(found.topics.filter { !collected.contains($0.id) }.map(\.url))
            })
            if !busy { keepLinks(links.episodes) }
        }
    }

    private func keepLinks(_ links: [URL]) {
        linkDraft = ((linkDraft.isEmpty ? [] : [linkDraft]) + links.map(\.absoluteString)).joined(separator: "\n")
    }

    /// Returns the links that were not saved.
    private func collectPages(_ pages: [URL], _ filing: LinkFiling, library: LocalLibrary,
                              read: @MainActor (URL) async throws -> WebCapture.ArchivePage,
                              pictureFetch: @escaping OfflineCapture.PictureFetch) async -> [URL] {
        let known = Set(library.articles.compactMap { $0.meta.episodeURL.map(LinkIntake.pageKey) })
        var unread = [URL](), saved = 0, old = 0, missing = 0
        var firstFailure: String?
        let board = board
        let run = pages.isEmpty ? nil : board.begin(title: "收录链接 · \(pages.count) 个网页", canPause: false,
                                                    items: pages.map { ($0.absoluteString, ($0.host ?? "") + $0.path) })
        for (number, url) in pages.enumerated() {
            if Task.isCancelled || !service.permits(library.location) { unread += pages[number...]; break }
            importProgress = "正在收录\(number + 1) / \(pages.count)　" + (url.host ?? "")
            if known.contains(LinkIntake.pageKey(url)) {
                old += 1
                if let run { board.end(url.absoluteString, of: run, .skipped, reason: "资料库里已有") }
                continue
            }
            let meter = CostMeter()
            if let run { board.start(url.absoluteString, of: run, meter: meter) }
            do {
                missing += try await ModelUsage.$meter.withValue(meter) { try await collectPage(url, filing, library: library, read: read, pictureFetch: pictureFetch) }
                saved += 1
                if let run { board.end(url.absoluteString, of: run, .done) }
            } catch {
                unread.append(url)
                if !Task.isCancelled {
                    let reason = (url.host ?? "") + " · " + error.localizedDescription
                    if firstFailure == nil { firstFailure = reason }
                    log.insert("没有收录 " + reason, at: 0)
                    if let run { board.end(url.absoluteString, of: run, .failed, reason: error.localizedDescription, kind: BatchRun.kind(of: error)) }
                }
            }
        }
        if !pages.isEmpty {
            importSummary = (Task.isCancelled ? "已停止 · " : "") + "网页：已收录\(saved) · 原来就有\(old) · 未完成\(unread.count)"
            if missing > 0 { importSummary += " · \(missing)张图片未存到本地" }
            if let firstFailure { importSummary += "\n" + firstFailure }
            log.insert(importSummary, at: 0)
        }
        if let run { board.finish(run, Task.isCancelled || !service.permits(library.location) ? .stopped : .done) }
        return unread
    }

    func collectPage(_ url: URL, _ filing: LinkFiling, library: LocalLibrary,
                             read: @MainActor (URL) async throws -> WebCapture.ArchivePage,
                             pictureFetch: @escaping OfflineCapture.PictureFetch) async throws -> Int {
        let isPaper = LinkIntake.isPaper(url)
        let given = filing.source.trimmingCharacters(in: .whitespacesAndNewlines)
        var source = given.isEmpty ? url.host ?? "" : given
        func place(_ title: String, kind: String, published: String = "") -> LibraryWriter.ArchiveDestination {
            LibraryWriter.archiveDestination(library, kind: kind, title: title, source: source, date: LibraryWriter.contentDay(published))
        }
        if isPaper {
            var file: OfflineCapture.Asset?, address = url
            // Papers often move to a versioned address or a file host.
            for _ in 0..<4 where file == nil {
                do { file = try await OfflineCapture.download(address, type: "application/pdf", limit: 50_000_000) }
                catch let moved as MediaMoved { address = moved.url }
            }
            guard let file else { throw LibraryWriter.Failure("地址跳转次数太多。") }
            let paper = try await Task.detached { try OfflineCapture.paper(file) }.value
            let title = PaperTitle.choose(paper.0, text: paper.1, url: url)
            let kind = "论文"
            let destination = place(title, kind: kind)
            try Task.checkCancellation()
            let link = try OfflineCapture.storeAttachment(file, title: title, at: destination.path, library: library)
            let text = LibraryWriter.document(title, kind: kind, source: source, body: paper.1, link: url.absoluteString)
            _ = try destination.create("---\npdf: \(link)\n" + text.dropFirst(4))
            return 0
        }
        let found = try await read(url)
        let page = found.page, kind = found.isPaper ? "论文" : filing.kind
        if given.isEmpty, SitePages.articleURL(url) != nil || SitePages.isPost(url), !page.author.isEmpty { source = page.author }
        let title = page.title.isEmpty ? DefaultTitle.link(url.absoluteString) ?? "网页" : page.title
        let destination = place(title, kind: kind, published: page.published)
        var text = LibraryWriter.document(title, kind: kind, source: source, body: page.markdown, link: (SitePages.articleURL(url) ?? page.url).absoluteString,
                                          published: page.published)
        let pictures = filing.savesPictures(url)
            ? try await OfflineCapture.images(in: text, origin: page.url, path: destination.path, library: library, fetch: pictureFetch)
            : OfflineCapture.SavedPictures(text: text, missing: 0)
        text = pictures.text
        try Task.checkCancellation()
        guard service.permits(library.location) else { throw LibraryIssue.changed }
        if let pdf = found.pdf {
            let link = try OfflineCapture.storeAttachment(pdf, title: title, at: destination.path, library: library)
            text = "---\npdf: \(link)\n" + text.dropFirst(4)
        }
        _ = try destination.create(text)
        if let notice = pictures.notice { log.insert(title + " · " + notice, at: 0) }
        return pictures.missing
    }
}

/// The fields that few people change. The words open it as well as the triangle.
struct MoreSettings<Content: View>: View {
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).frame(width: 12).accessibilityHidden(true)
                    Text("更多设置")
                }.padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(isOpen ? "已展开" : "已收起")
            if isOpen { content() }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A text field of several lines in a form.
struct FormEditor: View {
    let label: String
    var prompt = ""
    @Binding var text: String
    var height: CGFloat = 110

    var body: some View {
        TextEditor(text: $text).font(.system(size: 14)).scrollContentBackground(.hidden).padding(6).frame(minHeight: height)
            .overlay(alignment: .topLeading) {
                if text.isEmpty, !prompt.isEmpty {
                    Text(prompt).font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.leading, 11).padding(.top, 6).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field) }
            .accessibilityLabel(label)
    }
}

/// 收录, the first pane: one link on each line.
struct CollectLinks: View {
    let workspace: Workspace
    @Bindable var jobs: LibraryJobs
    /// Reads one page into the note, to be checked and changed before it is saved.
    let review: (URL, Bool) -> Void
    let done: () -> Void
    @State private var filing = LinkFiling()
    @State private var more = false
    @State private var proving: ProvingPage?

    var body: some View {
        let links = LinkIntake(jobs.linkDraft)
        let approval = links.episodes.isEmpty ? nil : filing.approval(jobs)
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        FormEditor(label: "链接", prompt: "https://", text: $jobs.linkDraft).accessibilityIdentifier("collect.links")
                        Text(links.summary).font(.callout).foregroundStyle(links.problem.isEmpty ? Theme.muted : Theme.gold)
                            .accessibilityIdentifier("collect.links.summary")
                        if let notice = links.pages.lazy.compactMap({ SitePages.notice(for: $0.absoluteString) }).first {
                            Text(notice).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        if let url = Self.provable(links) {
                            Button("打开网页自己验证") { proving = ProvingPage(url: url) }.buttonStyle(.link)
                                .disabled(jobs.hasServiceWork).accessibilityIdentifier("collect.links.proof")
                        }
                    }
                    if !links.episodes.isEmpty { episodes(approval) }
                    if !links.pages.isEmpty || links.episodes.isEmpty {
                        MoreSettings(isOpen: $more) { pages(links).padding(.top, 10) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12)
            }
            if !jobs.importSummary.isEmpty, !jobs.busy { Text(jobs.importSummary).font(.callout).foregroundStyle(Theme.muted) }
            HStack {
                if jobs.hasServiceWork {
                    Text("正在处理其他任务，结束后可以收录。链接保留在这里。").font(.callout).foregroundStyle(Theme.muted)
                }
                Spacer()
                PageButton(approval == nil ? "收录" : "发送并收录") {
                    let sent = jobs.linkDraft
                    jobs.linkDraft = ""
                    jobs.collect(links, filing, workspace: workspace, approval: approval)
                    if jobs.busy { done() } else { jobs.linkDraft = sent }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!links.isReady || jobs.hasServiceWork).accessibilityIdentifier("collect.links.start")
            }
        }
        .onAppear { if let kind = workspace.collectKind { filing.kind = kind } }
        .sheet(item: $proving) { item in
            ProofPageSheet(url: item.url) { page in keep(page, from: item.url) }
        }
    }

    /// A single page of a site that may ask the person for a proof.
    static func provable(_ links: LinkIntake) -> URL? {
        guard links.problem.isEmpty, links.episodes.isEmpty, links.pages.count == 1, let url = links.pages.first,
              SitePages.asksProof(url) else { return nil }
        return url
    }

    /// Saves what was read in the window, the same way as any other collected page.
    private func keep(_ page: WebCapture.Page, from url: URL) -> String? {
        // Another task may have started while the window was open. The page stays there until it can be kept.
        guard let library = workspace.local, jobs.accepts(library.location) else { return "正在处理其他任务，稍后再点「读取这一页」。" }
        let sent = jobs.linkDraft, links = LinkIntake(url.absoluteString)
        jobs.linkDraft = ""
        jobs.collect(links, filing, workspace: workspace, approval: nil, read: { _ in .init(page: page, isPaper: false, pdf: nil) })
        if jobs.busy { done() } else { jobs.linkDraft = sent }
        return jobs.busy ? nil : "没有开始保存，请稍后再试。"
    }

    @ViewBuilder private func episodes(_ approval: ModelConnection?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("节目").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                InvestmentLabelled("分类") {
                    Picker("节目分类", selection: $filing.episodeKind) { ForEach(["播客", "会议"], id: \.self) { Text($0) } }
                        .secondaryPicker().labelsHidden().fixedSize()
                }
                InvestmentLabelled("内容") {
                    Picker("内容", selection: $filing.mode) { ForEach(EpisodeMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .secondaryPicker().labelsHidden().fixedSize()
                }
            }
            InvestmentLabelled(filing.episodeKind == "会议" ? "会议名称" : "节目名称") {
                TextField("节目名称", text: $filing.show, prompt: Text("选填")).textFieldStyle(.roundedBorder).labelsHidden()
            }
            if filing.mode != .link {
                Toggle("翻译并写小结", isOn: $filing.summarizes)
                if filing.summarizes {
                    Text(approval?.disclosure ?? "由本机的 \(jobs.episodeTarget.description) 处理，内容不离开这台 Mac。")
                        .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            if filing.mode == .fallback { Text("无字幕时下载音轨并在本机转写，每个视频最多120 MiB。").font(.caption).foregroundStyle(Theme.muted) }
            Text("请只收录你有权保存的节目。").font(.caption).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pages(_ links: LinkIntake) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                InvestmentLabelled("分类") {
                    Picker("网页分类", selection: $filing.kind) { ForEach(["剪藏", "信息", "论文", "随手记", "会议", "播客"], id: \.self) { Text($0) } }
                        .secondaryPicker().labelsHidden().fixedSize()
                }
                InvestmentLabelled("来源名称") {
                    TextField("来源名称", text: $filing.source, prompt: Text("公众号名称或网站地址")).textFieldStyle(.roundedBorder).labelsHidden()
                }
            }
            if links.pages.contains(where: { SitePages.articleURL($0) != nil }) {
                Toggle("保存公众号正文图片", isOn: $filing.weChatPictures)
            }
            if links.pages.contains(where: SitePages.isPost) {
                Toggle("保存 X 帖子图片", isOn: $filing.postPictures)
            }
            if links.pages.isEmpty || links.pages.contains(where: { SitePages.articleURL($0) == nil && !SitePages.isPost($0) }) {
                Toggle("保存其他网页的同站图片", isOn: $filing.keepsPictures)
            }
            Text("论文的 PDF 链接会连同原件一起保存。").font(.caption).foregroundStyle(Theme.muted)
            if let url = links.pages.first, links.pages.count == 1, links.episodes.isEmpty, links.problem.isEmpty, !LinkIntake.isPaper(url) {
                Button("读取正文，核对后再保存") { review(url, filing.savesPictures(url)) }.buttonStyle(.link)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
