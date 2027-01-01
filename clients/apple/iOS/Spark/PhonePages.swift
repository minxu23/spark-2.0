import SparkMobile
import SwiftUI

extension EnvironmentValues {
    /// Whether the window shows one page at a time, with the new look of the phone. Said once for the window, because a column on an iPad is always compact.
    @Entry var isPhone = false
    /// The controls of the system stand in a bar at the side of a tall window of one page, such as a closed Duo. Its three
    /// main pages have the card of the wider windows, with their title above it and their buttons in that bar.
    @Entry var hasRail = false
    /// The height of the status bar, for a `BlueTop` that reaches under it.
    @Entry var topRoom: CGFloat = 0
    /// The column of this page stands around it, so the page itself has only what is left.
    @Entry var hasOuterColumn = false
    /// How much blue stands above the list of a blue page. Nil on other pages.
    @Entry var bluePull: CGFloat?
    /// On a blue page in the dark, where the colour is painted behind the list and there is no card.
    @Entry var blueWash = false
    @Entry var hasSolidTop = false
    /// Whether the second column stands right of this page, which then ends short of the edge of the window.
    @Entry var hasColumnBeside = false
    /// An iPad with its own one row at the top of a main page, in the place of the two bars of the system. `PadTop`.
    @Entry var isPadTop = false
    /// The tabs of the account that is shown.
    @Entry var tabs: [Place.Tab] = []
    /// How far the floating bar reaches above the safe edge, with some room over it. Zero without the bar.
    @Entry var tabRoom = 0.0
}

/// The top of one of the four main pages: a large title and round buttons that stay where they are, while the page runs under them.
private struct MainPage<Buttons: View, Tools: ToolbarContent>: ViewModifier {
    let title: String
    @ViewBuilder let buttons: Buttons
    @ToolbarContentBuilder let tools: Tools
    /// A column of its own stands beside the page when the window has room for one.
    let hasColumn: Bool
    @Environment(\.isPhone) private var isOnePage
    @Environment(\.hasRail) private var hasRail
    /// Whether the top is that of a phone.
    private var isPhone: Bool { isOnePage && !hasRail }
    @Environment(Place.self) private var place
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        // A Duo is a phone, whose own rail of four entries is enough.
        let isPad = !isPhone && UIDevice.current.userInterfaceIdiom == .pad
        // A Duo that is open: the title stands in the page, under a bar, as on the three other pages.
        let isOpen = !isPhone && !isPad
        content
            .environment(\.isPadTop, isPad)
            .padding(.horizontal, isOpen ? BlueTopMeasure.duoSide : 0)
            .frame(maxWidth: isPad && !(hasColumn && place.showsColumn) ? BlueTopMeasure.widest : .infinity).frame(maxWidth: .infinity)
            .background(Color.tone(.paper).ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isOpen {
                    // As on the three other pages: the bar stays, so the titles stand at one height.
                    ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                    tools
                }
            }
            .toolbar(isPhone || isPad ? .hidden : .automatic, for: .navigationBar)
            .onScrolled { isScrolled = $0 }
            .safeAreaInset(edge: .top, spacing: 0) {
                if isPhone { PageTop(title: title, isScrolled: isScrolled) { buttons } }
                if isPad { Color.clear.frame(height: PadTop<EmptyView>.height).accessibilityHidden(true) }
                if isOpen {
                    Text(title).lettered(.page).foregroundStyle(Color.tone(.ink)).padding(.top, 7).accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, minHeight: BlueTopMeasure.titleRow, alignment: .topLeading)
                        .padding(.horizontal, BlueTopMeasure.margin + (isOpen ? BlueTopMeasure.duoSide : 0))
                        .padding(.top, BlueTopMeasure.openTop)
                }
            }
            .ignoresSafeArea(.container, edges: isOpen ? .top : [])
            .overlay(alignment: .top) { if isPad { PadTop(isScrolled: isScrolled, hasColumn: hasColumn) { buttons } } }
            .aboveTabs()
    }
}

/// A page whose list begins with a `BlueTop`. The list runs under the status bar; once the blue has left it, the page
/// colour and the title take that place.
private struct BluePage<Buttons: View, Tools: ToolbarContent>: ViewModifier {
    let title: String
    /// The same as on the blue, for the bar that stays on a phone once the blue has left.
    @ViewBuilder let buttons: Buttons
    @ToolbarContentBuilder let tools: Tools
    /// A column of its own stands beside the list of this page when the window has room for one.
    let hasColumn: Bool
    @Environment(\.isPhone) private var isOnePage
    @Environment(\.hasRail) private var hasRail
    /// Whether the top is that of a phone.
    private var isPhone: Bool { isOnePage && !hasRail }
    @Environment(\.dynamicTypeSize) private var size
    @Environment(Place.self) private var place
    /// How far the list was moved up. Below nought while it is pulled down.
    @State private var moved: CGFloat = 0
    /// Another page lies over this one.
    @State private var isCovered = false
    @Environment(\.hasOuterColumn) private var hasOuterColumn
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        // In the dark there is no card on any window: the colour runs from the upper edge of the screen into the page.
        let isWash = scheme == .dark
        let height = BlueTopMeasure.height(isPhone: isPhone, size: size)
        // The three pages keep to the middle of a wide window alike, unless a column takes the rest.
        let widest: CGFloat = isPhone || (hasColumn && place.showsColumn) ? .infinity : BlueTopMeasure.widest
        let isPad = !isPhone && UIDevice.current.userInterfaceIdiom == .pad
        let isDuo = !isPhone && !isPad
        GeometryReader { space in
            let room = isPhone ? space.safeAreaInsets.top : 0
            // Under the status bar: nothing while the top stands, the blue while it passes, the page after it.
            let isPassing = isPhone && moved > 1, isGone = isPhone && moved >= height - room - 4
            // An open Duo has nothing on the left of its upper edge, so the title stands there.
            let isOpen = !isPhone && !isPad
            content
                .padding(.horizontal, isOpen ? BlueTopMeasure.duoSide : 0)
                .environment(\.topRoom, room)
                .environment(\.bluePull, isPhone ? max(0, -moved) + room : nil)
                .environment(\.blueWash, isWash)
                .environment(\.isPadTop, isPad)
                .modifier(Moved { moved = $0 })
                .ignoresSafeArea(.container, edges: isPhone || isOpen ? .top : [])
                .overlay(alignment: .top) {
                    if isGone {
                        HStack(spacing: 12) {
                            Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.tone(.ink)).lineLimit(1).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            HStack(spacing: 0) { buttons }.buttonStyle(RoundButton()).floating().fixedSize()
                        }
                        .padding(.horizontal, 21).frame(minHeight: 51)
                            // In the dark the colour has not left the screen yet, and the page colour would be a black block on it.
                            .background {
                                if isWash {
                                    GeometryReader { row in
                                        let top = row.frame(in: .global).minY + moved
                                        LinearGradient(colors: [BlueWash.colour(at: top), BlueWash.colour(at: top + row.size.height)], startPoint: .top, endPoint: .bottom)
                                    }
                                    .ignoresSafeArea(edges: .top)
                                } else {
                                    Color.tone(.paper).ignoresSafeArea(edges: .top)
                                }
                            }
                            .overlay(alignment: .bottom) { if !isWash { PaperFade(edge: .top).frame(height: 12).offset(y: 12) } }
                    } else if isPassing {
                        // Only the status bar is covered, with the colour that stands there.
                        BlueTopEdge(moved: moved).frame(height: 0).background(alignment: .bottom) { BlueTopEdge(moved: moved).frame(height: room) }
                    }
                }
        }
        .frame(maxWidth: widest).frame(maxWidth: .infinity)
        .overlay(alignment: .top) {
            if isPad { PadTop(isScrolled: moved > 1, isWash: isWash, hasColumn: hasColumn, hasOuterColumn: hasOuterColumn) { buttons } }
        }
        .background {
            ZStack {
                Color.tone(.paper).ignoresSafeArea()
                if isWash {
                    // Over a clear layer, so that its height never becomes that of what is behind the page: a window
                    // lower than the colour would keep it from reaching under the lower edge.
                    Color.clear
                        .overlay(alignment: .top) {
                            ZStack(alignment: .top) {
                                // It moves with the list, and its first colour fills what a pull uncovers. On an iPad it
                                // stands: the row at the top stays there, and what passes under it needs a ground of its own.
                                BlueWash.stops(appearance.palette)[0].frame(height: isPad ? 0 : max(0, -moved))
                                BlueWash().offset(y: isPad ? 0 : -moved)
                            }
                        }
                        // On a Duo the bar at the side stays the colour of the page.
                        .ignoresSafeArea(edges: isDuo && hasRail ? [.top, .leading, .bottom] : .all)
                }
            }
        }
        // On an iPad the column of the split view ends at the status bar, and only what is behind the column reaches above it.
        .modifier(AboveColumn(colour: isPad && isWash && !isCovered ? BlueWash.stops(appearance.palette)[0] : nil))
        .onAppear { isCovered = false }
        .onDisappear { isCovered = true }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPhone, !isPad {
                // The title stands on the card below.
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                tools
            }
        }
        .toolbar(isPhone || isPad ? .hidden : .automatic, for: .navigationBar)
        // White status bar words over the blue of the light appearance.
        .toolbarColorScheme(isPhone && moved < height - 60 ? .dark : nil, for: .navigationBar)
        .aboveTabs()
    }
}

private struct AboveColumn: ViewModifier {
    let colour: Color?

    func body(content: Content) -> some View { content.paperBehindTabs(colour ?? Color.tone(.paper)) }
}

/// The colour at the upper edge of the blue top.
private struct BlueTopEdge: View {
    let moved: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if scheme == .dark {
            // The part of the wash that stands at the upper edge of the screen.
            Color.tone(.paper).overlay(alignment: .top) { BlueWash().offset(y: -moved) }.clipped()
        } else {
            Color.tone(.accent)
        }
    }
}

private struct Moved: ViewModifier {
    let action: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { action($1) }
        } else {
            // Read from where the top stands. Once its row is put away, it has long left.
            content.onPreferenceChange(BlueTopEdgeKey.self) { action($0.map { -$0 } ?? .greatestFiniteMagnitude) }
        }
    }
}

/// The page colour behind a list, with the blue above the top while such a list is pulled down.
private struct PageGround: View {
    @Environment(\.bluePull) private var pull
    /// A sheet over such a page inherits the value and has no blue of its own.
    @Environment(\.isPresented) private var isPresented
    @Environment(\.blueWash) private var isWash

    var body: some View {
        // Clear where the page behind draws its own colour.
        (isWash && !isPresented ? Color.clear : Color.tone(.paper)).overlay(alignment: .top) { if let pull, !isPresented, !isWash { Color.tone(.accent).frame(height: pull + 2) } }.ignoresSafeArea()
    }
}

// A split view can narrow the page, but the main toolbar belongs to the whole tab.
// Only pages that actually have a PadTop contribute a toolbar.
struct PadToolbarKey: PreferenceKey {
    static var defaultValue: AnyView? { nil }
    static func reduce(value: inout AnyView?, nextValue: () -> AnyView?) {
        let next = nextValue()
        if let next { value = next }
    }
}

private struct PadTop<Buttons: View>: View {
    let isScrolled: Bool
    /// Whether the colour of the dark stands behind the page.
    var isWash = false
    var hasColumn = false
    var hasOuterColumn = false
    @ViewBuilder let buttons: Buttons

    @State private var visible = true

    /// From the safe edge to where a page may begin.
    static var height: CGFloat { BlueTopMeasure.titleRow + BlueTopMeasure.cardGap + BlueTopMeasure.padGap }

    var body: some View {
        Color.clear.frame(height: 0)
            .preference(key: PadToolbarKey.self, value: visible ? AnyView(bar) : nil)
            .onAppear { visible = true }
            .onDisappear { visible = false }
    }

    private var bar: some View {
        PadToolbar(isScrolled: isScrolled, isWash: isWash,
                   hasColumn: hasColumn || hasOuterColumn, buttons: buttons)
    }
}

private struct PadToolbar<Buttons: View>: View {
    let isScrolled: Bool
    let isWash: Bool
    let hasColumn: Bool
    let buttons: Buttons
    @Environment(Place.self) private var place

    var body: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 0) {
                Button("侧栏", systemImage: "sidebar.left") { place.sidebar = true }.buttonStyle(RoundButton()).floating()
                Spacer(minLength: 8)
                HStack(spacing: 0) { buttons }.buttonStyle(RoundButton()).floating().fixedSize()
                if hasColumn, place.column {
                    Button(place.columnHidden ? "显示右栏" : "收起右栏", systemImage: "sidebar.right") { place.columnHidden.toggle() }
                        .buttonStyle(RoundButton()).floating().padding(.leading, 8)
                }
            }
            .padding(.horizontal, 18).padding(.top, 6)
            // The shared SparkShell above this page already owns the fixed tab strip.
        }
        .frame(maxWidth: .infinity)
        // Clear over the colour. Once the list moves under the row, what stands behind the page at this height.
        .background {
            if isScrolled, isWash {
                GeometryReader { row in
                    let top = row.frame(in: .global).minY
                    LinearGradient(colors: [BlueWash.colour(at: top), BlueWash.colour(at: top + row.size.height)], startPoint: .top, endPoint: .bottom)
                }
            } else if isScrolled {
                Color.tone(.paper)
                    .overlay(alignment: .bottom) { PaperFade(edge: .top).frame(height: 12).offset(y: 12) }
                    .ignoresSafeArea(edges: .top)
            }
        }
    }
}

/// How the top of a main page of the phone looks. One place to change it for all of them.
private struct PageTop<Buttons: View>: View {
    let title: String
    let isScrolled: Bool
    @ViewBuilder let buttons: Buttons
    @Environment(\.hasRail) private var hasRail
    /// Where this row stands on the screen: under the status bar, which ends at different heights.
    @State private var top = BlueTopMeasure.titleTop

    var body: some View {
        HStack(spacing: 12) {
            Text(title).lettered(.page).foregroundStyle(Color.tone(.ink)).lineLimit(1)
                .padding(.top, 7).accessibilityAddTraits(.isHeader)
                // The top takes its height from the page for as long as the page is open.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1).accessibilityShowsLargeContentViewer()
            Spacer(minLength: 0)
            HStack(spacing: 0) { buttons }.buttonStyle(RoundButton()).floating().fixedSize()
        }
        .padding(.horizontal, 21)
        .frame(minHeight: 51)
        // Where the other titles are, also under a status bar that ends sooner. The colour behind it grows along.
        .padding(.top, hasRail ? 0 : max(0, BlueTopMeasure.titleTop - top))
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top = $0 }
        .background(Color.tone(.paper).ignoresSafeArea())
        .overlay(alignment: .bottom) { PaperFade(edge: .top).frame(height: 12).offset(y: 12).opacity(isScrolled ? 1 : 0) }
    }
}

/// A section whose title goes away with its rows. The system would hold a header at the top, on glass that the rows shine through.
struct TitledSection<Rows: View, Title: View>: View {
    @ViewBuilder let rows: Rows
    @ViewBuilder let header: Title

    var body: some View {
        Section {
            header.selectionDisabled().listRowBackground(PageRowGround()).listRowSeparator(.hidden)
            rows
        }
    }
}

/// From the colour of the page to nothing, where words run under a bar.
struct PaperFade: View {
    /// Where the page is solid.
    let edge: VerticalEdge

    var body: some View {
        let paper = Color.tone(.paper)
        LinearGradient(colors: [paper, paper.opacity(0)], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// An icon in a bar that floats.
struct RoundButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly).font(.system(size: 20))
            .foregroundStyle(Color.tone(.ink))
            .frame(width: 44, height: 44).contentShape(.rect)
            .opacity(enabled ? (configuration.isPressed ? 0.5 : 1) : 0.4)
    }
}

/// The pages beside this one, in a row that slides under the back button. `手机版新界面.md` calls it 丙.
struct Siblings<Value: Hashable>: View {
    let pages: [(title: String, value: Value)]
    let current: Value
    let open: (Value) -> Void

    private var choices: some View {
        HStack(spacing: 2) {
            ForEach(pages, id: \.value) { page in
                let isCurrent = page.value == current
                Button { if !isCurrent { open(page.value) } } label: {
                    Text(page.title).font(.system(size: 15.5, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(Color.tone(isCurrent ? .accent : .muted))
                        .padding(.horizontal, 12).frame(height: 36)
                        .background(isCurrent ? Color.chosen : .clear, in: Capsule())
                        .frame(height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Text(page.title) }
                .id(page.value)
            }
        }
        .padding(.horizontal, 14)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            choices.fixedSize(horizontal: true, vertical: false)
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    choices
                }
                .scrollIndicators(.hidden)
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18)
                    }
                }
                .onAppear { scroll.scrollTo(current, anchor: .center) }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("同级页面")
    }
}

extension View {
    /// `tools` are for the bar of the system, which the wider windows keep.
    func mainPage(_ title: String, hasColumn: Bool = false, @ViewBuilder buttons: () -> some View = { EmptyView() }, @ToolbarContentBuilder tools: () -> some ToolbarContent) -> some View {
        modifier(MainPage(title: title, buttons: buttons, tools: tools, hasColumn: hasColumn))
    }

    /// A list as a page of its own, which decides about every distance itself.
    func pageList() -> some View {
        listStyle(.plain).listSectionSpacing(0).environment(\.defaultMinListHeaderHeight, 0).environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden).contentMargins(.top, 0, for: .scrollContent)
            // The keyboard has round corners, so the page colour reaches behind it.
            .background(PageGround())
            .modifier(NoIndicatorByTheRail())
    }

    /// A list that begins with a `BlueTop`, on a main page. `tools` are for the bar of the wider windows.
    func bluePage(_ title: String, hasColumn: Bool = false, @ViewBuilder buttons: () -> some View = { EmptyView() }, @ToolbarContentBuilder tools: () -> some ToolbarContent) -> some View {
        modifier(BluePage(title: title, buttons: buttons, tools: tools, hasColumn: hasColumn))
    }

    /// A page with no column beside it keeps to the middle of a wide window.
    func centred(widest: CGFloat = BlueTopMeasure.widest) -> some View {
        // Not the list's own margins, which a plain list does not take at the sides.
        frame(maxWidth: widest).frame(maxWidth: .infinity).background(Color.tone(.paper).ignoresSafeArea())
    }

    /// Room for the bar that floats over the end of the page.
    func aboveTabs() -> some View { modifier(AboveTabs()) }

    /// A list or a form that is reached from another page, with the tabs still there.
    func subPage() -> some View { solidTop().aboveTabs() }

    /// The bar of a page that is reached from another one. Nothing shines through it.
    func solidTop() -> some View { modifier(SolidTop()) }

    fileprivate func onScrolled(_ action: @escaping (Bool) -> Void) -> some View { modifier(Scrolled(action: action)) }
}

private struct AboveTabs: ViewModifier {
    @Environment(\.tabRoom) private var room
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: place.isPicking ? 0 : room).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

private struct SolidTop: ViewModifier {
    @Environment(\.isPhone) private var isPhone
    @Environment(Place.self) private var place
    /// Whether a page around this one has the button already. Some pages are given this top twice over.
    @Environment(\.hasSolidTop) private var isInside
    @Environment(\.hasColumnBeside) private var isBeside

    func body(content: Content) -> some View {
        let isPad = !isPhone && UIDevice.current.userInterfaceIdiom == .pad
        content.environment(\.hasSolidTop, true)
            // Beside the second column the page is nowhere near the rail, whose inset a pushed page would still take.
            .ignoresSafeArea(.container, edges: isBeside ? .trailing : [])
            .toolbarBackground(Color.tone(.paper), for: .navigationBar).toolbarBackground(isPhone || isPad ? .visible : .automatic, for: .navigationBar)
            // Beside the button back, as on the first pages.
            .toolbar { if isPad, !isInside { ToolbarItem(placement: .topBarLeading) { Button("侧栏", systemImage: "sidebar.left") { place.sidebar = true } } } }
    }
}

private struct Scrolled: ViewModifier {
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 4 } action: { action($1) }
        } else {
            content.onAppear { action(true) }
        }
    }
}

/// On an open Duo a list reaches under the rail at the edge, and its scroll indicator is drawn over the tools there.
struct NoIndicatorByTheRail: ViewModifier {
    @Environment(\.sparkForm) private var form

    func body(content: Content) -> some View {
        content.scrollIndicators(form == .duo ? .hidden : .automatic)
    }
}
