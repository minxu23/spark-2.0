import SwiftUI
import WebKit
import SparkMobile
import PDFKit

struct ReaderNote: Identifiable, Decodable {
    let id: String
    let label: String
    let quote: String
    let comment: String
}
struct ReaderJump: Identifiable {
    let id = UUID()
    let target: String
}

struct LibraryReader: View {
    let workspace: Workspace
    let article: Article
    let library: LocalLibrary
    @Binding var textWidth: CGFloat
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.colorScheme) private var scheme
    @State private var pdf: PDFItem?
    @State private var media: LibraryMedia?
    @State private var external: URL?
    @State private var failed = false
    @State private var related: [PeriodicReview.Related] = []

    private var showsRelated: Bool {
        article.kind != "简报" && !failed && prefs.layout.related
    }

    private var recommendationCandidates: [Article] {
        guard showsRelated else { return [] }
        return workspace.articles.filter { candidate in
            candidate.id != article.id && workspace.jobs?.organization.entries[candidate.id]?.folded != true
                && candidate.documents.contains { document in
                    document.pdf != nil || document.video != nil || document.markdown.contains { !$0.isWhitespace }
                }
        }
    }

    var body: some View {
        let style = prefs.readingLayout(podcast: article.kind == "播客")
        let night = style.sheet == "深色" || (style.sheet == "跟随" && scheme == .dark)
        let paper = Color(nsColor: ReaderSurface.color(style.sheet, night: night, palette: prefs.palette))
        let candidates = recommendationCandidates
        let readable = Set(candidates.map(\.id))
        let items = Array(related.filter { readable.contains($0.id) }.prefix(3))
        VStack(spacing: 0) {
            if let item = EpisodeCompletion(article) {
                EpisodeCompletionBar(workspace: workspace, article: article, item: item).id(article.id)
                Divider()
            }
            content(style: style, night: night, footer: items)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
            .scrollContentBackground(.hidden)
        .background(paper)
        .modifier(RemovedPictureBar(workspace: workspace, articleID: article.id))
        .foregroundStyle(Theme.ink)
        .environment(\.colorScheme, night ? .dark : .light)
        .task(id: readable) {
            guard !candidates.isEmpty else { return }
            let result = await PeriodicReview.related(article, in: candidates, semantic: false)
            if !Task.isCancelled, workspace.local?.generation == library.generation { related = result }
        }
        .sheet(item:$media) { LibraryMediaPlayer(media:$0,title:article.title) }
        .sheet(item: $pdf) { item in
            VStack(spacing: 0) {
                HStack {
                    Text(article.title).lineLimit(1).font(.headline)
                    Spacer()
                    Button("完成") { pdf = nil }.keyboardShortcut(.cancelAction)
                }.padding()
                PDFReader(item: item, workspace: workspace)
            }.frame(minWidth: 560, idealWidth: 820, minHeight: 500, idealHeight: 780)
        }
        .alert("在浏览器中打开外部链接？", isPresented: Binding(get: { external != nil }, set: { if !$0 { external = nil } })) {
            Button("取消", role: .cancel) {}
            Button("打开") { if let external, ReaderPreferences.allowsBrowser { NSWorkspace.shared.open(external) } }
        } message: { Text(external?.absoluteString ?? "") }
    }

    @ViewBuilder private func content(style: ReaderPreferences.Layout, night: Bool,
                                      footer: [PeriodicReview.Related]) -> some View {
        if failed {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("排版未能加载，正在显示原文。").foregroundStyle(.secondary)
                    Text(article.title).font(article.kind == "简报" ? prefs.briefFont(34 * style.scale, .bold) : .title)
                        .chineseSigns(article.kind == "简报" ? prefs.briefHeading : "system")
                    ForEach(article.documents.indices, id: \.self) { i in
                        Text(verbatim: article.documents[i].markdown).textSelection(.enabled)
                    }
                    if article.kind == "简报" && !article.documents.isEmpty {
                        Button("读完，返回今天 →") { workspace.completeLocalBrief(article, in: library) }
                            .buttonStyle(.link)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }.frame(maxWidth: style.width, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    .padding(36)
                    .frame(maxWidth: .infinity)
            }
        } else {
            RichArticle(workspace: workspace, article: article, library: library, style: style,
                        green: prefs.green, palette: prefs.palette, night: night, jump: workspace.readerJump, language: workspace.readingLanguage,
                        pdf: $pdf, external: $external, failed: $failed, media: $media,
                        episodeInfoRequest: article.kind == "播客" ? workspace.episodeInfoRequest : nil,
                        columnRequest: workspace.columnRequest,
                        measureTextWidth: { textWidth = $0 },
                        trialFonts: prefs.trialFonts, footer: footer.map {
                            .init(id: $0.id, label: $0.item.kind + "，" + $0.item.source,
                                  title: $0.item.title, summary: $0.item.summary, reason: $0.reason, saved: workspace.later.contains($0.id))
                        }, hidesColumn: workspace.focus || prefs.layout.column == false || workspace.route.inspector != nil,
                        setColumn: { workspace.showColumn($0, prefs) })
        }
    }
}

extension Workspace {
    func recordReaderSpot(_ article: Article, _ spot: ReadingSpot) {
        guard isLocal, route.articleID == article.id else { return }
        // 旧库曾用进度判断已读。先保存旧状态，再更新本次的位置。
        if article.kind == "简报", journal?.flag("briefRead", article.id) == nil {
            let read = hasReadBrief(article)
            journal?.setFlag("briefRead", article.id, value: read)
        }
        recordSpot(article, spot)
    }

    @discardableResult
    func completeLocalBrief(_ article: Article, in library: LocalLibrary) -> Bool {
        guard article.kind == "简报", !article.documents.isEmpty,
              local?.generation == library.generation, selected?.id == article.id else { return false }
        markTodayBriefRead(article)
        go(.today)
        return true
    }
}

struct PDFItem: Identifiable {
    let asset: LibraryAsset
    let document: PDFDocument
    var id: String { asset.path }

    @MainActor func owns(_ workspace: Workspace) -> Bool {
        workspace.local?.location == asset.location && workspace.local?.assets[id] == asset.inode
    }

    @MainActor func savePage(_ page: Int, in workspace: Workspace) {
        guard owns(workspace), page >= 0, page < document.pageCount else { return }
        workspace.journal?.savePage(id, page)
    }
}

/// WebKit 的内容进程通过本地 scheme 读取随包字体和本次试用的字体字节。
@MainActor final class ReaderFonts: NSObject, WKURLSchemeHandler {
    var trials: [String: ReaderPreferences.TrialFont] = [:]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let font = font(at: url),
              let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:[
                "Content-Type":"font/" + font.format, "Access-Control-Allow-Origin":"*",
                "Content-Length":String(font.bytes.count)
              ]) else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
        task.didReceive(response)
        task.didReceive(font.bytes)
        task.didFinish()
    }

    private func font(at url: URL) -> (bytes: Data, format: String)? {
        if url.host == "trial", let font = trials.values.first(where: { url.path == "/" + $0.resource }) {
            return (font.data, font.format)
        }
        guard url.host == "bundle", ["SourceHanSansCN-Medium.otf","LXGWWenKai-Regular.ttf"].contains(url.lastPathComponent),
              let file = Bundle.spark.url(forResource: url.lastPathComponent, withExtension: nil, subdirectory: "Fonts"),
              let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return (bytes, file.pathExtension)
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

struct PDFReader: NSViewRepresentable {
    let item: PDFItem
    let workspace: Workspace

    final class SafeView: PDFView {
        override func perform(_ action: PDFAction) {} // PDF 内不能直接启动外部应用。
        var changed: ((Int)->Void)?
        @objc func didChange() {
            if let document, let currentPage { changed?(document.index(for: currentPage)) }
        }
    }
    func makeNSView(context: Context) -> SafeView {
        let view = SafeView()
        guard item.owns(workspace) else { return view }
        view.document = item.document
        view.autoScales = true
        let page = workspace.journal?.page(item.id) ?? 0
        if page > 0, page < item.document.pageCount, let target = item.document.page(at: page) {
            view.go(to: target)
        }
        view.changed = { [weak workspace, item] n in
            if let workspace { item.savePage(n, in: workspace) }
        }
        NotificationCenter.default.addObserver(view, selector: #selector(SafeView.didChange),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }
    func updateNSView(_ view: SafeView, context: Context) {}
    static func dismantleNSView(_ view: SafeView, coordinator: ()) {
        view.didChange()
        view.changed = nil
        NotificationCenter.default.removeObserver(view)
    }
}

struct RichArticle: NSViewRepresentable {
    struct RelatedLink: Encodable, Equatable {
        let id: String
        let label: String
        let title: String
        let summary: String
        let reason: String
        let saved: Bool
    }

    let workspace: Workspace
    let article: Article
    let library: LocalLibrary
    let style: ReaderPreferences.Layout
    let green: Bool
    var palette: AppPalette = .cloud
    let night: Bool
    let jump: ReaderJump?
    var language: String = "zh"
    @Binding var pdf: PDFItem?
    @Binding var external: URL?
    @Binding var failed: Bool
    var media: Binding<LibraryMedia?> = .constant(nil)
    var episodeInfoRequest: UUID?
    var columnRequest: Workspace.ColumnRequest?
    var measureTextWidth: (CGFloat) -> Void = { _ in }
    var trialFonts: [String: ReaderPreferences.TrialFont] = [:]
    var footer: [RelatedLink] = []
    var hidesColumn = false
    var setColumn: (_ open: Bool) -> Void = { _ in }
    var loadPicture = MissingPicture.load
    var loadPostPicture = MissingPicture.loadBrandAsset

    var appearance: [String:String] {
        Self.appearance(kind: article.kind, style: style, green: green, palette: palette, night: night,
                        focus: workspace.focus || hidesColumn, trialFonts: trialFonts)
    }

    /// Also used for the articles in the vault, so that both read the same.
    static func appearance(kind: String, style: ReaderPreferences.Layout, green: Bool, palette: AppPalette, night: Bool,
                           focus: Bool = false, trialFonts: [String: ReaderPreferences.TrialFont]) -> [String:String] {
        func face(_ name: String) -> String {
            if let trial = trialFonts[name] { return trial.resource }
            if name == "LXGWWenKai-Regular" { return "SparkKai" }
            if name == "SourceHanSansCN-Medium" { return "SparkSans" }
            if name == "system" && kind == "播客" { return "var(--episode-ui-font)" }
            guard name != "system", let font = NSFont(name: name, size: 16) else { return "system-ui" }
            return "\"\(font.familyName ?? name)\""
        }
        let accent = night ? (green ? "#74DEB1" : "#8DAEF0") : (green && !palette.green ? "#006E48" : palette.hex(palette.accent))
        let ink = night ? "#EBEBEE" : palette.hex(palette.ink)
        let defaultHeading = style.explicitHeading != true && style.heading == ReaderPreferences.Layout().heading
        let heading = face(kind == "简报" && defaultHeading ? "system" : style.heading)
        let signal = if night {
            accent
        } else if kind == "播客" && palette == .forest {
            palette.hex(palette.control)
        } else {
            green ? "#06784E" : "#155BD7"
        }
        return ["episodeFocus":focus ? "1" : "0", "signal":signal, "paper":ReaderSurface.paper(style.sheet, night: night, palette: palette), "heading": heading, "body": face(style.body), "size":"\(style.size)px",
                "bold": ReaderPreferences.hasNoBold(style.body, imported: trialFonts[style.body] != nil) ? "-apple-system,\"PingFang SC\"" : "var(--body)",
                "width":"\(style.width)px", "line":"\(style.line)", "scale":"\(style.scale)",
                "gap":"\(style.gap)em", "align":style.justified ? "justify" : "start",
                "accent":accent, "headingInk":style.tinted ? accent : ink, "ink":ink,
                "muted": night ? "#B6BAC2":palette.hex(palette.muted), "rule":night ? "#40444B":palette.hex(palette.rule),
                "mark":night ? "#63512D":"#F4DFAD", "panel":night ? "#363A40":palette.hex(palette.soft)]
    }

    static let page: String? = {
        func read(_ name: String) throws -> String {
            guard let file = Bundle.spark.url(forResource: name, withExtension: nil, subdirectory: "ReaderAssets")
            else { throw CocoaError(.fileNoSuchFile) }
            return try String(contentsOf: file, encoding: .utf8)
        }
        // 页面只包含随包发布的代码。正文经 WebKit 参数传入，不拼接进脚本或 HTML。
        return try? """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src blob:; media-src blob:; font-src data: spark-type:; base-uri 'none'; form-action 'none'">
        <style>\(read("math.css"))\n\(read("reader.css"))\n\(layoutCSS)
        \(read("episode-rail.css"))
        \(read("episode-player.css"))
        \(read("episode-type.css"))
        \(read("reader-rail.css"))</style></head>
        <body><main><header></header></main>
        <script>\(read("markdown.js"))</script><script>\(read("math.js"))</script>
        <script>\(read("reader-rail.js"))</script><script>\(read("episode-rail.js"))</script><script>\(read("episode-type.js"))</script>
        <script>\(read("episode-player.js"))</script>
        <script>\(read("episode.js"))</script><script>\(read("reader.js"))</script><script>\(read("annotations.js"))</script>
        <script>\(layoutScript)</script></body></html>
        """
    }()

    private static let layoutCSS = """
    @media(min-width:541px){main{padding-top:44px}}
    @media(min-width:720px){main{width:min(calc(100% - 128px),var(--width))}}
    @media(max-width:540px){main{width:min(calc(100% - 38px),var(--width))}}
    [data-reader-kind="播客"] :is(main,.episode-row){max-width:var(--width)}
    [data-reader-kind="播客"] main > .episode-type-heading > h1,
    [data-reader-kind="播客"] main > .episode-type-body > :is(h1,h2,h3,h4):not(.part,.episode-type-turn),
    [data-reader-kind="播客"] .episode-type-points > li > strong:first-child,
    [data-reader-kind="播客"] .episode-type-points > li > p:first-child > strong:first-child{font-family:var(--heading),var(--episode-ui)}
    [data-reader-kind="播客"] main > article.episode-type-body > .episode-type-lead{font-size:var(--size);line-height:var(--line)}
    [data-reader-kind="简报"] main > header{padding-bottom:0;margin-bottom:22px;border-bottom:0}
    [data-reader-kind="简报"] article > .brief-stamp{color:var(--muted);font:13px/1.65 system-ui;text-align:start}
    [data-reader-kind="简报"] article > :is(h1,h2):not(.part){
      border-top:1px solid var(--rule);padding-top:18px;margin-top:28px;font-size:calc(22px * var(--scale))
    }
    [data-reader-kind="简报"] article > h3{font-size:calc(19px * var(--scale))}
    [data-reader-kind="简报"] article a:not([data-footnote-ref]){
      text-decoration:underline;text-decoration-thickness:1px;text-underline-offset:.22em
    }
    #reader-brief-end{border-top:1px solid var(--rule);margin-top:40px;padding-top:18px;text-align:end;font:600 14px/1.65 system-ui}
    """

    // 只在正文之外渲染推荐。分稿、双语配对和已有标注节点继续由原阅读脚本管理。
    private static let layoutScript = """
    const installedTrialFaces = new Set()
    let readerLayoutChange = 0, readerPlace = null
    function installTrialFaces(names) {
      for (const name of names) {
        if (installedTrialFaces.has(name)) continue
        document.fonts.add(new FontFace(name, 'url(spark-type://trial/' + name + ')'))
        installedTrialFaces.add(name)
      }
    }
    function updateReaderLayout(style, fonts, mode, target) {
      const change = ++readerLayoutChange
      if (style) {
        const current = document.documentElement.style
        const changed = key => key in style && current.getPropertyValue('--' + key) !== style[key]
        const reflows = ['heading','body','size','width','line','scale','gap','align','episodeFocus'].some(changed)
        const fontChanged = ['heading','body'].some(changed)
        const anchor = reflows && ready && parts.length && scrollY > 0 && !mode && !target ? spot() : null
        installTrialFaces(fonts)
        appearance(style)
        column?.place()
        if (anchor?.block >= 0 || anchor?.part > 0) {
          restore(anchor)
          const y = scrollY
          const language = document.documentElement.dataset.language
          if (fontChanged) document.fonts.ready.then(() => {
            if (readerLayoutChange === change && scrollY === y && document.documentElement.dataset.language === language) restore(anchor)
          })
        }
      }
      if (mode) setLanguage(mode)
      if (target) {
        readerPlace = null
        document.getElementById('reader-jump-status')?.remove()
        if (document.getElementById(target)) {
          jump(target)
        } else {
          const status = make('div','未能定位原文，仍可在「笔记」查看摘录。','message')
          status.id = 'reader-jump-status'
          status.setAttribute('role', 'status')
          document.body.prepend(status)
          status.style.cssText = 'position:fixed;bottom:16px;left:16px;right:16px;z-index:1'
        }
      }
    }
    function showReaderRelated(items) {
      let footer = document.getElementById('reader-related')
      const focused = footer?.contains(document.activeElement) ? document.activeElement.dataset.control : null
      footer?.remove()
      if (!items.length) { column?.related(); return }
      footer = make('section')
      footer.id = 'reader-related'
      footer.setAttribute('aria-label', '相关推荐')
      footer.append(make('h2','相关推荐'))
      for (const item of items) {
        const row = make('section')
        const title = make('button', item.title, 'related-title')
        title.dataset.control = 'open:' + item.id
        title.title = item.reason
        title.onclick = () => bridge({type:'openRelated', id:item.id})
        const save = make('button', item.saved ? '已保存' : '稍后再读', 'related-save')
        save.dataset.control = 'save:' + item.id
        save.setAttribute('aria-label','稍后再读，' + item.title)
        save.setAttribute('aria-pressed', item.saved)
        save.onclick = () => bridge({type:'saveRelated', id:item.id})
        row.append(title, save)
        if (item.summary) row.append(make('p', item.summary))
        row.append(make('div', item.label, 'related-source'))
        footer.append(row)
      }
      document.querySelector('main').append(footer)
      column?.related()
      if (focused) [...footer.querySelectorAll('button')].find(b => b.dataset.control === focused)?.focus({preventScroll:true})
    }
    function showReaderDocument(model) {
      document.documentElement.dataset.readerKind = model.kind
      const loaded = showArticle(model)
      if (model.column) {
        const main = document.querySelector('main')
        let lastWidth = 0
        const observer = new ResizeObserver(([entry]) => {
          const width = entry.contentRect.width
          if (width <= 0 || width === lastWidth) return
          lastWidth = width
          bridge({type:'readerTextWidth',width}).catch(() => {})
          // The text was reflowed, by the window, the sidebar or focus. Stay at the same sentence.
          if (ready && readerPlace && readerPlace.edition === (episode?.current || null)) restore(readerPlace)
        })
        observer.observe(main)
        window.addEventListener('scroll', () => {
          if (ready && Math.abs(main.getBoundingClientRect().width - lastWidth) < 1) readerPlace = scrollY > 0 ? spot() : null
        }, {passive:true})
      }
      if (model.kind === '简报' && model.docs.length) {
        const main = document.querySelector('main')
        const lead = main.querySelector('article > p:first-child')
        if (/^生成时间[：:]/.test(lead?.textContent.trim())) lead.classList.add('brief-stamp')
        const footer = make('footer')
        footer.id = 'reader-brief-end'
        const finish = make('button', '读完，返回今天 →')
        finish.onclick = async () => {
          if (!ready) return
          try {
            await bridge(spot())
            await bridge({type:'finishBrief'})
          } catch {}
        }
        // 来源跳转前记住当前正文块，以便返回时恢复。
        main.addEventListener('click', event => {
          if (ready && event.target.closest?.('article a')) bridge(spot()).catch(() => {})
        }, true)
        footer.append(finish)
        main.append(footer)
      }
      return loaded
    }
    """

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "spark", contentWorld: .page)
        view.navigationDelegate = nil
        view.stopLoading()
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        if c.parent.jump?.id != jump?.id { c.pendingJump = jump?.target }
        c.parent = self
        c.applyUpdates(to: view)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        var parent: RichArticle
        var loaded = false
        var lastError: String?
        var pendingJump: String?
        private let fonts = ReaderFonts()
        private var appliedAppearance: [String: String] = [:]
        private var appliedLanguage = ""
        private var appliedFooter: [RelatedLink] = []
        private var handledEpisodeInfoRequest: UUID?
        private var handledColumnRequest: Workspace.ColumnRequest?
        /// The picture under the last click for a menu. The page says it just before the menu opens.
        private var pointed: (part: Int, href: String, article: String, at: Date)?
        init(_ parent: RichArticle) {
            self.parent = parent
            handledEpisodeInfoRequest = parent.episodeInfoRequest
            handledColumnRequest = parent.columnRequest
        }

        func applyUpdates(to view: WKWebView) {
            view.underPageBackgroundColor = ReaderSurface.color(parent.style.sheet, night: parent.night, palette: parent.palette)
            guard loaded else { return }
            fonts.trials = parent.trialFonts
            let appearance = parent.appearance
            let language = parent.language
            let target = pendingJump
            if appliedAppearance != appearance || appliedLanguage != language || target != nil {
                view.callAsyncJavaScript("updateReaderLayout(style, fonts, mode, target)", arguments: [
                    "style": appliedAppearance != appearance ? appearance as Any : NSNull(),
                    "fonts": fonts.trials.values.map(\.resource),
                    "mode": appliedLanguage != language ? language : "",
                    "target": target ?? ""
                ], in: nil, in: .page, completionHandler: nil)
                appliedAppearance = appearance
                appliedLanguage = language
                pendingJump = nil
            }
            if appliedFooter != parent.footer, let data = try? JSONEncoder().encode(parent.footer),
               let model = try? JSONSerialization.jsonObject(with: data) {
                view.callAsyncJavaScript("showReaderRelated(items)", arguments: ["items": model],
                                         in: nil, in: .page, completionHandler: nil)
                appliedFooter = parent.footer
            }
            if let request = parent.episodeInfoRequest, request != handledEpisodeInfoRequest {
                handledEpisodeInfoRequest = request
                view.evaluateJavaScript("window.showEpisodeInfo?.()", completionHandler: nil)
            }
            if let request = parent.columnRequest, request != handledColumnRequest {
                handledColumnRequest = request
                view.evaluateJavaScript("column?.toggle(\(request.open))", completionHandler: nil)
            }
        }

        func makeView() -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.setURLSchemeHandler(fonts, forURLScheme:"spark-type")
            config.userContentController.addScriptMessageHandler(self,contentWorld:.page,name:"spark")
            let view = ReaderWebView(frame:.zero,configuration:config)
            view.pictureItem = { [weak self] in self?.pictureItem() }
            view.navigationDelegate = self
            view.underPageBackgroundColor = ReaderSurface.color(parent.style.sheet, night: parent.night, palette: parent.palette)
            if let page = RichArticle.page { view.loadHTMLString(page, baseURL:nil) }
            else { Task { parent.failed = true } }
            return view
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            !loaded && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }
        func pictureItem() -> NSMenuItem? {
            guard let pointed, Date().timeIntervalSince(pointed.at) < 2, pointed.article == parent.article.id,
                  parent.workspace.canRemovePicture(of: parent.article) else { return nil }
            let item = NSMenuItem(title: "删除这张图片", action: #selector(removePointedPicture), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            return item
        }

        @objc private func removePointedPicture() {
            guard let pointed, pointed.article == parent.article.id else { return }
            let article = parent.article, ws = parent.workspace
            Task { await ws.removePicture(pointed.href, part: pointed.part, of: article) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.failed = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                let article = parent.article
                let library = parent.library
                let transcript = await TranscriptEvidence.read(article, in: library)
                guard parent.article.id == article.id, parent.library.generation == library.generation else { return }
                render(webView, transcript: transcript)
            }
        }

        private func render(_ webView: WKWebView, transcript: String?) {
            let article = parent.article
            let ws = parent.workspace
            guard ws.selected?.id == article.id, ws.local?.generation == parent.library.generation else { return }
            ws.readerNotes = []
            do {
                let docs = try JSONSerialization.jsonObject(with: JSONEncoder().encode(article.documents))
                let personal = article.documents.map { ws.journal?.marks($0.path) ?? [] }
                fonts.trials = parent.trialFonts
                appliedAppearance = parent.appearance
                appliedLanguage = parent.language
                var model: [String:Any] = ["title":article.title, "kind":article.kind, "docs":docs, "column":true, "style":appliedAppearance, "remark":article.remark,
                    "trialFaces":fonts.trials.values.map(\.resource),
                    "personal":try JSONSerialization.jsonObject(with: JSONEncoder().encode(personal)),
                    "source":article.kind == "播客" ? article.source : article.source + "　/　" + article.kind,
                    "tags":article.tags.map { "#" + $0 }.joined(separator:"　"),
                    "info":article.kind == "简报" ? article.briefDate.map {
                        $0.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN")))
                    } ?? "" : article.dateLabel + " 更新　·　本机资料"]
                if article.kind == "剪藏", let doc = article.documents.first {
                    let language = ArticleTranslation.sourceLanguage(doc.markdown)
                    model["originalLanguage"] = language
                    if let url = article.meta.episodeURL, SitePages.isPost(url), language != "und",
                       let label = Locale(identifier: "zh-Hans").localizedString(forLanguageCode: language),
                       let info = model["info"] as? String {
                        model["info"] = info + "　·　原文：" + label
                        // Old auto-titles ended at character 40. Do not rename the file or replace a custom title.
                        if article.title.count == 41, article.title.hasSuffix("…"),
                           let line = doc.markdown.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(article.title.dropLast()) }) {
                            model["title"] = SitePages.postTitle(String(line))
                        }
                    }
                }
                if let transcript { model["rawTranscript"] = transcript }
                if article.kind == "播客" {
                    model["durationSeconds"] = article.meta.seconds
                    model["episodeTopics"] = article.episodeList("话题")
                    model["episodeGuests"] = article.episodeList("嘉宾")
                    if let times = article.readerChapterTimes { model["chapterTimes"] = times }
                    if let labels = article.readerChapterLabels { model["chapterLabels"] = labels }
                }
                if let saved = ws.savedSpots[article.id] {
                    model["saved"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved))
                }
                if let e = ws.pendingCitation {
                    model["citation"] = ["part": e.part, "quote": e.text, "target": e.target ?? "",
                                         "index": e.occurrence, "total": e.count] as [String:Any]
                    ws.pendingCitation = nil
                }
                webView.callAsyncJavaScript("installTrialFaces(model.trialFaces); return await showReaderDocument(model)",
                                           arguments:["model":model],in:nil,in:.page) { [weak self, weak webView] result in
                    switch result {
                    case .success:
                        self?.loaded = true
                        if let webView { self?.applyUpdates(to: webView) }
                    case .failure(let error):
                        self?.lastError = String(describing:error)
                        self?.parent.failed = true
                    }
                }
            } catch { parent.failed = true }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            let article = parent.article
            let ws = parent.workspace
            guard message.frameInfo.isMainFrame, ws.selected?.id == article.id,
                  ws.local?.generation == parent.library.generation,
                  let event = message.body as? [String:Any], let type = event["type"] as? String else {
                replyHandler(nil,"页面已关闭"); return
            }
            switch type {
            case "readerTextWidth":
                if let width = event["width"] as? Double, width.isFinite, width > 0 {
                    parent.measureTextWidth(CGFloat(width))
                }
            case "finishBrief":
                guard loaded, ws.completeLocalBrief(article, in: parent.library) else {
                    replyHandler(nil, "简报已关闭")
                    return
                }
            case "column":
                parent.setColumn(event["open"] as? Bool == true || parent.hidesColumn)
            case "openRelated", "saveRelated":
                guard let id = event["id"] as? String, parent.footer.contains(where: { $0.id == id }),
                      let item = ws.articles.first(where: { $0.id == id }),
                      ws.jobs?.organization.entries[id]?.folded != true else {
                    replyHandler(nil, "推荐已更新")
                    return
                }
                if type == "openRelated" { ws.open(item) }
                else { ws.toggleFlag(item, star: false) }
            case "revealTranslation":
                ws.readingLanguage = "both"
            case "episodePlayer":
                guard article.kind == "播客" else { replyHandler(nil,"并非播客"); return }
                do {
                    replyHandler(try episodePlayback(event: event, article: article,
                                                     library: parent.library, workspace: ws), nil)
                } catch { replyHandler(nil,"音轨不可用") }
                return
            case "episodeLanguage":
                guard article.kind == "播客", ws.episodeLanguageID == article.id,
                      ws.bilingualArticleID == article.id, let mode = event["mode"] as? String,
                      ["zh", "en", "both"].contains(mode) else {
                    replyHandler(nil,"当前稿件没有双语内容")
                    return
                }
                ws.readingLanguage = mode
            case "bilingual":
                ws.episodeLanguageID = event["inline"] as? Bool == true ? article.id : nil
                ws.bilingualArticleID = event["available"] as? Bool == true ? article.id : nil
                replyHandler(ws.readingLanguage,nil)
                return
            case "saveMark":
                guard let n = event["part"] as? Int, article.documents.indices.contains(n),
                      let payload = event["mark"] as? [String:Any],
                      let data = try? JSONSerialization.data(withJSONObject:payload),
                      var mark = try? JSONDecoder().decode(LocalMark.self,from:data),
                      !mark.quote.isEmpty, mark.quote.utf16.count <= 8192, mark.comment.utf16.count <= 8000,
                      mark.start >= 0, mark.block >= 0, mark.total > 0 else {
                    replyHandler(nil,"选区无效"); return
                }
                if mark.id.isEmpty { mark.id = "mine-" + UUID().uuidString }
                do {
                    try ws.journal?.save(mark,path:article.documents[n].path)
                    replyHandler(mark.id,nil)
                } catch { replyHandler(nil,"批注保存失败") }
                return
            case "research":
                guard let n = event["part"] as? Int, article.documents.indices.contains(n),
                      let quote = event["quote"] as? String, quote.utf16.count <= 8192 else {
                    replyHandler(nil,"选区无效"); return
                }
                ws.research.capture = .init(articles: [article], part: n, quote: quote,
                                            before: event["before"] as? String ?? "", after: event["after"] as? String ?? "")
            case "notes":
                if let value = event["notes"], let data = try? JSONSerialization.data(withJSONObject:value),
                   let notes = try? JSONDecoder().decode([ReaderNote].self,from:data) { ws.readerNotes = notes }
            case "position":
                if let n = event["part"] as? Int, article.documents.indices.contains(n),
                   let block = event["block"] as? Int, let percent = event["percent"] as? Int,
                   let offset = event["offset"] as? Double, offset.isFinite {
                    ws.recordReaderSpot(article, .init(part:n,block:block,offset:offset,percent:percent,edition:event["edition"] as? String))
                }
            case "pictureMenu":
                if let n = event["part"] as? Int, article.documents.indices.contains(n),
                   let href = event["href"] as? String, !href.isEmpty, href.utf16.count <= 8192 {
                    pointed = (n, href, article.id, Date())
                } else { pointed = nil }
            case "keepPicture":
                guard let n = event["part"] as? Int, article.documents.indices.contains(n),
                      let href = event["href"] as? String else { replyHandler(nil,"图片引用不完整"); return }
                let library = parent.library, load = parent.loadPicture, path = article.documents[n].path
                Task {
                    do {
                        let permits: @MainActor @Sendable () -> Bool = { [weak ws] in
                            ws?.jobs?.service.permits(library.location) == true && ws?.local?.location == library.location
                        }
                        try await OfflineCapture.keepPicture(href, in: path, of: article, library: library,
                                                             load: load, permits: permits)
                        let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library)
                        guard permits() else { throw LibraryIssue.changed }
                        replyHandler(["action":"kept"], nil)
                        ws.reload(fresh, editedPath: path)
                    } catch { replyHandler(nil, "图片没有下载成功") }
                }
                return
            case "asset":
                guard let n = event["part"] as? Int, article.documents.indices.contains(n),
                      let href = event["href"] as? String, let inline = event["inline"] as? Bool else {
                    replyHandler(nil,"附件引用不完整"); return
                }
                let source = article.documents[n].path
                if !inline, article.kind == "播客", article.track(parent.library) != nil,
                   let marker = href.firstMatch(of: /(?:[?&#]t=)(\d{1,7})s?(?:$|&)/),let seconds = Double(marker.1) {
                    ws.catalog.audio.toggle(article,library:parent.library,start:seconds)
                    replyHandler(["action":"open"],nil); return
                }
                if !inline, let url = Workspace.webURL(href) {
                    guard ReaderPreferences.allowsBrowser else { replyHandler(nil, "外部浏览器已禁用"); return }
                    parent.external = url
                    replyHandler(["action":"external"],nil); return
                }
                if !inline, let (target, index) = parent.library.linkedDocument(href,from:source) {
                    if target.id == article.id { ws.readerJump = ReaderJump(target:"part-\(index)") }
                    else {
                        if index > 0 { ws.savedSpots[target.id] = ReadingSpot(part:index,block:-1) }
                        ws.open(target)
                    }
                    replyHandler(["action":"open"],nil); return
                }
                if inline, let origin = article.meta.episodeURL, let url = URL(string: href),
                   PagePictureSource.postImage(url, from: origin), article.documents[n].markdown.contains(href) {
                    guard event["fill"] as? Bool == true else { replyHandler(["action":"fill"], nil); return }
                    let generation = parent.library.generation, fetch = parent.loadPostPicture
                    Task {
                        do {
                            let bytes = try await fetch(url)
                            guard ws.local?.generation == generation, ws.selected?.id == article.id,
                                  let mime = LibraryAsset.pictureKind(bytes) else { throw LibraryIssue.changed }
                            replyHandler(["bytes":bytes.base64EncodedString(), "mime":mime], nil)
                        } catch { replyHandler(nil, "未能读取 X 图片") }
                    }
                    return
                }
                guard let path = LibraryAsset.resolve(href, from:source) else { replyHandler(nil,"附件不可用"); return }
                let generation = parent.library.generation
                guard let asset = parent.library.asset(path) else {
                    guard inline else { replyHandler(nil,"附件不可用"); return }
                    let library = parent.library, load = parent.loadPicture, fill = event["fill"] as? Bool == true
                    Task {
                        do {
                            guard let picture = await Task.detached(operation: { MissingPicture(path, library: library) }).value else {
                                throw LibraryIssue.unavailable
                            }
                            // The page shows the text first and then asks again.
                            guard fill else { replyHandler(["action":"fill"],nil); return }
                            let bytes = try await picture.bytes(load: load) { [weak ws] in
                                ws?.jobs?.service.permits(library.location) == true && ws?.local?.location == library.location
                            }
                            guard ws.selected?.id == article.id, let mime = LibraryAsset.pictureKind(bytes) else { throw LibraryIssue.changed }
                            replyHandler(["bytes":bytes.base64EncodedString(),"mime":mime],nil)
                        } catch { replyHandler(nil,"附件不可用") }
                    }
                    return
                }
                guard !inline || asset.mime.hasPrefix("image/") else { replyHandler(nil,"附件不可用"); return }
                if asset.mime.hasPrefix("audio/") || asset.mime.hasPrefix("video/") {
                    do {
                        parent.media.wrappedValue = try LibraryMedia(asset)
                        replyHandler(["action":"open"],nil)
                    } catch { replyHandler(nil,"媒体不可用") }
                    return
                }
                Task {
                    do {
                        let bytes = try await asset.read()
                        guard ws.local?.generation == generation, ws.selected?.id == article.id,
                              parent.library.generation == generation else { throw LibraryIssue.changed }
                        if asset.mime == "application/pdf" {
                            guard let document = PDFDocument(data:bytes), document.pageCount > 0 else { throw LibraryIssue.unavailable }
                            parent.pdf = PDFItem(asset:asset, document:document)
                            replyHandler(["action":"open"],nil)
                        } else { replyHandler(["bytes":bytes.base64EncodedString(),"mime":LibraryAsset.pictureKind(bytes) ?? asset.mime],nil) }
                    } catch { replyHandler(nil,"附件不可用") }
                }
                return
            default: break
            }
            replyHandler(true,nil)
        }
    }
}

/// Adds to the menu of the page what only Spark can do with a picture.
final class ReaderWebView: WKWebView {
    var pictureItem: (() -> NSMenuItem?)?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let item = pictureItem?() else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(item)
    }
}
