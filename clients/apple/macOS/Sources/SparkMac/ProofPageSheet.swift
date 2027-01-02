import SparkMobile
import SwiftUI
import WebKit

struct ProvingPage: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// A page that asks for a proof, such as one of Xiaohongshu or WeChat. The person answers it here, and Spark then reads
/// this same page. Spark neither answers for them nor signs in, and forgets the cookies when the window closes.
struct ProofPageSheet: View {
    let url: URL
    /// Why the page could not be kept, or nil when it was.
    let accept: (WebCapture.Page) -> String?
    @State private var view: WKWebView?
    @State private var guide = ProofGuide()
    @State private var reading = false
    @State private var problem = ""
    @State private var request: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(url.host() ?? "", systemImage: "lock")
                Spacer()
                Button("取消") { request?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("读取这一页") {
                    guard let view else { return }
                    reading = true
                    request = Task {
                        defer { reading = false }
                        do {
                            let page = try await SitePages.proven(from: view, for: url, first: guide.first)
                            try Task.checkCancellation()
                            if let refusal = accept(page) { problem = refusal } else { dismiss() }
                        } catch is CancellationError {
                        } catch { problem = error.localizedDescription }
                    }
                }.disabled(reading || view == nil)
            }
            Text(problem.isEmpty ? "如需登录或验证，请在这里完成。展开全文后点「读取这一页」，关闭后不保留登录状态。" : problem)
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if let view { ProofWebView(view: view) } else { Spacer() }
        }
        .padding(20).frame(minWidth: 600, idealWidth: 860, minHeight: 460, idealHeight: 680)
        .onAppear {
            guard view == nil, ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] != "1" else { return }
            view = .passing(guide, to: url)
        }
        .onDisappear { request?.cancel(); view?.stopLoading() }
    }
}

/// Notes which article the window showed first.
private final class ProofGuide: WebGuide {
    private(set) var first: String?
    override func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        super.webView(view, didFinish: navigation)
        if first == nil { first = view.url.flatMap(SitePages.articleName) }
    }
}

private struct ProofWebView: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
