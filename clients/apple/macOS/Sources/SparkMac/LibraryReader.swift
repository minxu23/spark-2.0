import SwiftUI
import WebKit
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

    var body: some View {
        let style = prefs.layout
        let night = style.sheet == "深色" || (style.sheet == "跟随" && scheme == .dark)
        Group {
            if failed {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("排版未能加载，正在显示原文。").foregroundStyle(.secondary)
                        Text(article.title).font(.title)
                        ForEach(article.documents.indices, id: \.self) { i in
                            Text(verbatim: article.documents[i].markdown).textSelection(.enabled)
                        }
                    }.frame(maxWidth: style.width).padding(36)
                }
            } else {
                RichArticle(workspace: workspace, article: article, library: library, style: style,
                            green: prefs.green, night: night, jump: workspace.readerJump, language: workspace.readingLanguage,
                            pdf: $pdf, external: $external, failed: $failed, media:$media)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(style.background)
        .environment(\.colorScheme, night ? .dark : .light)
        .onGeometryChange(for: CGFloat.self) { min(style.width,max(1,$0.size.width - 70)) } action: { textWidth = $0 }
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
            Button("打开") { if let external { NSWorkspace.shared.open(external) } }
        } message: { Text(external?.absoluteString ?? "") }
    }
}

struct PDFItem: Identifiable {
    let id: String
    let document: PDFDocument
}

/// WebKit 的内容进程看不到应用进程注册的自带字体。只提供固定的两个资源。
@MainActor final class ReaderFonts: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "bundle",
              ["SourceHanSansCN-Medium.otf","LXGWWenKai-Regular.ttf"].contains(url.lastPathComponent),
              let file = Bundle.module.url(forResource:url.lastPathComponent,withExtension:nil,subdirectory:"Fonts"),
              let bytes = try? Data(contentsOf:file,options:.mappedIfSafe),
              let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:[
                "Content-Type":"font/" + file.pathExtension, "Access-Control-Allow-Origin":"*",
                "Content-Length":String(bytes.count)
              ]) else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
        task.didReceive(response)
        task.didReceive(bytes)
        task.didFinish()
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
        view.document = item.document
        view.autoScales = true
        let page = workspace.journal?.page(item.id) ?? 0
        if page > 0, page < item.document.pageCount, let target = item.document.page(at: page) {
            view.go(to: target)
        }
        view.changed = { [weak workspace] n in workspace?.journal?.savePage(item.id,n) }
        NotificationCenter.default.addObserver(view, selector: #selector(SafeView.didChange),
                                               name: .PDFViewPageChanged, object: view)
        return view
    }
    func updateNSView(_ view: SafeView, context: Context) {}
    static func dismantleNSView(_ view: SafeView, coordinator: ()) {
        view.didChange()
        NotificationCenter.default.removeObserver(view)
    }
}

struct RichArticle: NSViewRepresentable {
    let workspace: Workspace
    let article: Article
    let library: LocalLibrary
    let style: ReaderPreferences.Layout
    let green: Bool
    let night: Bool
    let jump: ReaderJump?
    var language: String = "zh"
    @Binding var pdf: PDFItem?
    @Binding var external: URL?
    @Binding var failed: Bool
    var media: Binding<LibraryMedia?> = .constant(nil)

    var appearance: [String:String] {
        func face(_ name: String) -> String {
            if name == "LXGWWenKai-Regular" { return "SparkKai" }
            if name == "SourceHanSansCN-Medium" { return "SparkSans" }
            guard name != "system", let font = NSFont(name: name, size: 16) else { return "system-ui" }
            return "\"\(font.familyName ?? name)\""
        }
        let accent = green ? (night ? "#74DEB1" : "#006E48") : (night ? "#8DAEF0" : "#1A4394")
        let ink = night ? "#EBEBEE" : "#292A28"
        let paper = night ? "#202227" : style.sheet == "纯白" ? "#FFFFFF" : style.sheet == "暖纸" ? "#F5E8CF" : "#F0EEE9"
        return ["paper":paper,"heading": face(style.heading), "body": face(style.body), "size":"\(style.size)px",
                "width":"\(style.width)px", "line":"\(style.line)", "scale":"\(style.scale)",
                "gap":"\(style.gap)em", "align":style.justified ? "justify" : "start",
                "accent":accent, "headingInk":style.tinted ? accent : ink, "ink":ink,
                "muted": night ? "#B6BAC2":"#64635E", "rule":night ? "#40444B":"#D9D7D2",
                "mark":night ? "#63512D":"#F4DFAD", "panel":night ? "#363A40":"#FBFAF6"]
    }

    static let page: String? = {
        func read(_ name: String) throws -> String {
            guard let file = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "ReaderAssets")
            else { throw CocoaError(.fileNoSuchFile) }
            return try String(contentsOf: file, encoding: .utf8)
        }
        // 页面只包含随包发布的代码。正文经 WebKit 参数传入，不拼接进脚本或 HTML。
        return try? """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src blob:; media-src blob:; font-src data: spark-type:; base-uri 'none'; form-action 'none'">
        <style>\(read("math.css"))\n\(read("reader.css"))</style></head>
        <body><main><header></header></main>
        <script>\(read("markdown.js"))</script><script>\(read("math.js"))</script>
        <script>\(read("reader.js"))</script><script>\(read("annotations.js"))</script></body></html>
        """
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "spark", contentWorld: .page)
        view.navigationDelegate = nil
        view.stopLoading()
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let c = context.coordinator
        let changed = c.parent.style != style || c.parent.green != green || c.parent.night != night
        let target = c.parent.jump?.id != jump?.id ? jump?.target : nil
        if c.parent.language != language {
            view.callAsyncJavaScript("setLanguage(mode)",arguments:["mode":language],in:nil,in:.page,completionHandler:nil)
        }
        c.parent = self
        if changed && c.loaded {
            view.callAsyncJavaScript("appearance(style)",arguments:["style":appearance],in:nil,in:.page,completionHandler:nil)
        }
        if let target {
            view.callAsyncJavaScript("jump(target)",arguments:["target":target],in:nil,in:.page,completionHandler:nil)
        }
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        var parent: RichArticle
        var loaded = false
        var lastError: String?
        init(_ parent: RichArticle) { self.parent = parent }

        func makeView() -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.setURLSchemeHandler(ReaderFonts(), forURLScheme:"spark-type")
            config.userContentController.addScriptMessageHandler(self,contentWorld:.page,name:"spark")
            let view = WKWebView(frame:.zero,configuration:config)
            view.navigationDelegate = self
            view.underPageBackgroundColor = .clear
            if let page = RichArticle.page { view.loadHTMLString(page, baseURL:nil) }
            else { Task { parent.failed = true } }
            return view
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            !loaded && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.failed = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let article = parent.article
            let ws = parent.workspace
            guard ws.selected?.id == article.id else { return }
            ws.readerNotes = []
            do {
                let docs = try JSONSerialization.jsonObject(with: JSONEncoder().encode(article.documents))
                let personal = article.documents.map { ws.journal?.marks($0.path) ?? [] }
                var model: [String:Any] = ["title":article.title, "kind":article.kind, "docs":docs, "style":parent.appearance, "remark":article.remark,
                    "personal":try JSONSerialization.jsonObject(with: JSONEncoder().encode(personal)),
                    "source":article.source + "　/　" + article.kind,
                    "tags":article.tags.map { "#" + $0 }.joined(separator:"　"),
                    "info":article.dateLabel + " 更新　·　本机资料"]
                if let saved = ws.savedSpots[article.id] {
                    model["saved"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved))
                }
                if let e = ws.pendingCitation {
                    model["citation"] = ["part": e.part, "quote": e.text, "target": e.target ?? "",
                                         "index": e.occurrence, "total": e.count] as [String:Any]
                    ws.pendingCitation = nil
                }
                webView.callAsyncJavaScript("return await showArticle(model)",arguments:["model":model],in:nil,in:.page) { [weak self] result in
                    switch result {
                    case .success: self?.loaded = true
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
            case "revealTranslation":
                ws.readingLanguage = "both"
            case "bilingual":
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
            case "notes":
                if let value = event["notes"], let data = try? JSONSerialization.data(withJSONObject:value),
                   let notes = try? JSONDecoder().decode([ReaderNote].self,from:data) { ws.readerNotes = notes }
            case "note":
                if let target = event["id"] as? String, ws.readerNotes.contains(where: { $0.id == target }) {
                    ws.route.inspector = .notes
                    ws.readerJump = ReaderJump(target: target)
                }
            case "position":
                if let n = event["part"] as? Int, article.documents.indices.contains(n),
                   let block = event["block"] as? Int, let percent = event["percent"] as? Int,
                   let offset = event["offset"] as? Double, offset.isFinite {
                    ws.recordSpot(article, .init(part:n,block:block,offset:offset,percent:percent))
                }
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
                guard let path = LibraryAsset.resolve(href, from:source), let asset = parent.library.asset(path),
                      !inline || asset.mime.hasPrefix("image/") else { replyHandler(nil,"附件不可用"); return }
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
                        if asset.mime == "application/pdf" {
                            guard let document = PDFDocument(data:bytes), document.pageCount > 0 else { throw LibraryIssue.unavailable }
                            parent.pdf = PDFItem(id:path, document:document)
                            replyHandler(["action":"open"],nil)
                        } else { replyHandler(["bytes":bytes.base64EncodedString(),"mime":asset.mime],nil) }
                    } catch { replyHandler(nil,"附件不可用") }
                }
                return
            default: break
            }
            replyHandler(true,nil)
        }
    }
}
