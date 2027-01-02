import SparkCore
import SparkMobile
import SwiftUI

/// Each window keeps its own routes. The same stacks remain mounted as the window changes shape.
struct SparkShell: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @State private var chrome = SparkChrome()
    @State private var catalogs = CatalogState()
    @State private var today = StudyCatalog()
    @Environment(\.scenePhase) private var phase

    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        @Bindable var place = place
        GeometryReader { g in
            // The system may move the toolbar when we supply our own rail.
            // Measure the whole window, including the strip and keyboard, so
            // that moving either cannot switch the shell back to phone mode.
            let full = CGSize(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing,
                              height: g.size.height + g.safeAreaInsets.top + g.safeAreaInsets.bottom)
            let form = SparkForm.resolve(size: full, tablet: UIDevice.current.userInterfaceIdiom == .pad,
                                         fold: place.fold, sideControls: height == .regular && full.width >= 448 && full.height < full.width * 1.87)
            let wide = form == .pad
            let focused = chrome.isFocused(place.tab)
            let railWidth = wide && chrome.rail ? SparkForm.padRailWidth(g.size.width) : 0
            let contentWidth = form == .duo
                ? max(0, full.width - g.safeAreaInsets.leading - SparkForm.railWidth)
                : max(0, g.size.width - railWidth)
            let rail = wide && chrome.rail && !place.readingArticle
            let drawer = !wide && chrome.drawer && !place.readingArticle
            VStack(spacing: 0) {
                if wide && !focused { SparkTopBar() }
                HStack(spacing: 0) {
                    ZStack(alignment: .trailing) {
                        VStack(spacing: 0) {
                            pages
                                .modifier(ContentToolbar(horizontal: form == .duo && chrome.hasSystemBar(place.tab)))
                                .undoes()
                            if form == .phone && !place.isPicking && !focused {
                                SparkNavigation()
                                    .padding(.horizontal, 21).frame(maxWidth: 562, minHeight: 68)
                            }
                        }
                        .accessibilityHidden(drawer)
                        if drawer {
                            drawerPanel(form: form).padding(.top, form == .phone ? 56 : 0)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Reserve the system strip exactly once, even during a pop
                    // when UIKit hands the navigation stack a temporary safe area.
                    .frame(width: form == .duo ? contentWidth : nil)
                    if rail { panel(form: form).frame(width: railWidth) }
                    if form == .duo {
                        SparkRail(insets: g.safeAreaInsets, focused: focused)
                            // The rail already accounts for its own bottom clearance.
                            .ignoresSafeArea(.container, edges: .bottom)
                    }
                }
                // The Duo already reserves the system rail. Count it just once.
                .ignoresSafeArea(.container, edges: form == .duo ? .trailing : [])
            }
            .overlay {
                if place.sidebar && wide { Sidebar(connection: connection) }
            }
            .sheet(isPresented: $chrome.focusStyle) {
                NavigationStack {
                    StyleView().toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { chrome.focusStyle = false }
                        }
                    }
                }
            }
            .sheet(item: $place.finding) { finding in
                SearchView(connection: connection, scope: finding.part)
                    .modifier(ModalReadingTools())
                    .presentationDetents([.fraction(0.84), .large])
                    .presentationBackground(Color.tone(.paper))
            }
            .adds($chrome.adding, to: connection)
            .sheet(item: $chrome.sheet) { sheet in
                switch sheet {
                case .ask:
                    if let episodes = session.episodes {
                        AskCover(episodes: episodes)
                            .modifier(ModalReadingTools())
                            .presentationDetents([.height(456), .large])
                            .presentationBackground(Color.tone(.paper))
                    } else {
                        ContentUnavailableView("暂时无法提问", systemImage: "text.bubble", description: Text("请先在「我的」中打开本机资料库。"))
                            .presentationDetents([.medium])
                    }
                case .capture: AddView(connection: connection)
                case .following: TodayFollowing(connection: connection)
                }
            }
            // SparkNavigation occupies its own row. No floating tab bar covers the list.
            .environment(\.tabRoom, 0)
            .environment(\.isPhone, !wide)
            .environment(\.hasRail, form == .duo)
            .environment(\.sparkForm, form)
            .environment(\.sparkHomeWidth, wide ? contentWidth : nil)
            .environment(\.sparkMargin, form.margin(contentWidth: contentWidth))
            .onChange(of: form, initial: true) {
                chrome.changeForm(form)
                if !wide { place.sidebar = false }
                chrome.readerPanelOpen = wide && chrome.rail && place.readingArticle && !chrome.isFocused(place.tab)
            }
            .onChange(of: focused) { _, now in
                if now { chrome.readerPanelOpen = false }
                else if wide && chrome.rail && place.readingArticle { chrome.readerPanelOpen = true }
            }
            .onChange(of: chrome.sheet) { if chrome.sheet != nil { chrome.drawer = false } }
            .onChange(of: place.finding) { if place.finding != nil { chrome.drawer = false } }
            .onChange(of: place.tab) {
                chrome.drawer = false
                chrome.shelfPanel = false
                chrome.readerPanelOpen = wide && chrome.rail && place.readingArticle && !chrome.isFocused(place.tab)
            }
            .onChange(of: place.readingArticle) {
                chrome.drawer = false
                chrome.readerPanelOpen = wide && chrome.rail && place.readingArticle && !chrome.isFocused(place.tab)
            }
        }
        .foregroundStyle(Color.tone(.ink))
        .background(Color.tone(.paper).ignoresSafeArea())
        .environment(chrome)
        .environment(catalogs)
        .onChange(of: connection.catalogPreferenceKey, initial: true) { _, key in
            catalogs.switchCatalog(to: key)
        }
        .environment(today)
        .onChange(of: session.connection?.id) { old, _ in
            guard old != nil else { return }
            today.clear()
            chrome.drawer = false
            if chrome.sheet == .following { chrome.sheet = nil }
            if connection.isLocal, let episodes = session.episodes, phase == .active {
                Task { await today.load(episodes) }
            }
        }
        .onChange(of: phase) {
            if phase != .active { today.clear(); session.episodes?.study?.pause() }
        }
    }

    private func drawerPanel(form: SparkForm) -> some View {
        GeometryReader { size in
            ZStack(alignment: .trailing) {
                Button { chrome.closePanel() } label: {
                    Color(red: 0.043, green: 0.063, blue: 0.118).opacity(0.30).contentShape(.rect)
                }.accessibilityLabel("关闭右栏")
                    .ignoresSafeArea(.container, edges: form == .duo ? .bottom : [])
                panel(form: form).frame(width: min(292, max(1, size.size.width - 50)))
                    .background(Color.tone(.paper))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { chrome.closePanel() }
                    .transition(.move(edge: .trailing))
            }
        }
    }

    private func panel(form: SparkForm) -> some View {
        SparkSidePanel(connection: connection)
            .overlay(alignment: .leading) {
                Color.tone(.rule).frame(width: 1)
                    .ignoresSafeArea(.container, edges: form == .duo ? .bottom : [])
                    .allowsHitTesting(false)
            }
    }

    private var pages: some View {
        @Bindable var place = place
        return TabView(selection: $place.tab) {
            MorningPage(connection: connection).sparkTab(.today)
            Group {
                if connection.hasFilters { ShelfView(connection: connection) }
                else { BasicShelf(connection: connection) }
            }.sparkTab(.shelf)
            if connection.hasReviews || connection.hasFilters {
                ReviewView(connection: connection).sparkTab(.review)
            }
            MineView(connection: connection).sparkTab(.mine)
        }
        .modifier(StableTabs())
    }
}

private struct StableTabs: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.tabViewStyle(.tabBarOnly) }
        else { content }
    }
}

private extension View {
    func sparkTab(_ tab: Place.Tab) -> some View {
        toolbar(.hidden, for: .tabBar)
            .overlayPreferenceValue(PadToolbarKey.self, alignment: .top) { toolbar in
                // Nested library and research pages still supply their own actions.
                toolbar
            }
            .tag(tab)
    }
}

/// Older services only support a flat list, without source queries.
private struct BasicShelf: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(\.sparkMargin) private var margin
    var body: some View {
        @Bindable var place = place
        NavigationStack {
            VStack(spacing: 0) {
                SparkPageHeader("书架")
                ShelfListing(connection: connection, list: connection.shelf, marks: false, selection: $place.shelf)
                    .padding(.horizontal, margin - 21)
            }
            .sparkHomeColumn(.shelf)
            .navigationDestination(item: $place.shelf) { key in
                if let page = connection.page(key) {
                    ReaderView(page: page)
                }
            }
        }
        .reads(connection.shelf, of: connection)
    }
}

private struct SparkTopBar: View {
    @Environment(\.sparkMargin) private var margin
    var body: some View {
        ZStack {
            HStack(spacing: 7) {
                AskSparkButton()
                Spacer()
                SparkTools().padding(.trailing, -11.5)
            }.padding(.horizontal, margin)
            SparkNavigation()
        }.frame(height: 76)
    }
}

private struct SparkRail: View {
    let insets: EdgeInsets
    let focused: Bool

    // The island, the time and the network dial are drawn over the top of the
    // strip, and the safe area does not always count all of them. Measured from
    // the top of the screen, the tools start below the dial.
    private var top: CGFloat { max(8, 248 - insets.top) }
    private var axisInset: CGFloat { 6 }

    var body: some View {
        GeometryReader { area in
            // Nothing here scrolls while it fits: a dragged or settled offset
            // would put a button under the system's signs or off the screen.
            ViewThatFits(in: .vertical) {
                column
                column.environment(\.tightRail, true)
                ScrollView { column.environment(\.tightRail, true) }
                    .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity)
            .frame(height: max(0, area.size.height - top - 16), alignment: .top)
            .padding(.top, top)
        }
        .frame(width: SparkForm.railWidth)
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .background(Color.tone(.ink).opacity(0.045).ignoresSafeArea())
        .overlay(alignment: .leading) { Color.tone(.rule).frame(width: 1) }
    }

    private var column: some View {
        VStack(spacing: 6) {
            if !focused {
                SparkTools().padding(4)
                Spacer(minLength: 0)
                SparkNavigation()
            }
        }
        .padding(.trailing, axisInset * 2)
    }
}

extension EnvironmentValues {
    /// The Duo's strip is too short for its buttons at their usual height.
    @Entry var tightRail = false
}

private struct SparkNavigation: View {
    @Environment(Place.self) private var place
    @Environment(\.sparkForm) private var form
    @Environment(\.tightRail) private var tight
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.tabs) private var tabs
    @State private var anchor = UIView()
    @Environment(MobileSession.self) private var session

    var body: some View {
        let layout = form == .duo ? AnyLayout(VStackLayout(spacing: tight ? 2 : 5)) : AnyLayout(HStackLayout(spacing: 1))
        layout {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    chrome.drawer = false
                    if tab == place.tab { goBack() } else { place.tab = tab }
                } label: { label(tab) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.name)
                    .accessibilityIdentifier("spark.tab.\(String(describing: tab))")
                    .accessibilityAddTraits(tab == place.tab ? .isSelected : [])
            }
        }
        .padding(form == .phone ? 5 : 4)
        .frame(height: form == .phone ? 62 : nil)
        .background(Color.tone(.side), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.gray.opacity(0.16)))
        .shadow(color: .black.opacity(form == .phone ? 0.06 : 0), radius: 8, y: 3)
        .background { Anchor(view: anchor).allowsHitTesting(false).accessibilityHidden(true) }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isTabBar)
    }

    private struct Anchor: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    /// What the bar of the system does when the open tab is touched again: back to its first page, or to the top of it.
    private func goBack() {
        guard let window = anchor.window, let root = window.rootViewController else { return }
        func shown(_ controller: UIViewController) -> [UIViewController] {
            guard controller.viewIfLoaded?.window != nil else { return [] }
            return [controller] + controller.children.flatMap(shown)
        }
        if let stack = shown(root).compactMap({ $0 as? UINavigationController }).first(where: { $0.viewControllers.count > 1 }) {
            stack.popToRootViewController(animated: true)
            return
        }
        func lists(_ view: UIView) -> [UIScrollView] {
            guard !view.isHidden, view.window != nil else { return [] }
            return ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(lists)
        }
        let all = lists(root.view).filter { $0.scrollsToTop && $0.convert($0.bounds, to: window).intersects(window.bounds) }
        guard let list = all.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else { return }
        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: -list.adjustedContentInset.top), animated: true)
    }

    private func label(_ tab: Place.Tab) -> some View {
        let chosen = place.tab == tab
        let layout = form == .pad ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 2))
        return layout {
            Image(systemName: chosen && tab != .review ? tab.symbol + ".fill" : tab.symbol)
                .font(.system(size: form == .pad ? 15 : 20, weight: .medium))
                .foregroundStyle(Color.tone(chosen ? .signal : .ink))
                .overlay(alignment: .topTrailing) {
                    if tab == .review, (session.research?.dueCount ?? 0) > 0 {
                        Circle().fill(.red).frame(width: 7, height: 7).offset(x: 5, y: 1)
                    }
                }
            if form != .duo {
                Text(tab.name).font(.system(size: form == .pad ? 14 : 11, weight: chosen ? .semibold : .medium))
                    .foregroundStyle(Color.tone(chosen ? .accent : .ink))
                    .lineLimit(1)
            }
        }
        .frame(width: form == .duo ? 44 : form == .pad ? 83 : nil,
               height: form == .duo ? (tight ? 40 : 44) : form == .phone ? 47 : 44)
        .frame(maxWidth: form == .phone ? .infinity : nil)
        .background(chosen ? Color.tone(.signal).opacity(0.095) : .clear, in: Capsule())
        .contentShape(.rect)
    }
}


/// A sheet covers the Duo rail. Keep reader controls inside its own navigation
/// stack, without replacing the owner of tools on the page below.
struct ModalReadingTools: ViewModifier {
    @Environment(\.sparkForm) private var form
    @State private var local = SparkChrome(isModal: true)

    @ViewBuilder func body(content: Content) -> some View {
        if form == .duo {
            content.environment(local)
                .environment(\.sparkForm, SparkForm.phone)
                .environment(\.sparkHomeWidth, nil)
                .environment(\.sparkMargin, 21)
                .environment(\.hasRail, false)
                .modifier(ContentToolbar(horizontal: true))
        } else {
            content
        }
    }
}

/// The system's vertical navigation items would share the same strip as SparkRail.
/// Keep the navigation stack intact when the window changes shape.
private struct ContentToolbar: ViewModifier {
    let horizontal: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.toolbarVerticalBehavior(horizontal ? .disabled : .automatic)
        } else {
            content
        }
    }
}

