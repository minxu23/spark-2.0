import AppKit
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// The entry comes from the system. This line is never run.
@main enum SparkShare {
    static func main() {}
}

/// Spark in the share menu of the Mac. It stores into a folder that Spark empties, and never uses the network.
@objc(SparkShareViewController) final class ShareViewController: NSViewController {
    private var height: NSLayoutConstraint?

    override func loadView() {
        let inbox = ShareFolder.inbox()
        let look = inbox?.look ?? (.cloud, .system)

        let palette = look.palette
        func tone(_ tone: Tone) -> Color {
            Color(nsColor: NSColor(name: nil) { @Sendable appearance in
                let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return NSColor(hex: tone.hex(palette, dark: dark))
            })
        }
        let colours = ShareColours(paper: tone(.paper), soft: tone(.soft), ink: tone(.ink), muted: tone(.muted), rule: tone(.rule), accent: tone(.accent),
                                   onAccent: Color(nsColor: NSColor(name: nil) { @Sendable in $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(hex: 0x14213D) : .white }),
                                   warm: tone(.warm), segment: tone(.side))
        let sheet = ShareSheet(
            items: (extensionContext?.inputItems as? [NSExtensionItem]) ?? [],
            layout: .mac, colours: colours, goesToLibrary: true,
            keeps: { ShareFolder.keeps($0) },
            message: { $0 is ShareFolder.Missing ? "没有找到 Spark 的文件夹。请先打开一次 Spark，再分享。" : Inbox.message($0) },
            save: { shared, choice in
                // Spark makes the folder. The sandbox does not let the extension do that.
                guard let inbox, FileManager.default.fileExists(atPath: inbox.path) else { throw ShareFolder.Missing() }
                _ = try inbox.add(title: choice.title, address: shared.address, text: shared.text, remark: choice.remark,
                                  files: shared.files, later: choice.later, shared: true)
            },
            done: { [weak self] saved in
                if saved {
                    self?.extensionContext?.completeRequest(returningItems: nil)
                } else {
                    self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
                }
            },
            later: { on in
                Toggle("稍后再读", isOn: on).toggleStyle(ShareSwitch(on: tone(.signal), off: tone(.off)))
            })
        // The window of the other app takes its size now and ignores a later one, so it is judged from the kind of
        // what was shared, before any of it is read.
        let size = NSSize(width: 520, height: Self.height(of: (extensionContext?.inputItems as? [NSExtensionItem]) ?? []))
        let content = NSHostingView(rootView: sheet)
        content.sizingOptions = []
        view = NSView(frame: NSRect(origin: .zero, size: size))
        content.frame = view.bounds
        content.autoresizingMask = [.width, .height]
        view.addSubview(content)
        if look.shade != .system { view.appearance = NSAppearance(named: look.shade == .dark ? .darkAqua : .aqua) }
        preferredContentSize = size
    }

    /// A little more than the page needs, within the screen. More than that scrolls.
    private static func height(of items: [NSExtensionItem]) -> CGFloat {
        let providers = items.flatMap { $0.attachments ?? [] }
        let has = { (type: UTType) in providers.filter { $0.hasItemConformingToTypeIdentifier(type.identifier) }.count }
        let pictures = has(.image), documents = has(.pdf) + has(.movie)
        let wanted: CGFloat = if pictures > 0 {
            pictures > 4 ? 590 : 480
        } else if documents > 0 {
            350 + 64 * CGFloat(documents)
        } else if has(.url) > 0 {
            390
        } else {
            480
        }
        return min(wanted, max(320, (NSScreen.main?.visibleFrame.height ?? 800) - 120))
    }
}

/// The switch of the design, which is larger than the Mac's own.
private struct ShareSwitch: ToggleStyle {
    let on, off: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            Capsule().fill(configuration.isOn ? on : off).frame(width: 51, height: 31)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.15), radius: 2, y: 1).padding(2) }
                .contentShape(.rect)
                .onTapGesture { configuration.isOn.toggle() }
        }
        .focusable()
        .onKeyPress(.space) { configuration.isOn.toggle(); return .handled }
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }
}
