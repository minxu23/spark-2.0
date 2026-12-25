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
    @State private var guide = Guide()
    @State private var reading = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(simplified: problem ?? "这里是原网页。看到验证就自己完成，等正文出现后点「读取这一页」。关掉后不保留登录。")
                    .font(.callout).foregroundStyle(Color.tone(problem == nil ? .muted : .warm))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 21).padding(.vertical, 10)
                if let view { Web(view: view).ignoresSafeArea(edges: .bottom) } else { Spacer() }
            }
            .background(Color.tone(.paper))
            .navigationTitle("打开网页").navigationBarTitleDisplayMode(.inline)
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
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                config.preferences.javaScriptCanOpenWindowsAutomatically = false
                let new = WKWebView(frame: .zero, configuration: config)
                new.navigationDelegate = guide
                new.load(URLRequest(url: address))
                view = new
            }
            .onDisappear { view?.stopLoading() }
        }
        .interactiveDismissDisabled(reading)
    }

    /// Pages of these sites like to open their own apps, which would leave Spark.
    private final class Guide: NSObject, WKNavigationDelegate {
        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.scheme?.lowercased() == "http", action.targetFrame?.isMainFrame == true, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                // The short addresses still lead to one without encryption.
                parts.scheme = "https"
                if let safe = parts.url { view.load(URLRequest(url: safe)) }
                return .cancel
            }
            return ["https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "") ? .allow : .cancel
        }
    }

    private struct Web: UIViewRepresentable {
        let view: WKWebView
        func makeUIView(context: Context) -> WKWebView { view }
        func updateUIView(_ view: WKWebView, context: Context) {}
    }
}
