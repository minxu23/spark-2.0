import SparkMobile
import SwiftUI

/// Spark in the system's share sheet. It stores on this phone and never uses the network.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let group = Bundle.main.object(forInfoDictionaryKey: "SparkAppGroup") as? String
        let inbox = group.flatMap(InboxFolder.shared(group:))
        // As the person chose it in Spark. Read again each time, because the system may keep this process.
        let look = inbox?.look ?? (.cloud, .system)
        overrideUserInterfaceStyle = switch look.shade { case .system: .unspecified; case .light: .light; case .dark: .dark }
        view.backgroundColor = .clear

        let palette = look.palette
        let darkAccentInk = UIColor(hex: 0x14213D)
        let colours = ShareColours(paper: .tone(.paper, of: palette), soft: .tone(.soft, of: palette), ink: .tone(.ink, of: palette),
                                   muted: .tone(.muted, of: palette), rule: .tone(.rule, of: palette), accent: .tone(.accent, of: palette),
                                   onAccent: Color(uiColor: UIColor { @Sendable in $0.userInterfaceStyle == .dark ? darkAccentInk : .white }),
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
                                  files: shared.files, staysHere: choice.staysHere, later: choice.later,
                                  shared: true, visiblePage: shared.visiblePage)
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

    /// The system lays its own opaque sheet under this page. Without it the other app shows around the page.
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        var under: UIView? = view
        while let one = under {
            one.backgroundColor = .clear
            one.isOpaque = false
            under = one.superview
        }
    }

    private struct Unshared: Error {}
}
