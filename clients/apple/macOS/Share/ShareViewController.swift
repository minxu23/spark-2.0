import AppKit
import CoreText
import SparkMobile
import SwiftUI

/// The entry comes from the system. This line is never run.
@main enum SparkShare {
    static func main() {}
}

/// 「收录到 Spark」 in the share menu of the Mac. It stores into a folder that Spark empties, and never uses the network.
@objc(SparkShareViewController) final class ShareViewController: NSViewController {
    override func loadView() {
        let inbox = ShareFolder.inbox()
        let look = inbox?.look ?? (.cloud, .system)
        Self.registerReadingFont()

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
        let content = NSHostingController(rootView: sheet)
        content.sizingOptions = [.preferredContentSize]
        addChild(content)
        view = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.width, .height]
        view.addSubview(content.view)
        if look.shade != .system { view.appearance = NSAppearance(named: look.shade == .dark ? .darkAqua : .aqua) }
        preferredContentSize = view.frame.size
    }

    /// The window grows with the card, which is filled after it opened.
    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        preferredContentSize = viewController.preferredContentSize
    }

    /// The font of articles is a file of the app around this extension.
    private static func registerReadingFont() {
        let contents = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        CTFontManagerRegisterFontsForURL(contents.appending(path: "Resources/SparkMac_SparkMac.bundle/Fonts/LXGWWenKai-Regular.ttf") as CFURL, .process, nil)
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
