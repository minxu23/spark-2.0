import SparkCapture
import WebKit

/// Pages like to open their own apps, which would leave Spark.
open class WebGuide: NSObject, WKNavigationDelegate {
    /// Loaded with encryption instead. A site that leads back from there would do so for ever.
    private var secured = Set<URL>()
    /// The page cannot be shown with encryption.
    open func refused() {}

    open func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { secured = [] }

    open func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme?.lowercased() == "http", action.targetFrame?.isMainFrame == true, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // The short addresses still lead to one without encryption.
            parts.scheme = "https"
            if let safe = parts.url { if secured.insert(safe).inserted { view.load(URLRequest(url: safe)) } else { refused() } }
            return .cancel
        }
        // One that asks for a window of its own opens here. So does one of another site, which the system might hand to an app.
        if action.navigationType == .linkActivated, url.scheme?.lowercased() == "https", action.targetFrame.map({ $0.isMainFrame && url.host() != view.url?.host() }) ?? true {
            view.load(URLRequest(url: url))
            return .cancel
        }
        return ["https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "") ? .allow : .cancel
    }
}

/// Keeps no cookies and nothing else once it is gone.
extension WKWebView {
    public static func passing(_ guide: WebGuide, to address: URL) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = guide
        view.load(URLRequest(url: address))
        return view
    }
}

extension SitePages {
    /// A site that may ask the person for a proof before it shows the text.
    public nonisolated static func asksProof(_ url: URL) -> Bool { takesProof(url) }

    /// The article the person has open in this view, after answering what its site asked.
    /// `first` is the article that the window showed first. The person may have gone on to another from there.
    public static func proven(from view: WKWebView, for url: URL, first: String? = nil) async throws -> WebCapture.Page {
        if let first, view.url.flatMap(articleName) != first { throw Failure("现在打开的是另一篇，没有读取。请关掉窗口重新打开。") }
        guard let page = try await read(view, for: url) else { throw Failure("现在打开的不是这篇文章的网页，没有读取。") }
        return captured(page, at: articleURL(url) ?? url)
    }
}
