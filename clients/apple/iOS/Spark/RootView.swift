import SparkMobile
import SparkCore
import SwiftUI

struct RootView: View {
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.horizontalSizeClass) private var width
    @State private var windowWidth = 0.0
    @State private var hasHomeLine = true
    @State private var atSide = false
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(Inbox.self) private var inbox
    @Environment(\.scenePhase) private var phase

    private struct Collecting: Equatable {
        let library: Bool
        let service: Connection.ID?
        let waiting: Int
    }

    private var tabs: [Place.Tab] {
        let reviews = session.current.map { $0.hasReviews || $0.hasFilters } ?? false
        return [.today, .shelf] + (reviews ? [.review] : []) + [.mine]
    }

    var body: some View {
        @Bindable var place = place
        let isPhone = width == .compact
        // Then the system's tabs stand in the bar at the side, and the bar that floats over the end of a page is not shown.
        let hasRail = isPhone && atSide
        Group {
            if let connection = session.current {
                TabView(selection: $place.tab) {
                    LibraryView(connection: connection, list: connection.today, selection: $place.today)
                        .tab(.today, chosen: place.tab)
                    Group {
                        if connection.hasFilters {
                            ShelfView(connection: connection)
                        } else {
                            LibraryView(connection: connection, list: connection.shelf, selection: $place.shelf)
                        }
                    }
                    .tab(.shelf, chosen: place.tab)
                    if connection.hasReviews || connection.hasFilters {
                        ReviewView(connection: connection)
                            .tab(.review, chosen: place.tab)
                    }
                    MineView(connection: connection)
                        .tab(.mine, chosen: place.tab)
                }
                // Another account gets new screens, so nothing of the earlier one can stay on them.
                .id(connection.id)
                .overlay(alignment: .bottom) {
                    if isPhone, !hasRail, !place.isFull {
                        TabStrip(tabs: tabs, hasHomeLine: hasHomeLine)
                            .transition(.opacity)
                            // The keyboard covers the bar instead of lifting it.
                            .frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea(.keyboard, edges: .bottom)
                    }
                }
                .overlay { if place.sidebar, !isPhone { Sidebar(connection: connection).transition(.move(edge: .leading).combined(with: .opacity)) } }
                .animation(.easeOut(duration: 0.18), value: place.isFull)
                .animation(.easeOut(duration: 0.18), value: place.sidebar)
            } else {
                WelcomeView()
            }
        }
        .modifier(CaptureOnly(account: session.current.map { "\($0.id)" }))
        .undoes()
        .fullScreenCover(item: $place.finding) { finding in
            if let connection = session.current { SearchView(connection: connection, scope: finding.part).environment(\.isPhone, isPhone).environment(\.tabRoom, 0) }
        }
        .environment(\.isPhone, isPhone)
        .environment(\.hasRail, hasRail)
        .environment(\.tabs, tabs)
        .environment(\.tabRoom, isPhone && !hasRail ? TabStrip.room(hasHomeLine: hasHomeLine) : 0)
        .background(Color.tone(.paper))
        .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom > 0 } action: { hasHomeLine = $0 }
        // A phone on its side has room beside the text too, and is low.
        .onGeometryChange(for: Bool.self) { [height] view in height == .regular && view.safeAreaInsets.trailing >= 60 } action: { atSide = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.width <= Place.singleColumn } action: { place.narrow = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.width >= Place.threeColumns } action: { place.wide = $0 }
        // On a tall screen with the controls beside the text, their room counts too: the text is as wide as it is beside the list.
        // A phone on its side is too low for two texts.
        .onGeometryChange(for: Bool.self) { [height] view in
            view.size.width + (height == .regular ? view.safeAreaInsets.leading + view.safeAreaInsets.trailing : 0) >= Place.notesColumn
        } action: { place.roomy = $0 }
        // With the insets, so that the keyboard does not make a tall window a wide one.
        .onGeometryChange(for: Bool.self) { [height] view in
            let width = view.size.width + view.safeAreaInsets.leading + view.safeAreaInsets.trailing
            // A phone on its side is wide enough and too low.
            return height == .regular && width >= Place.columnWindow && width > view.size.height + view.safeAreaInsets.top + view.safeAreaInsets.bottom
        } action: { place.column = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width + $0.safeAreaInsets.leading + $0.safeAreaInsets.trailing } action: { windowWidth = $0 }
        .task(id: windowWidth) {
            // A window that is being dragged has many widths. The pages are laid out again for the one it comes to rest at.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, windowWidth != place.settledWidth else { return }
            if place.settledWidth > 0 { place.relaid += 1 }
            place.settledWidth = windowWidth
        }
        .onFold { place.fold = $0 }
        .onChange(of: phase) {
            // Access may have ended while the app was away.
            if phase == .active {
                Task {
                    await session.recheck()
                    await session.local?.refreshGuests(always: false)
                    // What is due changes over night and on other devices.
                    await session.connection?.research?.load()
                }
            }
        }
        .onChange(of: session.current?.id) { place.reset() }
        .onChange(of: session.connection?.id) { old, _ in if old != nil { place.leaveService() } }
        .task(id: Collecting(library: session.showsLocal, service: session.connection?.id, waiting: inbox.waiting)) { await session.collectAll(from: inbox) }
        .task(id: session.connection?.research == nil ? nil : session.connection?.id) { await session.connection?.research?.load() }
        // After the reset above, which a new connection brings.
        .task(id: session.destination) {
            guard let destination = session.destination else { return }
            place.go(to: destination)
            session.finishHandoff()
        }
        .alert("没有完成", isPresented: Binding(get: { session.unfinished != nil }, set: { if !$0 { session.unfinished = nil } })) {} message: { Text(simplified: session.unfinished ?? "") }
        .alert("没有接过来", isPresented: Binding(get: { session.handoffProblem != nil }, set: { if !$0 { session.finishHandoff() } })) {
            Button("好") {}
        } message: { Text(session.handoffProblem ?? "") }
        .sheet(isPresented: Binding(get: { session.pairing != nil }, set: { if !$0 { session.cancelPairing() } })) {
            PairingView().environment(session)
        }
    }
}

/// Forgets a service that cannot be reached right now, and with it what was not saved there.
struct GiveUpButton: View {
    @Environment(MobileSession.self) private var session
    @State private var asking = false

    var body: some View {
        Button("放弃这个连接", role: .destructive) { asking = true }
            .confirmationDialog("放弃这个连接？", isPresented: $asking, titleVisibility: .visible) {
                Button("放弃连接", role: .destructive) { Task { await session.disconnect() } }
            } message: {
                Text("以后要重新配对，服务上的资料不受影响。" + (session.unsaved > 0 ? "这台设备上有 \(session.unsaved) 篇没保存的修改，会一起删掉。" : ""))
            }
    }
}

struct WelcomeView: View {
    @Environment(MobileSession.self) private var session
    @Environment(Inbox.self) private var inbox
    @State private var adding = false
    @State private var showingInbox = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 9) {
                    Image(.sparkMark).resizable().frame(width: 26, height: 26).foregroundStyle(Color.tone(.signal))
                    Text("Spark").font(.custom("Georgia-Bold", size: 23, relativeTo: .title2))
                }
                .accessibilityElement(children: .combine)
                Text("收集、阅读和做笔记").font(.pageTitle).accessibilityAddTraits(.isHeader)
                Text("可以直接用，网页、文件和笔记都存在这台设备上，不需要电脑和账号。也可以连接你的 Spark Team 或 Spark Cloud，阅读里面的文章和节目，在你的设备之间同步划线和进度。")
                    .foregroundStyle(Color.tone(.muted))
                if let notice = session.notice { Note(text: notice, action: ("知道了", session.clearNotice)) }
                if session.restoring {
                    HStack(spacing: 10) { ProgressView(); Text("正在连接上次的服务…") }.foregroundStyle(Color.tone(.muted))
                } else if let problem = session.restoreProblem {
                    Note(text: problem, action: ("重新连接", session.restore))
                    GiveUpButton().buttonStyle(RoomyButton())
                } else if session.isExpired {
                    GiveUpButton().buttonStyle(RoomyButton())
                }
                if session.hasLibrary { Button("直接使用", action: session.showLibrary).buttonStyle(PrimaryButton()) }
                Button("扫码连接 Team 或 Cloud") { adding = true }.buttonStyle(RoomyButton())
                if !inbox.items.isEmpty {
                    Button("查看这台设备上的待提交内容") { showingInbox = true }.buttonStyle(RoomyButton())
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("怎么连接").fontWeight(.semibold)
                    step(1, "在 Mac 版打开「成员与设备」，或在网页版打开「我的」里的「配对移动设备」，生成配对码。")
                    step(2, "用这里的「扫码连接 Team 或 Cloud」或系统相机扫描二维码。")
                    step(3, "核对两边显示的数字，在电脑上点「允许」。")
                }
                .foregroundStyle(Color.tone(.muted))
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 21).padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Color.tone(.ink))
        .background(Color.tone(.paper))
        .sheet(isPresented: $adding) { AddServiceView().environment(session) }
        .sheet(isPresented: $showingInbox) {
            NavigationStack {
                InboxView(connection: nil).toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showingInbox = false } } }
            }
            .environment(inbox).environment(session)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").monospacedDigit().fontWeight(.semibold)
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }
}

// CAPTURE-ONLY, never committed.
private struct CaptureOnly: ViewModifier {
    let account: String?
    @Environment(Place.self) private var place
    func body(content: Content) -> some View {
        content.task(id: account) {
            guard let show = ProcessInfo.processInfo.environment["SPARK_SHOW"] else { return }
            try? await Task.sleep(for: .seconds(1.5))
            switch show {
            case "today": place.tab = .today
            case "shelf": place.tab = .shelf
            case "review": place.tab = .review
            case "mine": place.tab = .mine
            case "topics": place.tab = .shelf; place.topics = true
            case "cloud": place.tab = .shelf; place.base = ShelfFilter(list: .cloud)
            case "notes": place.tab = .review; place.review = .notes
            case "reports": place.tab = .review; place.review = .reports
            default: break
            }
        }
    }
}
