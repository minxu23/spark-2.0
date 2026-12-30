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
    static let duoColumnWidth: CGFloat = 680
    static let padColumnWidth: CGFloat = 804

    var margin: CGFloat {
        switch self { case .phone: 21; case .duo: 24; case .pad: 44 }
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
                chrome.headers[active] = inline ? .inline(owner) : .native
            }
            .onChange(of: inline) {
                if let registered, registered == place.tab {
                    chrome.headers[registered] = inline ? .inline(owner) : .native
                }
            }
            .onDisappear {
                if let registered, chrome.headers[registered] == .inline(owner) {
                    chrome.headers[registered] = .native
                }
                registered = nil
            }
    }
}

/// Limit only tab roots. Pushed readers and their toolbars own their own width.
private struct HomeColumn: ViewModifier {
    @Environment(\.sparkForm) private var form
    @Environment(SparkChrome.self) private var chrome
    let tab: Place.Tab
    let limit: CGFloat

    func body(content: Content) -> some View {
        let available = form == .pad && !chrome.rail ? min(limit, SparkForm.padColumnWidth) : limit
        content.frame(maxWidth: form == .duo ? SparkForm.duoColumnWidth : available)
            .frame(maxWidth: .infinity)
            .padding(.top, form == .duo ? 14 : 0)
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
    let insets: SparkDetailInsets

    func body(content: Content) -> some View {
        let expanded = inMineStack && form == .duo
        // A fold changes measurements, never the identity of the page or an in-progress edit.
        Group {
            switch insets {
            case .page: content
            case .plainRows: content.padding(.horizontal, expanded ? form.margin - BlueTopMeasure.margin : 0)
            case .form: content.contentMargins(.horizontal, expanded ? form.margin : nil, for: .scrollContent)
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

    func sparkHomeColumn(_ tab: Place.Tab, maxWidth: CGFloat = .infinity) -> some View {
        modifier(HomeColumn(tab: tab, limit: maxWidth))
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
        case capture, following
        var id: String { rawValue }
    }

    var sheet: Sheet?
    var adding: Adding?
    var focusing = false
    var drawer = false
    var rail = true
    var readerPanelOpen = false
    var shelfPanel = false
    var form: SparkForm = .phone
    enum Header: Equatable { case inline(UUID), native }
    var headers: [Place.Tab: Header] = [:]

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

struct SparkPageHeader<Actions: View>: View {
    let title: String
    let actions: Actions
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @Environment(\.dynamicTypeSize) private var size

    init(_ title: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.actions = actions()
    }

    var body: some View {
        let compact = form == .phone
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 4))
        layout {
            HStack(spacing: compact ? 6 : 7) {
                if form != .pad && margin > 19 && !size.isAccessibilitySize {
                    SparkMark()
                }
                Text(verbatim: title)
                    .font(.system(size: compact ? 14 : 15, weight: .medium))
                    .foregroundStyle(Color.tone(.ink))
                    .lineLimit(size.isAccessibilitySize ? nil : 1)
                    .minimumScaleFactor(0.84)
                    .accessibilityAddTraits(.isHeader)
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                actions
                if compact { SparkTools() }
            }
            .font(.system(size: 14, weight: .medium))
            .padding(.trailing, compact ? -10 : 0)
        }
        .padding(.horizontal, margin)
        .frame(minHeight: form == .pad ? 48 : compact ? 56 : 44)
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
            if vertical { toggle }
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
        case .today: today != nil
        case .shelf: shelf != nil || visit != nil || steps.article != nil || readers > 0
        case .review: review?.showsReader == true || readers > 0
        case .mine: readers > 0
        }
    }
}
