import AppKit
import PDFKit
import WebKit

/// Prints the reader's page without highlights, notes, remarks or tags.
@MainActor
final class ArticlePDF: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    enum Failure: Error { case unavailable }

    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SparkShare", isDirectory: true)
    private static let paper = NSSize(width: 595, height: 842)
    /// Text copied from a PDF in the system font gives some Chinese characters back as radicals.
    private static let face = "'Hiragino Sans GB', system-ui"

    private let article: Article
    private let library: LocalLibrary
    private let fonts = ReaderFonts()
    private var loading: CheckedContinuation<Void, any Error>?
    private var printing: CheckedContinuation<Bool, Never>?

    private init(_ article: Article, _ library: LocalLibrary) {
        self.article = article
        self.library = library
    }

    static func make(_ article: Article, library: LocalLibrary) async throws -> URL {
        let files = FileManager.default
        // Another app may still read a file that was just pasted, so only older ones are removed.
        for old in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let date, date < .now.addingTimeInterval(-86_400) { try? files.removeItem(at: old) }
        }
        let place = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = place.appendingPathComponent(name(article.title) + ".pdf")
        try await ArticlePDF(article, library).print(to: target)
        guard let document = PDFDocument(url: target), document.pageCount > 0 else { throw Failure.unavailable }
        return target
    }

    static func name(_ title: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(.init(charactersIn: "/\\:*?\"<>|"))
        let clean = ServiceSync.Outgoing.publicText(title).components(separatedBy: unsafe).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").drop { $0 == "." || $0 == " " }
        return clean.isEmpty ? "文章" : String(clean.prefix(60))
    }

    private func print(to target: URL) async throws {
        guard let page = RichArticle.page else { throw Failure.unavailable }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(fonts, forURLScheme: "spark-type")
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "spark")
        let info = NSPrintInfo()
        info.paperSize = Self.paper
        info.topMargin = 42
        info.bottomMargin = 42
        info.leftMargin = 34
        info.rightMargin = 34
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = target
        let frame = NSRect(x: 0, y: 0, width: Self.paper.width - info.leftMargin - info.rightMargin, height: Self.paper.height)
        let view = WKWebView(frame: frame, configuration: config)
        view.navigationDelegate = self
        // Printing needs a window. It is never ordered in.
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        defer {
            config.userContentController.removeAllScriptMessageHandlers()
            view.navigationDelegate = nil
            window.close()
        }
        try await withCheckedThrowingContinuation {
            loading = $0
            view.loadHTMLString(page, baseURL: nil)
        }
        _ = try await view.callAsyncJavaScript("""
            await showReaderDocument(model)
            const style = document.createElement('style')
            style.textContent = 'html,body{background:#fff}main{width:100%!important;max-width:none!important;padding:0!important}' +
              'aside,nav,button,#reader-brief-end,#reader-related{display:none!important}' +
              'img{max-height:680px;break-inside:avoid}pre{overflow:visible;white-space:pre-wrap}h1,h2,h3,h4{break-after:avoid}' +
              'table{display:table;overflow:visible;font-family:var(--body);overflow-wrap:anywhere}thead{display:table-header-group}tr{break-inside:avoid}' +
              'header,nav,.meta,.source,.message,.attachment,.part,.footnotes,sup a{font-family:var(--body)}' +
              'pre,code{font-family:Menlo,"Hiragino Sans GB",monospace}'
            document.head.append(style)
            await new Promise(done => setTimeout(done, 50))
            return true
            """, arguments: ["model": try model()], in: nil, contentWorld: .page)
        let operation = view.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = frame
        let done = await withCheckedContinuation {
            printing = $0
            operation.runModal(for: window, delegate: self, didRun: #selector(finished(_:success:context:)), contextInfo: nil)
        }
        guard done else { throw Failure.unavailable }
    }

    /// WebKit prints on its own thread, and AppKit answers on that thread.
    @objc private nonisolated func finished(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        Task { @MainActor in
            printing?.resume(returning: success)
            printing = nil
        }
    }

    /// The reader draws Markdown pictures only, and its notice about a missing picture is no use to the person who gets the PDF.
    private func printable(_ text: String, from path: String) -> String {
        ArticlePicture.rewriting(text) { reference in
            guard let found = LibraryAsset.resolve(reference.link, from: path), let asset = library.asset(found),
                  asset.mime.hasPrefix("image/") else { return "" }
            return reference.written.hasPrefix("<") ? "![\(reference.label)](<\(reference.link)>)" : nil
        }
    }

    /// The kind stays neutral, because recordings and briefs add controls to the page that cannot be printed.
    private func model() throws -> [String: Any] {
        let documents = article.documents.map { document in
            var document = document
            document.markdown = printable(ServiceSync.Outgoing.publicText(document.markdown), from: document.path)
            document.video = nil
            document.pdf = nil
            return document
        }
        return ["title": ServiceSync.Outgoing.publicText(article.title), "kind": "文章",
                "docs": try JSONSerialization.jsonObject(with: JSONEncoder().encode(documents)),
                "personal": documents.map { _ in [Any]() }, "remark": "", "tags": "", "trialFaces": [String](),
                "source": article.source + "　/　" + article.kind, "info": article.dateLabel,
                "style": ["episodeFocus": "0", "signal": "#155BD7", "paper": "#FFFFFF", "heading": Self.face, "body": Self.face,
                          "size": "15px", "width": "527px", "line": "1.75", "scale": "0.8", "gap": "0.9em", "align": "start",
                          "accent": "#155BD7", "headingInk": "#1D1D1F", "ink": "#1D1D1F", "muted": "#5F6368", "rule": "#D9DBDF",
                          "mark": "transparent", "panel": "#F4F5F7"]]
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { settle(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { settle(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { settle(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { settle(Failure.unavailable) }

    private func settle(_ error: (any Error)?) {
        if let error { loading?.resume(throwing: error) } else { loading?.resume() }
        loading = nil
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
        let event = message.body as? [String: Any] ?? [:]
        switch event["type"] as? String {
        case "bilingual": replyHandler("both", nil)
        case "asset":
            guard let part = event["part"] as? Int, article.documents.indices.contains(part), let link = event["href"] as? String,
                  event["inline"] as? Bool == true,
                  let path = LibraryAsset.resolve(link, from: article.documents[part].path),
                  let asset = library.asset(path), asset.mime.hasPrefix("image/") else {
                replyHandler(nil, "附件不可用")
                return
            }
            Task {
                do {
                    let bytes = try await asset.read()
                    replyHandler(["bytes": bytes.base64EncodedString(), "mime": LibraryAsset.pictureKind(bytes) ?? asset.mime], nil)
                } catch { replyHandler(nil, "附件不可用") }
            }
        default: replyHandler(true, nil)
        }
    }
}
