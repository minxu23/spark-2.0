import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Asks which files of the article go along. Nothing is ticked for the person.
struct ArticleFileChoice: View {
    let files: [ArticleFile]
    @Binding var chosen: Set<URL>
    /// The most a service takes for one article. Nil when only other apps are offered.
    let limit: Int?

    var body: some View {
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("这篇文章还带有下面的文件，要一并分享吗？").font(.headline)
                ForEach(Array(files.enumerated()), id: \.element.id) { index, file in
                    Toggle(isOn: Binding(get: { chosen.contains(file.url) },
                                         set: { if $0 { chosen.insert(file.url) } else { chosen.remove(file.url) } })) {
                        Text(verbatim: file.kind + " · " + file.name + " · " + file.size).lineLimit(1).truncationMode(.middle)
                    }
                    .publicSceneIdentifier("article.file.\(index)", label: file.name)
                    if let limit, file.bytes > limit {
                        Text("超过这个服务的上限 \(Int64(limit).formatted(.byteCount(style: .memory)))，只能随 AirDrop 或其他 App 发送。")
                            .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if limit != nil {
                    Text("这些文件随副本保存，不会公开到广场。").font(.callout).foregroundStyle(Theme.muted)
                }
            }
        }
    }
}

/// Sends the article itself, as a PDF with its pictures, to people and apps outside Spark.
struct ArticleSendBar: View {
    let article: Article
    let library: LocalLibrary
    let files: [ArticleFile]
    @State private var anchor = PickerAnchor()
    @State private var direct: DirectShare?
    /// Offered after an app reported a problem. The clipboard changes only when the person asks for it.
    @State private var offer: (() -> Void)?
    @State private var working = false
    @State private var message = ""

    /// WeChat brings a share extension with its own contact chooser. WhatsApp has none.
    private static let chats = [("微信", "com.tencent.xinWeChat", "com.tencent.xinWeChat.WeChatMacShare"),
                                ("WhatsApp", "net.whatsapp.WhatsApp", nil)]
    private var installed: [(name: String, url: URL, share: String?)] {
        Self.chats.compactMap { name, id, share in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (name, $0, share) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("直接发给别人").font(.headline).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
            .disabled(working)
            Text(message.isEmpty ? "以 PDF 发送，含图片，不含划线和批注。" + (files.isEmpty ? "" : "另带 \(files.count) 个文件。") : message)
                .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("article.send.message")
            if let offer { Button("改为拷贝", action: offer).publicSceneIdentifier("article.send.paste", label: "改为拷贝") }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("AirDrop", systemImage: "dot.radiowaves.left.and.right") {
            run { items in
                guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: items) else {
                    message = "AirDrop 现在不可用。请检查 Wi-Fi 和蓝牙。"
                    return
                }
                service.perform(withItems: items)
            }
        }.publicSceneIdentifier("article.send.airdrop", label: "AirDrop")
        ForEach(installed, id: \.name) { app in
            Button(app.name) {
                run { items in
                    if let share = app.share, let service = DirectShare(share, items: items, window: anchor.view.window, ended: { ended, failed in
                        // A later attempt may have replaced this one.
                        guard direct === ended else { return }
                        direct = nil
                        guard failed else { return }
                        message = "\(app.name)没有完成分享。如果不是你取消的，可以改为拷贝后粘贴。"
                        offer = { paste(items, into: app.name, at: app.url) }
                    }) {
                        direct = service
                        service.perform()
                    } else {
                        paste(items, into: app.name, at: app.url)
                    }
                }
            }.publicSceneIdentifier("article.send." + app.name, label: app.name)
        }
        Button("更多…", systemImage: "square.and.arrow.up") {
            run { items in
                NSSharingServicePicker(items: items).show(relativeTo: anchor.view.bounds, of: anchor.view, preferredEdge: .minY)
            }
        }
        .background(anchor)
        .publicSceneIdentifier("article.send.more", label: "更多")
        Button("存为 PDF…") {
            run { items in
                guard let pdf = items.first else { return }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.pdf]
                panel.nameFieldStringValue = pdf.lastPathComponent
                guard await panel.begin() == .OK, let target = panel.url else { return }
                do {
                    try Data(contentsOf: pdf).write(to: target, options: .atomic)
                    message = "已保存到 " + target.lastPathComponent + "。"
                } catch { message = error.localizedDescription }
            }
        }.publicSceneIdentifier("article.send.save", label: "存为 PDF")
        if working { ProgressView().controlSize(.small).accessibilityLabel("正在生成 PDF") }
    }

    /// Used when an app offers no window of its own for choosing a contact.
    private func paste(_ items: [URL], into name: String, at app: URL) {
        offer = nil
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.writeObjects(items.map { $0 as NSURL }) else {
            message = "没有拷贝成功，请重试。"
            return
        }
        message = "已拷贝。在\(name)里打开聊天，按 ⌘V 粘贴，再由你发送。"
        NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, _ in }
    }

    private func run(_ action: @escaping @MainActor ([URL]) async -> Void) {
        working = true
        message = ""
        offer = nil
        Task {
            defer { working = false }
            do {
                let pdf = try await ArticlePDF.make(article, library: library)
                // The page may have been closed in the meantime.
                guard anchor.view.window != nil else { return }
                await action([pdf] + files.map(\.url))
            } catch { message = "没有生成 PDF，请重试。" }
        }
    }
}

/// Opens the share window of one app. The person chooses the contact and sends there.
@MainActor
final class DirectShare: NSObject, NSSharingServiceDelegate {
    private let service: NSSharingService
    private let items: [URL]
    private weak var window: NSWindow?
    private let ended: (_ share: DirectShare, _ failed: Bool) -> Void

    /// Nil when the extension is missing, switched off in System Settings or does not take these files.
    init?(_ name: String, items: [URL], window: NSWindow?, ended: @escaping (_ share: DirectShare, _ failed: Bool) -> Void) {
        guard let service = NSSharingService(named: .init(name)), service.canPerform(withItems: items) else { return nil }
        self.service = service
        self.items = items
        self.window = window
        self.ended = ended
        super.init()
        service.delegate = self
    }

    func perform() { service.perform(withItems: items) }

    func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? { window }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        finish(failed: !Self.isCancellation(error))
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { finish(failed: false) }

    /// The service keeps its delegate alive until it is taken away.
    private func finish(failed: Bool) {
        service.delegate = nil
        ended(self, failed)
    }

    /// Closing the window is a choice, not a failure.
    nonisolated static func isCancellation(_ error: any Error) -> Bool {
        (error as? CocoaError)?.code == .userCancelled || (error as NSError).domain == NSOSStatusErrorDomain && (error as NSError).code == userCanceledErr
    }
}

/// The view that the system menu points at. ViewThatFits may build it more than once, and the one on screen counts.
struct PickerAnchor: NSViewRepresentable {
    @MainActor final class Current { weak var shown: NSView? }
    final class Marker: NSView {
        var current: Current?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { current?.shown = self }
        }
    }

    let current = Current()
    var view: NSView { current.shown ?? NSView() }

    func makeNSView(context: Context) -> Marker {
        let view = Marker()
        view.current = current
        return view
    }

    func updateNSView(_ view: Marker, context: Context) {}
}
