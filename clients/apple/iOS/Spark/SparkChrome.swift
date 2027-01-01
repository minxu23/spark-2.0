import SparkCore
import SparkMobile
import SwiftUI

enum SparkForm: Equatable {
    case phone, duo, pad

    static func resolve(size: CGSize, tablet: Bool, fold: Fold?, sideControls: Bool) -> Self {
        if tablet { return size.width > Place.singleColumn ? .pad : .phone }
        if fold != nil || sideControls || (size.width >= 448 && size.height >= 480 && size.height < size.width * 1.67) {
            return .duo
        }
        return .phone
    }

    static let railWidth: CGFloat = 84
    static let duoColumnWidth: CGFloat = .infinity

    // Includes the separator, whether it overlays the shelf or sits next to the reader.
    static func padRailWidth(_ width: CGFloat) -> CGFloat {
        min(324, max(260, width - 480))
    }

    // Resolve once in the shell. A navigation transition or a drawer may
    // briefly resize its children, but must not change the reading column.
    func margin(contentWidth: CGFloat) -> CGFloat {
        min(52, max(24, (contentWidth * 0.06).rounded()))
    }
}

/// A normal pop moves the previous page behind the stationary Duo rail.
/// Pop only the navigation controller that owns this visible page. Never
/// search the window for a stack: it may belong to a different tab or sheet.
@MainActor final class ColumnReturn {
    weak var anchor: UIView?

    struct Anchor: UIViewRepresentable {
        let owner: ColumnReturn
        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            owner.anchor = view
            return view
        }
        func updateUIView(_ view: UIView, context: Context) { owner.anchor = view }
    }

    func callAsFunction(_ dismiss: DismissAction) {
        guard let anchor, anchor.window != nil else { dismiss(); return }
        var next: UIResponder? = anchor
        while let responder = next {
            if let host = responder as? UIViewController, let stack = host.navigationController,
               let top = stack.topViewController, stack.viewControllers.count > 1,
               anchor.isDescendant(of: top.view) {
                guard stack.transitionCoordinator == nil else { return }
                if stack.popViewController(animated: false) != nil { return }
                break
            }
            next = responder.next
        }
        dismiss()
    }
}

/// Inline headers replace the system back affordance. A short drag cancels.
struct ColumnEdgeReturn: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    @Environment(\.layoutDirection) private var direction
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .leading) {
                if enabled {
                    // Keep edge drags out of the system's expanded button hit
                    // areas, even when a short drag ends over “Read more”.
                    Color.clear.frame(width: 18)
                        .contentShape(.rect)
                        .gesture(gesture)
                        .accessibilityHidden(true)
                        .padding(.top, 62)
                }
            }
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local).onEnded { drag in
            let rtl = direction == .rightToLeft
            let travel = rtl ? -drag.translation.width : drag.translation.width
            guard enabled, width > 0,
                  travel > min(122, width * 0.3), travel > 2 * abs(drag.translation.height) else { return }
            action()
        }
    }
}

/// Keep an inline page on the same rail as its parent during navigation.
/// Cleanup belongs to the originating tab even if another tab is already visible.
struct InlineHeader: ViewModifier {
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @State private var owner = UUID()
    @State private var registered: Place.Tab?
    let tab: Place.Tab?
    var inline = true

    func body(content: Content) -> some View {
        content.toolbar(inline ? .hidden : .visible, for: .navigationBar)
            .onAppear {
                let active = tab ?? place.tab
                registered = active
                chrome.setHeader(owner, inline: inline, on: active)
            }
            .onChange(of: inline) {
                if let registered { chrome.setHeader(owner, inline: inline, on: registered) }
            }
            .onDisappear {
                if let registered { chrome.setHeader(owner, inline: false, on: registered) }
                registered = nil
            }
    }
}

extension EnvironmentValues {
    // The reader replaces the iPad rail. Keep the underlying page at its
    // final width even while its navigation stack occupies the whole window.
    @Entry var sparkHomeWidth: CGFloat? = nil
}

private struct HomeColumn: ViewModifier {
    @Environment(\.sparkHomeWidth) private var homeWidth
    let tab: Place.Tab

    func body(content: Content) -> some View {
        content.frame(width: homeWidth)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(InlineHeader(tab: tab))
    }
}

/// Pushed pages keep the system back bar. Only their content shares the home column.
enum SparkDetailInsets {
    case page       // The page already uses sparkMargin.
    case plainRows  // The list rows carry BlueTopMeasure.margin on each side.
    case form       // The system supplies the group margins.
}

private struct DetailColumn: ViewModifier {
    @Environment(\.sparkForm) private var form
    @Environment(\.inMineStack) private var inMineStack
    @Environment(\.sparkMargin) private var margin
    let insets: SparkDetailInsets

    func body(content: Content) -> some View {
        let expanded = inMineStack && form == .duo
        // A fold changes measurements, never the identity of the page or an in-progress edit.
        Group {
            switch insets {
            case .page: content
            case .plainRows: content.padding(.horizontal, inMineStack ? margin - BlueTopMeasure.margin : 0)
            case .form: content.contentMargins(.horizontal, expanded ? margin : nil, for: .scrollContent)
            }
        }
        .frame(maxWidth: expanded ? SparkForm.duoColumnWidth : nil)
        .frame(maxWidth: expanded ? .infinity : nil)
        .background { if expanded { Color.tone(.paper).ignoresSafeArea() } }
    }
}

extension View {
    func sparkDetailColumn(_ insets: SparkDetailInsets = .page) -> some View {
        modifier(DetailColumn(insets: insets))
    }

    func sparkInlineHeader() -> some View { modifier(InlineHeader(tab: nil)) }

    func sparkHomeColumn(_ tab: Place.Tab) -> some View {
        modifier(HomeColumn(tab: tab))
    }
}

private enum FormKey: EnvironmentKey { static let defaultValue: SparkForm = .phone }
private enum MarginKey: EnvironmentKey { static let defaultValue: CGFloat = 21 }

extension EnvironmentValues {
    @Entry var inMineStack = false

    var sparkMargin: CGFloat {
        get { self[MarginKey.self] }
        set { self[MarginKey.self] = newValue }
    }

    var sparkForm: SparkForm {
        get { self[FormKey.self] }
        set { self[FormKey.self] = newValue }
    }
}

/// Owned by one window and one connection. Never persist search or reading state here.
@Observable final class SparkChrome {
    enum Sheet: String, Identifiable {
        case capture, following, ask
        var id: String { rawValue }
    }

    let isModal: Bool
    init(isModal: Bool = false) { self.isModal = isModal }
    var sheet: Sheet?
    var adding: Adding?
    var focusing = false
    var drawer = false
    var rail = true
    var readerPanelOpen = false
    enum ReaderTool { case notes }
    struct ToolRequest {
        let id = UUID()
        let reader: UUID
        let tool: ReaderTool
    }
    // Store identifiers only. The shell must never retain a reader or its document.
    var readerOwners: [Place.Tab: UUID] = [:]
    var readerRequest: ToolRequest?
    var focusedReaders = Set<UUID>()
    func isFocused(_ tab: Place.Tab) -> Bool {
        guard let owner = readerOwners[tab] else { return false }
        return focusedReaders.contains(owner)
    }
    var focusStyle = false
    var shelfFocusing = false
    var shelfPanel = false
    var form: SparkForm = .phone
    /// The pages of each tab that draw their own top. A sheet over a page may hold one too, so one page that goes
    /// must not speak for those that stay.
    private var headers: [Place.Tab: Set<UUID>] = [:]
    func setHeader(_ page: UUID, inline: Bool, on tab: Place.Tab) {
        var pages = headers[tab] ?? []
        if inline { pages.insert(page) } else { pages.remove(page) }
        if headers[tab] != pages { headers[tab] = pages }
    }
    /// Whether the page in front needs the bar of the system. Before the first page has come, nothing is known.
    func hasSystemBar(_ tab: Place.Tab) -> Bool { headers[tab]?.isEmpty == true }

    private(set) var pendingSources: SubscriptionPendingSources?

    func showPendingSources(_ sources: SubscriptionPendingSources) {
        guard pendingSources !== sources else { return }
        pendingSources = sources
        shelfPanel = false
    }

    func hidePendingSources(_ sources: SubscriptionPendingSources) {
        guard pendingSources === sources else { return }
        pendingSources = nil
        shelfPanel = false
    }

    var panelOpen: Bool { form == .pad ? rail : drawer }
    func openPanel() {
        if form == .pad { rail = true } else { drawer = true }
    }
    func closePanel() {
        if form == .pad { rail = false } else { drawer = false }
    }
    func changeForm(_ new: SparkForm) {
        guard form != new else { return }
        drawer = false
        form = new
    }
}

struct AskSparkButton: View {
    @Environment(SparkChrome.self) private var chrome

    var body: some View {
        Button {
            chrome.drawer = false
            chrome.sheet = .ask
        } label: {
            HStack(spacing: 6) {
                SparkMark()
                Text("问 Spark").font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.tone(.accent)).lineLimit(1).minimumScaleFactor(0.85)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("spark.ask")
        .accessibilityHint("自由提问，或交代一件事")
    }
}

struct SparkPageHeader<Actions: View>: View {
    let title: String?
    let actions: Actions
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @Environment(\.dynamicTypeSize) private var size

    init(_ title: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.actions = actions()
    }

    var body: some View {
        let compact = form == .phone
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 4))
        layout {
            HStack(spacing: 10) {
                if form != .pad { AskSparkButton() }
                if let title {
                    Text(verbatim: title)
                        .font(.system(size: compact ? 14 : 15, weight: .medium))
                        .foregroundStyle(Color.tone(.ink))
                        .lineLimit(size.isAccessibilitySize ? nil : 1)
                        .minimumScaleFactor(0.84)
                        .accessibilityAddTraits(.isHeader)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                actions
                if compact { SparkTools() }
            }
            .font(.system(size: 14, weight: .medium))
            .padding(.trailing, compact ? -10 : 0)
        }
        .padding(.horizontal, margin)
        .frame(minHeight: form == .pad ? 48 : compact ? 56 : 58)
        .overlay(alignment: .bottom) {
            if form == .duo || title == nil { Color.tone(.rule).frame(height: 1) }
        }
    }
}

extension SparkPageHeader where Actions == EmptyView {
    init(_ title: String) { self.init(title) { EmptyView() } }
}

struct SparkMark: View {
    var body: some View {
        Image(.sparkMark).renderingMode(.template).resizable().scaledToFit().frame(width: 20, height: 20)
            .foregroundStyle(Color.tone(.signal)).accessibilityHidden(true)
    }
}

struct SparkTools: View {
    @Environment(MobileSession.self) private var session
    @Environment(SparkChrome.self) private var chrome
    @Environment(Place.self) private var place
    @Environment(\.sparkForm) private var form
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reading: Bool { place.readingArticle }
    private var open: Bool { reading ? chrome.readerPanelOpen : chrome.panelOpen }

    var body: some View {
        let vertical = form == .duo
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: form == .phone ? 0 : 1))
        layout {
            if vertical { duoTools }
            tool("全库搜索", "magnifyingglass") {
                chrome.drawer = false
                place.search(ShelfFilter(), isPhone: true)
            }
            tool("新建或收录", "plus") {
                chrome.drawer = false
                chrome.sheet = .capture
            }
            .contextMenu {
                ForEach([Adding.link, .note, .file] + (session.subscriptions == nil ? [] : [.feed])) { start in
                    Button(start.title, systemImage: start.symbol) {
                        chrome.drawer = false
                        chrome.adding = start
                    }
                }
            }
            if !vertical { toggle }
        }
        .buttonStyle(.plain)
    }

    // Reserve all three positions on every page. Search, add and the tab bar
    // never move when a document arrives or the previous view reappears.
    private var duoTools: some View {
        VStack(spacing: 2) {
            if let owner = chrome.readerOwners[place.tab] {
                toggle
                tool("笔记", "square.and.pencil") { send(.notes, to: owner) }
                Spacer(minLength: 0)
            } else {
                if (place.tab == .today && chrome.focusing) || (place.tab == .shelf && chrome.shelfFocusing) {
                    typeButton { chrome.focusStyle = true }
                } else {
                    toggle
                }
                Spacer(minLength: 0)
            }
        }
        // Room for two tools. The rail begins low enough for the dial with the location arrow above it.
        .frame(height: 106, alignment: .top)
        .padding(.bottom, 23)
        .overlay(alignment: .bottom) {
            Color.tone(.rule).frame(width: 24, height: 1).padding(.bottom, 11)
        }
    }

    private func typeButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: "Aa").font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44).contentShape(.rect)
        }.accessibilityLabel("阅读与外观")
    }

    private func send(_ tool: SparkChrome.ReaderTool, to owner: UUID) {
        chrome.readerRequest = .init(reader: owner, tool: tool)
    }

    private var toggle: some View {
        tool(open ? "收起右栏" : "打开右栏", "sidebar.right", active: open) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                if reading { chrome.readerPanelOpen.toggle() }
                else if chrome.panelOpen { chrome.closePanel() }
                else { chrome.openPanel() }
            }
        }
    }

    private func tool(_ label: String, _ symbol: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .frame(width: 44, height: 44)
                .foregroundStyle(Color.tone(active ? .accent : .ink))
                .background(active ? Color.tone(.signal).opacity(0.09) : Color.clear, in: Circle())
                .contentShape(.rect)
        }.accessibilityLabel(label)
    }
}

@MainActor extension Place {
    var readingArticle: Bool {
        switch tab {
        case .today: today != nil || readers > 0
        case .shelf: shelf != nil || visit != nil || steps.article != nil || readers > 0
        case .review: review?.showsReader == true || readers > 0
        case .mine: readers > 0
        }
    }
}
