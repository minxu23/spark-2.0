import SparkCore
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// As the person chose it in Spark. Read again each time, because the system may keep this process.
@MainActor private var look: (palette: Palette, shade: Appearance.Shade) = (.cloud, .system)

private extension Color {
    @MainActor static func tone(_ tone: Tone) -> Color { .tone(tone, of: look.palette) }
}

/// 「收录到 Spark」 in the system's share sheet. It stores on this phone and never uses the network.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        look = (Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String).flatMap(InboxFolder.shared(group:))?.look ?? (.cloud, .system)
        overrideUserInterfaceStyle = switch look.shade { case .system: .unspecified; case .light: .light; case .dark: .dark }
        UINavigationBar.appearance().titleTextAttributes = [.foregroundColor: UIColor.tone(.ink, of: look.palette)]
        let content = UIHostingController(rootView: ShareView(items: (extensionContext?.inputItems as? [NSExtensionItem]) ?? []) { [weak self] saved in
            if saved {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        })
        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content.view)
        content.didMove(toParent: self)
    }
}

/// What another app hands over.
private struct Shared {
    var title = ""
    var address: String?
    var text = ""
    /// What stood beside the address and is not the title.
    var remark = ""
    var files = [(name: String, data: Data)]()
    var missed = 0
    /// Files left out because of the limits of the service.
    var tooLarge = 0, tooMany = 0

    var isEmpty: Bool { address == nil && files.isEmpty && !SparkText.hasVisibleText(text) }
}

private struct ShareView: View {
    let items: [NSExtensionItem]
    let done: (Bool) -> Void
    @State private var shared: Shared?
    @State private var title = ""
    @State private var remark = ""
    @State private var staysHere = false
    @State private var later = false
    @State private var problem: String?
    @State private var saving = false
    /// No service is connected, so there is nothing to choose.
    private let goesToLibrary = (Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String).flatMap(InboxFolder.shared(group:))?.goesToLibrary == true

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let shared {
                        Section {
                            TextField("标题", text: $title, axis: .vertical).lineLimit(1...4)
                            if let address = shared.address { Text(verbatim: address).font(.footnote).foregroundStyle(Color.tone(.muted)).lineLimit(2) }
                            if goesToLibrary || staysHere, let notice = SitePages.notice(for: shared.address) { Text(notice).font(.footnote).foregroundStyle(Color.tone(.muted)) }
                            if !shared.text.isEmpty { Text(verbatim: shared.text).font(.callout).lineLimit(5) }
                            if shared.tooLarge > 0 { Text("有 \(shared.tooLarge) 个文件放不下，不会收录。一次合计不超过 10 MB。").foregroundStyle(Color.tone(.warm)) }
                            if shared.tooMany > 0 { Text("有 \(shared.tooMany) 个文件不会收录。一次最多 32 个。").foregroundStyle(Color.tone(.warm)) }
                            if shared.missed > 0 { Text("有 \(shared.missed) 项没有读到，不会收录。").foregroundStyle(Color.tone(.warm)) }
                            ForEach(Array(shared.files.enumerated()), id: \.offset) { _, file in
                                LabeledContent(file.name) { Text(Int64(file.data.count), format: .byteCount(style: .file)) }
                            }
                        }
                        if !goesToLibrary {
                            Section {
                                Picker("想放到哪里", selection: $staysHere) {
                                    Text("打开 Spark 后确认提交").tag(false)
                                    Text("只存在这台设备").tag(true)
                                }
                                .pickerStyle(.inline).labelsHidden()
                            } header: {
                                Text("想放到哪里").foregroundStyle(Color.tone(.muted))
                            }
                        }
                        Section {
                            TextField("备注（可选）", text: $remark, axis: .vertical).lineLimit(1...6)
                            Toggle("稍后再读", isOn: $later).toggleStyle(PaletteSwitch(palette: look.palette))
                        } footer: {
                            Text(goesToLibrary ? "只存在这台设备上，不上传。下次打开 Spark 时放进本机资料库。" : "现在只存在这台设备上，不上传。下次打开 Spark 时，核对内容和目标后再提交。")
                                .foregroundStyle(Color.tone(.muted))
                        }
                        if let problem { Section { Text(problem).foregroundStyle(Color.tone(.warm)) } }
                    } else {
                        HStack { Spacer(); ProgressView("正在读取…"); Spacer() }
                    }
                }
                .listRowBackground(Color.tone(.soft)).listRowSeparatorTint(Color.tone(.rule))
            }
            .formPage(look.palette)
            .navigationTitle("收录到 Spark").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { done(false) } }
                ToolbarItem(placement: .confirmationAction) { Button("存下", action: save).disabled(shared?.isEmpty != false || saving) }
            }
        }
        .tint(Color.tone(.accent))
        .typesettingLanguage(.init(languageCode: .chinese, script: .hanSimplified))
        .task {
            guard shared == nil else { return }
            let new = await Self.read(items)
            title = new.title
            if remark.isEmpty { remark = new.remark }
            shared = new
        }
    }

    private func save() {
        guard let shared, !saving else { return }
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String, let inbox = InboxFolder.shared(group: group) else {
            problem = "这个安装包不能与 Spark 共用存储，没有存下。"
            return
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try inbox.add(title: title.isEmpty ? shared.title : title, address: shared.address, text: shared.text,
                              remark: remark.trimmingCharacters(in: .whitespacesAndNewlines), files: shared.files, staysHere: staysHere, later: later)
            // Stays set while the sheet closes, so a second tap cannot store it twice.
            saving = true
            done(true)
        } catch {
            problem = Inbox.message(error)
        }
    }

    private static func read(_ items: [NSExtensionItem]) async -> Shared {
        var result = Shared(), size = 0
        result.title = items.lazy.compactMap { $0.attributedTitle?.string ?? $0.attributedContentText?.string }.first { !$0.isEmpty } ?? ""
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            // A file also offers itself as an address, so files come first.
            if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) || $0.conforms(to: .pdf) })
                ?? (provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    ? provider.registeredContentTypes.first { $0.conforms(to: .data) && !$0.conforms(to: .url) } : nil) {
                guard result.files.count < InboxFolder.maxFiles else { result.tooMany += 1; continue }
                switch await file(provider, type, room: InboxFolder.maxBytes - size) {
                case .success(let file):
                    size += file.data.count
                    result.files.append(file)
                case .failure(.tooLarge): result.tooLarge += 1
                case .failure: result.missed += 1
                }
            } else if provider.canLoadObject(ofClass: URL.self), let url = await object(provider, URL.self), ["http", "https"].contains(url.scheme?.lowercased()) {
                result.address = url.absoluteString
            } else if let text = await words(provider) {
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.address == nil, let url = URL(string: words), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil {
                    result.address = words
                } else if result.address == nil, let link = LinkText.only(in: words) {
                    // Many apps share a title, the address and an invitation as one text.
                    result.address = link.address
                    if result.title.isEmpty || result.title == words { result.title = String(link.rest.prefix(120)) }
                    if !link.rest.isEmpty, link.rest != result.title { result.remark = link.rest }
                } else if words != result.title {
                    result.text += (result.text.isEmpty ? "" : "\n\n") + words
                }
            } else {
                result.missed += 1
            }
        }
        let first = result.text.split(separator: "\n").first.map { String($0.prefix(60)) }
        if result.title.count > 120 {
            // Some apps put the whole text where the title belongs.
            if result.text.isEmpty { result.text = result.title }
            result.title = String(result.title.split(separator: "\n").first?.prefix(60) ?? "")
        }
        if result.title.isEmpty { result.title = first ?? result.files.first?.name ?? result.address.flatMap { URL(string: $0)?.host() } ?? "未命名" }
        if result.address == nil, result.files.isEmpty, result.text.isEmpty, result.missed + result.tooLarge == 0 { result.text = result.title }
        return result
    }

    private static func file(_ provider: NSItemProvider, _ type: UTType, room: Int) async -> Result<(name: String, data: Data), InboxFolder.Problem> {
        let suggested = provider.suggestedName
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(for: type) { url, _, _ in
                // The file is gone when this closure ends. A large one would end the extension, so its size is asked first.
                guard let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return done.resume(returning: .failure(.disk)) }
                guard size <= room else { return done.resume(returning: .failure(.tooLarge)) }
                guard let data = try? Data(contentsOf: url) else { return done.resume(returning: .failure(.disk)) }
                var name = suggested ?? url.lastPathComponent
                if URL(filePath: name).pathExtension.isEmpty, !url.pathExtension.isEmpty { name += "." + url.pathExtension }
                done.resume(returning: .success((name, data)))
            }
        }
    }

    /// Safari names selected words only plain text, without an encoding, and then the system reads no string from them.
    private static func words(_ provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: String.self), let text = await object(provider, String.self) { return text }
        guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else { return nil }
        return await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) { value, _ in
                let text: String? = switch value {
                case let text as String: text
                case let text as NSAttributedString: text.string
                case let data as Data: String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                default: nil
                }
                done.resume(returning: text)
            }
        }
    }

    private static func object<T: _ObjectiveCBridgeable & Sendable>(_ provider: NSItemProvider, _ type: T.Type) async -> T?
        where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: type) { value, _ in done.resume(returning: value) }
        }
    }
}
