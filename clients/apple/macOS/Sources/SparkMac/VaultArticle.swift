import SparkMobile
import SwiftUI
import WebKit

/// The text on the same page as other articles, with its own pictures. Pictures on the web stay unloaded, and nothing
/// about the reading is recorded.
struct VaultArticle: View {
    let item: VaultItem
    let openPDF: (VaultItem.File) -> Void
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.colorScheme) private var scheme
    @State private var external: URL?
    @State private var failed = false

    var body: some View {
        let style = prefs.layout
        let night = style.sheet == "深色" || (style.sheet == "跟随" && scheme == .dark)
        let sheet = ReaderSurface.color(style.sheet, night: night, palette: prefs.palette)
        Group {
            if failed {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("排版未能加载，正在显示原文。").foregroundStyle(.secondary)
                        Text(verbatim: item.summary.title).font(.title)
                        ForEach(Array(([item.body] + [item.remark].compactMap { $0 } + item.excerpts).enumerated()), id: \.offset) {
                            LongText(text: $0.element)
                        }
                    }.frame(maxWidth: style.width, alignment: .leading).padding(36).frame(maxWidth: .infinity)
                }
            } else {
                VaultPage(item: item, sheet: sheet,
                          appearance: RichArticle.appearance(kind: item.summary.kind, style: style, green: prefs.green,
                                                             palette: prefs.palette, night: night, trialFonts: prefs.trialFonts),
                          trialFonts: prefs.trialFonts, openPDF: openPDF, external: $external, failed: $failed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: sheet))
        .environment(\.colorScheme, night ? .dark : .light)
        .alert("在浏览器中打开外部链接？", isPresented: Binding(get: { external != nil }, set: { if !$0 { external = nil } })) {
            Button("取消", role: .cancel) {}
            Button("打开") { if let external, ReaderPreferences.allowsBrowser { NSWorkspace.shared.open(external) } }
        } message: { Text(external?.absoluteString ?? "") }
    }
}

struct VaultPage: NSViewRepresentable {
    let item: VaultItem
    let sheet: NSColor
    let appearance: [String: String]
    let trialFonts: [String: ReaderPreferences.TrialFont]
    let openPDF: (VaultItem.File) -> Void
    @Binding var external: URL?
    @Binding var failed: Bool

    /// What the page of other articles expects. Each excerpt is a part of its own, so that a footnote or an open code
    /// block in one leaves the others alone. Their headings go below the one that is put above them.
    var model: [String: Any] {
        let summary = item.summary
        // As in the library, a first heading that repeats the title is left out.
        let body = item.body.trimmingCharacters(in: .newlines), first = body.prefix { $0 != "\n" }
        let repeated = first.hasPrefix("# ")
            && first.dropFirst(2).trimmingCharacters(in: .whitespaces) == summary.title.trimmingCharacters(in: .whitespaces)
        var docs = [["markdown": repeated ? String(body.dropFirst(first.count)) : body, "label": ""]]
        for (index, excerpt) in item.excerpts.enumerated() {
            docs.append(["markdown": excerpt.replacingOccurrences(of: "(?m)^(#{1,4} )", with: "##$1", options: .regularExpression),
                         "label": index == 0 ? "摘录" : ""])
        }
        return ["title": summary.title, "kind": summary.kind, "docs": docs, "style": appearance, "remark": item.remark ?? "",
                "trialFaces": trialFonts.values.map(\.resource), "personal": docs.map { _ in [Any]() }, "tags": "",
                "source": [summary.source, summary.kind].filter { !$0.isEmpty }.joined(separator: "　/　"),
                "info": [summary.date, "保险箱"].filter { !$0.isEmpty }.joined(separator: "　·　")]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply(to: view)
    }

    /// The text must not stay behind in the page after the vault is locked.
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "spark", contentWorld: .page)
        view.navigationDelegate = nil
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
        var parent: VaultPage
        private(set) var loaded = false
        private(set) var lastError: String?
        private let fonts = ReaderFonts()
        private var applied: [String: String] = [:]

        init(_ parent: VaultPage) { self.parent = parent }

        func makeView() -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.setURLSchemeHandler(fonts, forURLScheme: "spark-type")
            config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "spark")
            let view = WKWebView(frame: .zero, configuration: config)
            view.navigationDelegate = self
            view.underPageBackgroundColor = parent.sheet
            if let page = RichArticle.page { view.loadHTMLString(page, baseURL: nil) } else { Task { parent.failed = true } }
            return view
        }

        func apply(to view: WKWebView) {
            view.underPageBackgroundColor = parent.sheet
            guard loaded, applied != parent.appearance else { return }
            fonts.trials = parent.trialFonts
            applied = parent.appearance
            view.callAsyncJavaScript("updateReaderLayout(style, fonts, '', '')",
                                     arguments: ["style": applied, "fonts": fonts.trials.values.map(\.resource)],
                                     in: nil, in: .page, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            !loaded && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.failed = true }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            fonts.trials = parent.trialFonts
            applied = parent.appearance
            webView.callAsyncJavaScript("""
                document.documentElement.dataset.readOnly = '1'
                installTrialFaces(model.trialFaces)
                return await showReaderDocument(model)
                """, arguments: ["model": parent.model], in: nil, in: .page) { [weak self, weak webView] result in
                switch result {
                case .success:
                    self?.loaded = true
                    if let webView { self?.apply(to: webView) }
                case .failure(let error):
                    self?.lastError = String(describing: error)
                    self?.parent.failed = true
                }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            guard message.frameInfo.isMainFrame, let event = message.body as? [String: Any] else {
                replyHandler(nil, "页面已关闭")
                return
            }
            switch event["type"] as? String {
            case "bilingual": replyHandler("both", nil)
            case "asset":
                guard let link = event["href"] as? String, let inline = event["inline"] as? Bool else {
                    replyHandler(nil, "附件引用不完整")
                    return
                }
                if !inline, let url = Workspace.webURL(link) {
                    guard ReaderPreferences.allowsBrowser else { replyHandler(nil, "外部浏览器已禁用"); return }
                    parent.external = url
                    replyHandler(["action": "external"], nil)
                    return
                }
                guard let file = parent.item.attachment(link) else { replyHandler(nil, "附件不可用"); return }
                if !inline, file.path.lowercased().hasSuffix(".pdf") {
                    parent.openPDF(file)
                    replyHandler(["action": "open"], nil)
                } else if let mime = LibraryAsset.pictureKind(file.bytes) {
                    replyHandler(["bytes": file.bytes.base64EncodedString(), "mime": mime], nil)
                } else if let tiff = NSImage(data: file.bytes)?.tiffRepresentation,
                          let bytes = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    // Kinds that the page can't name, such as TIFF.
                    replyHandler(["bytes": bytes.base64EncodedString(), "mime": "image/png"], nil)
                } else { replyHandler(nil, "附件不可用") }
            // Positions and notes are not kept.
            default: replyHandler(true, nil)
            }
        }
    }
}
