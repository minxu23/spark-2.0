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
                Text(simplified: problem ?? "如需登录或验证，请在这里完成。展开全文后点「读取这一页」，关闭后不保留登录状态。")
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

struct WebHolder: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
