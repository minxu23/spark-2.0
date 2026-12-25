import SparkMobile
import SwiftUI
import WebKit

/// A page that asks for a proof, such as one of WeChat. The person answers it here, and Spark then reads this same page.
/// Spark neither answers for them nor signs in, and forgets the cookies when the sheet closes.
struct ProofView: View {
    let clipper: Clipper
    let id: String
    let address: URL
    @State private var view: WKWebView?
    @State private var guide = WebGuide()
    @State private var reading = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(simplified: problem ?? "这里是原网页。看到验证就自己完成，等正文出现后点「读取这一页」。关掉后不保留登录。")
                    .font(.callout).foregroundStyle(Color.tone(problem == nil ? .muted : .warm))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 21).padding(.vertical, 10)
                if let view { WebHolder(view: view).ignoresSafeArea(edges: .bottom) } else { Spacer() }
            }
            .background(Color.tone(.paper))
            .smallTitle("打开网页")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("读取这一页") {
                        guard let view else { return }
                        reading = true
                        Task {
                            problem = await clipper.read(id, from: view)
                            reading = false
                            if problem == nil { dismiss() }
                        }
                    }
                    .disabled(reading || view == nil)
                }
            }
            .onAppear {
                guard view == nil else { return }
                view = .passing(guide, to: address)
            }
            .onDisappear { view?.stopLoading() }
        }
        .interactiveDismissDisabled(reading)
    }
}

/// Pages like to open their own apps, which would leave Spark.
class WebGuide: NSObject, WKNavigationDelegate {
    /// Loaded with encryption instead. A site that leads back from there would do so for ever.
    private var secured = Set<URL>()
    /// The page cannot be shown with encryption.
    func refused() {}

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { secured = [] }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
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
    static func passing(_ guide: WebGuide, to address: URL) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = guide
        view.load(URLRequest(url: address))
        return view
    }
}

struct WebHolder: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
