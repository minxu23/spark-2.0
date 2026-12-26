import CoreText
import SparkMobile
import SwiftUI

/// 「收录到 Spark」 in the system's share sheet. It stores on this phone and never uses the network.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let group = Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String
        let inbox = group.flatMap(InboxFolder.shared(group:))
        // As the person chose it in Spark. Read again each time, because the system may keep this process.
        let look = inbox?.look ?? (.cloud, .system)
        overrideUserInterfaceStyle = switch look.shade { case .system: .unspecified; case .light: .light; case .dark: .dark }
        Self.registerReadingFont()
        view.backgroundColor = .clear

        let palette = look.palette
        let colours = ShareColours(paper: .tone(.paper, of: palette), soft: .tone(.soft, of: palette), ink: .tone(.ink, of: palette),
                                   muted: .tone(.muted, of: palette), rule: .tone(.rule, of: palette), accent: .tone(.accent, of: palette),
                                   onAccent: Color(uiColor: UIColor { @Sendable in $0.userInterfaceStyle == .dark ? UIColor(hex: 0x14213D) : .white }),
                                   warm: .tone(.warm, of: palette), segment: .tone(.side, of: palette))
        let sheet = ShareSheet(
            items: (extensionContext?.inputItems as? [NSExtensionItem]) ?? [],
            layout: traitCollection.userInterfaceIdiom == .pad ? .pad : .phone,
            colours: colours,
            goesToLibrary: inbox?.goesToLibrary == true,
            message: { $0 is Unshared ? "这个安装包不能与 Spark 共用存储，没有保存。" : Inbox.message($0) },
            save: { shared, choice in
                guard let inbox else { throw Unshared() }
                _ = try inbox.add(title: choice.title, address: shared.address, text: shared.text, remark: choice.remark,
                                  files: shared.files, staysHere: choice.staysHere, later: choice.later, shared: true)
            },
            done: { [weak self] saved in
                if saved {
                    self?.extensionContext?.completeRequest(returningItems: nil)
                } else {
                    self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
                }
            },
            later: { Toggle("稍后再读", isOn: $0).toggleStyle(PaletteSwitch(palette: palette)) })
        let content = UIHostingController(rootView: sheet)
        content.view.backgroundColor = .clear
        addChild(content)
        content.view.frame = view.bounds
        content.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content.view)
        content.didMove(toParent: self)
    }

    private struct Unshared: Error {}

    /// The font of articles is a file of the app around this extension, two folders up.
    private static func registerReadingFont() {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        CTFontManagerRegisterFontsForURL(app.appending(path: "LXGWWenKai-Regular.ttf") as CFURL, .process, nil)
    }
}
