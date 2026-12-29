import SwiftUI
import WebKit
import SparkCapture

/// The login stays in a disposable browser. No session token is copied to a request or a draft.
@MainActor final class ArticleBrowser: NSObject, WKNavigationDelegate {
    let original: URL
    let view: WKWebView
    init(_ url: URL) {
        original = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        view.navigationDelegate = self
    }

    static func permits(_ next: URL?, from source: URL) -> Bool {
        guard let next, let host = source.host?.lowercased(), !host.isEmpty,
              source.scheme?.lowercased() == "https", next.scheme?.lowercased() == "https",
              next.user == nil, next.password == nil, source.user == nil, source.password == nil,
              host == next.host?.lowercased(), (source.port ?? 443) == (next.port ?? 443) else { return false }
        return true
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, Self.permits(action.request.url, from: original),
              ["GET", "POST"].contains(action.request.httpMethod) else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, Self.permits(response.response.url, from: original),
              let http = response.response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.canShowMIMEType else { return .cancel }
        return .allow
    }

    func showOriginal() {
        guard Self.permits(original, from: original), ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] != "1" else { return }
        view.load(URLRequest(url: original))
    }
}

private struct ArticleBrowserView: NSViewRepresentable {
    let browser: ArticleBrowser
    func makeNSView(context: Context) -> WKWebView { browser.showOriginal(); return browser.view }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: ()) {
        view.stopLoading()
        view.navigationDelegate = nil
    }
}

struct ArticleSignIn: View {
    @State private var browser: ArticleBrowser
    @State private var reading = false
    @State private var message = ""
    @State private var request: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    let accept: (SparkCapture.WebCapture.Page) throws -> Void

    init(url: URL, accept: @escaping (SparkCapture.WebCapture.Page) throws -> Void) {
        _browser = State(initialValue: ArticleBrowser(url))
        self.accept = accept
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(browser.original.host ?? "", systemImage: "lock")
                Spacer()
                Button("返回原文") { browser.showOriginal() }.disabled(reading)
                Button("取消") { request?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("读取正文") {
                    reading = true
                    request = Task {
                        defer { reading = false }
                        do {
                            let page = try await SparkCapture.WebCapture.readVisibleArticle(browser.view, original: browser.original)
                            try Task.checkCancellation()
                            try accept(page)
                            dismiss()
                        } catch { message = error.localizedDescription }
                    }
                }.disabled(reading)
            }
            Text(message.isEmpty ? "请自行登录后返回原文。只允许本站 HTTPS 页面，仅提取文字，跳过图片和链接。关闭后不保留登录状态。" : message)
                .foregroundStyle(Theme.muted)
            ArticleBrowserView(browser: browser)
        }
        .padding(20).frame(minWidth: 600, idealWidth: 860, minHeight: 460, idealHeight: 680)
        .onDisappear { request?.cancel() }
    }
}
