import SparkMobile
import SwiftUI

struct RootView: View {
    @Environment(\.verticalSizeClass) private var height
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var place = place
        Group {
            if let connection = session.connection {
                TabView(selection: $place.tab) {
                    LibraryView(connection: connection, list: connection.today, selection: $place.today)
                        .tabItem { Label("今天", image: "TabToday") }.tag(Place.Tab.today)
                    Group {
                        if connection.hasFilters {
                            ShelfView(connection: connection)
                        } else {
                            LibraryView(connection: connection, list: connection.shelf, selection: $place.shelf)
                        }
                    }
                    .tabItem { Label("书架", image: "TabShelf") }.tag(Place.Tab.shelf)
                    if connection.hasReviews || connection.hasFilters {
                        ReviewView(connection: connection)
                            .tabItem { Label("复盘", image: "TabReview") }.tag(Place.Tab.review)
                    }
                    MineView(connection: connection)
                        .tabItem { Label("我的", image: "TabMine") }.tag(Place.Tab.mine)
                }
                // Another account gets new screens, so nothing of the earlier one can stay on them.
                .id(connection.id)
            } else {
                WelcomeView()
            }
        }
        .background(Color.tone(.paper))
        .onGeometryChange(for: Bool.self) { $0.size.width <= Place.singleColumn } action: { place.narrow = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.width >= Place.threeColumns } action: { place.wide = $0 }
        // On a tall screen with the controls beside the text, their room counts too: the text is as wide as it is beside the list.
        // A phone on its side is too low for two texts.
        .onGeometryChange(for: Bool.self) { [height] view in
            view.size.width + (height == .regular ? view.safeAreaInsets.leading + view.safeAreaInsets.trailing : 0) >= Place.notesColumn
        } action: { place.roomy = $0 }
        .onFold { place.fold = $0 }
        .onChange(of: phase) {
            // Access may have ended while the app was away.
            if phase == .active { Task { await session.recheck() } }
        }
        .onChange(of: session.connection?.id) { place.reset() }
        .sheet(isPresented: Binding(get: { session.pairing != nil }, set: { if !$0 { session.cancelPairing() } })) {
            PairingView().environment(session)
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
                Text("在手机上接着读").font(.pageTitle).accessibilityAddTraits(.isHeader)
                Text("连接你的 Spark Team 或 Spark Cloud，搜索并阅读里面的文章和节目。除了你确认提交的内容和任务操作，不会改动那里的资料。")
                    .foregroundStyle(Color.tone(.muted))
                if let notice = session.notice { Note(text: notice) }
                if session.restoring {
                    HStack(spacing: 10) { ProgressView(); Text("正在连接上次的服务…") }.foregroundStyle(Color.tone(.muted))
                } else if let problem = session.restoreProblem {
                    Note(text: problem, action: ("重新连接", session.restore))
                    Button("放弃这个连接", role: .destructive) { Task { await session.disconnect() } }.buttonStyle(RoomyButton())
                }
                Button("扫码连接") { adding = true }.buttonStyle(PrimaryButton())
                if !inbox.items.isEmpty {
                    Button("查看这台设备上的待提交内容") { showingInbox = true }.buttonStyle(RoomyButton())
                }
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "在 Mac 版打开「成员与设备」，或在网页版打开「我的」里的「配对移动设备」，生成配对码。")
                    step(2, "用这里的「扫码连接」或系统相机扫描二维码。")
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
            .environment(inbox)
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
