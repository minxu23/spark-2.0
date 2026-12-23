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
    @State private var working = false
    @State private var message = ""

    /// Neither app is reached through the system menu on every Mac, so the files are copied and the app is opened.
    private static let chats = [("微信", "com.tencent.xinWeChat"), ("WhatsApp", "net.whatsapp.WhatsApp")]
    private var installed: [(name: String, url: URL)] {
        Self.chats.compactMap { name, id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (name, $0) }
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
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.writeObjects(items.map { $0 as NSURL }) else {
                        message = "没有拷贝成功，请重试。"
                        return
                    }
                    message = "已拷贝。在\(app.name)里打开聊天，按 ⌘V 粘贴，再由你发送。"
                    NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { _, _ in }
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

    private func run(_ action: @escaping @MainActor ([URL]) async -> Void) {
        working = true
        message = ""
        Task {
            defer { working = false }
            do {
                let pdf = try await ArticlePDF.make(article, library: library)
                await action([pdf] + files.map(\.url))
            } catch { message = "没有生成 PDF，请重试。" }
        }
    }
}

/// The view that the system menu points at.
private struct PickerAnchor: NSViewRepresentable {
    let view = NSView()
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}
