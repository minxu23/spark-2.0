import SwiftUI

/// The bar of a pushed page on an open Duo.
///
/// The system moves its strip with the network dial from the side to the top as soon as `toolbarVerticalBehavior` changes,
/// and the whole page jumps with it. So no page on the Duo may ask for the system's bar: it draws this one, in the same
/// place as `StudyBar`, and the strip stays at the side. iPhone and iPad keep the system's bar.
struct PageBar: ViewModifier {
    static let height: CGFloat = 58
    @Environment(\.sparkForm) private var form
    @Environment(\.sparkMargin) private var margin
    @Environment(\.dismiss) private var dismiss
    @State private var goBack = ColumnReturn()
    @State private var title = ""

    func body(content: Content) -> some View {
        let stands = form == .duo
        content
            .environment(\.standsInPageBar, stands)
            .safeAreaInset(edge: .top, spacing: 0) {
                if stands { Color.clear.frame(height: Self.height).accessibilityHidden(true) }
            }
            .overlayPreferenceValue(PageToolsKey.self, alignment: .top) { tools in
                if stands { bar(tools) }
            }
            .background { if stands { PageTitle(title: $title).allowsHitTesting(false).accessibilityHidden(true) } }
            .modifier(ColumnEdgeReturn(enabled: stands) { goBack(dismiss) })
            .modifier(InlineHeader(tab: nil, inline: stands))
    }

    private func bar(_ tools: PageToolsKey.Tools) -> some View {
        HStack(spacing: 6) {
            Button { goBack(dismiss) } label: {
                Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .accessibilityLabel("返回")
            .background { ColumnReturn.Anchor(owner: goBack).allowsHitTesting(false) }
            Group {
                if let middle = tools.middle { middle } else {
                    Text(verbatim: title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.tone(.ink))
                        .lineLimit(1).accessibilityAddTraits(.isHeader)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 14) { ForEach(tools.trailing.indices, id: \.self) { tools.trailing[$0] } }
                .labelStyle(.iconOnly).frame(minHeight: 44)
        }
        .font(.subheadline.weight(.medium))
        .tint(Color.tone(.accent)).foregroundStyle(Color.tone(.accent))
        .padding(.horizontal, margin)
        .frame(height: Self.height)
        .background(Color.tone(.paper))
    }
}

struct PageToolsKey: PreferenceKey {
    struct Tools {
        var middle: AnyView?
        var trailing = [AnyView]()
    }
    static var defaultValue: Tools { Tools() }
    static func reduce(value: inout Tools, nextValue: () -> Tools) {
        let next = nextValue()
        value.middle = next.middle ?? value.middle
        value.trailing += next.trailing
    }
}

/// A page that asks for the system's bar on iPhone and iPad. On an open Duo it must not, or the strip with the dial moves.
private struct SystemBar: ViewModifier {
    let shown: Bool
    @Environment(\.sparkForm) private var form

    func body(content: Content) -> some View {
        content.toolbar(shown && form != .duo ? .visible : .hidden, for: .navigationBar)
    }
}

extension EnvironmentValues {
    /// Whether a `PageBar` stands over this page, so that its buttons belong there and not in the system's bar.
    @Entry var standsInPageBar = false
}

extension View {
    /// For a page that is pushed. Its buttons must come from `pageTools` and `pageMiddle`, or the Duo does not show them.
    func pageBar() -> some View { modifier(PageBar()) }

    /// The system's bar, except on an open Duo, where the page draws its own.
    func systemBar(_ shown: Bool = true) -> some View { modifier(SystemBar(shown: shown)) }

    /// The buttons of a page, at the end of its bar.
    func pageTools<Tools: View>(_ placement: ToolbarItemPlacement = .topBarTrailing, @ViewBuilder _ tools: () -> Tools) -> some View {
        modifier(PageTools(tools: tools(), placement: placement))
    }

    /// What stands in the place of the title.
    func pageMiddle<Middle: View>(@ViewBuilder _ middle: () -> Middle) -> some View {
        modifier(PageMiddle(middle: middle()))
    }
}

private struct PageTools<Tools: View>: ViewModifier {
    let tools: Tools
    let placement: ToolbarItemPlacement
    @Environment(\.standsInPageBar) private var stands

    func body(content: Content) -> some View {
        content
            .toolbar { ToolbarItemGroup(placement: placement) { if !stands { tools } } }
            .transformPreference(PageToolsKey.self) { if stands { $0.trailing.append(AnyView(tools)) } }
    }
}

private struct PageMiddle<Middle: View>: ViewModifier {
    let middle: Middle
    @Environment(\.standsInPageBar) private var stands

    func body(content: Content) -> some View {
        content
            .toolbar { ToolbarItem(placement: .principal) { if !stands { middle } } }
            .transformPreference(PageToolsKey.self) { if stands { $0.middle = AnyView(middle) } }
    }
}

/// `navigationTitle` can be set but not read, and every page sets it. The page's own controller knows it, also while its bar is hidden.
private struct PageTitle: UIViewRepresentable {
    @Binding var title: String

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.found = { if title != $0 { title = $0 } } }

    final class Probe: UIView {
        var found: (String) -> Void = { _ in }
        private var watch: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            watch = nil
            guard window != nil else { return }
            var next: UIResponder? = self
            while let responder = next {
                if let host = responder as? UIViewController, host.parent is UINavigationController {
                    watch = host.navigationItem.observe(\.title, options: [.initial, .new]) { [weak self] item, _ in
                        // It changes while SwiftUI draws.
                        Task { @MainActor in self?.found(item.title ?? "") }
                    }
                    return
                }
                next = responder.next
            }
        }
    }
}
