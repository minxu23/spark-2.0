import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@Suite(.serialized)
@MainActor struct ProfileMatrixTests {
    enum Scene: String, CaseIterable, Sendable {
        case mine, appearance, sources, solo, team, desk, account, closing, login, localOnly
    }

    @Test func profileUsesOnlyCurrentLibraryAndConnectionRecords() throws {
        let sample = Workspace(quietDay: false, defaults: nil)
        #expect(ProfileSources(sample).toolbarLabel == "示例资料")
        #expect(ProfileSources(sample).connections.isEmpty)

        let local = try fixture()
        let workspace = Workspace(local: local, defaults: nil)
        #expect(ProfileSources(workspace).toolbarLabel == "仅本机")
        #expect(ProfileSources(workspace).localSummary == "本机 · 3 篇资料")
        #expect(ProfileDestination.recent.connectionID == nil)
        #expect(ProfilePanel.teamConnection.connectionMethod == "设备配对码")
        let team = try link("solo", service: "team", role: "owner")
        let cloud = try link("cloud", service: "cloud", role: "member", paired: true)
        workspace.services = [team, cloud]
        #expect(ProfileSources(workspace).toolbarLabel == "3 个位置")
        #expect(ProfileDestination.overview(team) == .team(team.id))
        #expect(ProfileDestination.overview(cloud) == .cloudDesk(cloud.id))
        #expect(ProfileIdentity(link: team).canManageDevices)
        #expect(!ProfileIdentity(link: cloud).canManageDevices)
        #expect(ProfileIdentity(link: cloud).identity == "成员 · 配对设备")
        ProfileIdentity(link: cloud).disconnect(from: workspace)
        #expect(workspace.services.map(\.id) == [team.id])
        #expect(workspace.local?.generation == local.generation)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil),
          arguments: Scene.allCases)
    func profileScenes(_ scene: Scene) async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let folder = try outputFolder(scene.rawValue)
        let library = try fixture()
        let sizes = [CGSize(width: 1024, height: 768), CGSize(width: 1260, height: 820), CGSize(width: 1440, height: 900)]
        for size in sizes {
            for green in [false, true] {
                for dark in [false, true] {
                    let workspace = Workspace(local: library, defaults: nil)
                    let team = try link("team", service: "team", role: scene == .solo ? "owner" : "member")
                    let cloud = try link("cloud", service: "cloud", role: "owner")
                    switch scene {
                    case .localOnly, .login:
                        break
                    case .solo:
                        workspace.services = [team]
                    default:
                        workspace.services = [team, cloud]
                    }
                    switch scene {
                    case .localOnly: workspace.go(.library)
                    default: workspace.go(.profile)
                    }
                    let window = try host(workspace, size: size, green: green, dark: dark)
                    defer { window.close() }
                    try await settle(window)
                    var sheet: NSWindow?
                    switch scene {
                    case .mine:
                        _ = try await node("profile.title", in: window)
                    case .appearance:
                        workspace.profileTab = .preferences
                        try await press("profile.appearance", in: window)
                        let appearance = try await attached(to: window)
                        _ = try await node("profile.appearance.title", in: appearance)
                        sheet = appearance
                    case .sources, .login:
                        try await press("profile.sync", in: window)
                        try await press("management.sync.storage", in: window)
                        let sources = try await attached(to: window)
                        _ = try await node("profile.sources.title", in: sources)
                        if scene == .login {
                            try await press("profile.sources.manage", in: sources)
                            try await waitUntil("资料来源面板应关闭") { attachedSheet(to: window) !== sources }
                            let connection = try await attached(to: window)
                            _ = try await node("资料与服务", in: connection)
                            sheet = connection
                        } else { sheet = sources }
                    case .solo, .team:
                        try await press("profile.service.team", in: window)
                        _ = try await node("profile.team.shelf", in: window)
                    case .desk, .account, .closing:
                        try await press("profile.service.cloud", in: window)
                        if scene != .desk { try await press("profile.detail.account", in: window) }
                        _ = try await node("profile.detail.title", in: window)
                        if scene == .closing {
                            try await press("profile.closing", in: window)
                            let closing = try await attached(to: window)
                            _ = try await node("profile.closing.title", in: closing)
                            try await requireText("生产账号注销暂未开放", identifiedBy: "profile.closing.status", in: closing)
                            _ = try await node("profile.closing.exportScope", in: closing)
                            sheet = closing
                        }
                    case .localOnly:
                        #expect(ProfileSources(workspace).toolbarLabel == "仅本机")
                        _ = try await node("library.search", in: window)
                    }
                    if let sheet { try await settle(sheet) }
                    let palette = (green ? "绿" : "蓝") + (dark ? "深" : "浅")
                    let name = "\(scene.rawValue)-\(Int(size.width))×\(Int(size.height))-\(palette)"
                    try snapshot(window, sheet: sheet, to: folder.appendingPathComponent(name + ".png"))
                    if scene == .closing, let sheet {
                        try await press("profile.closing.return", in: sheet)
                        try await waitUntil("返回账号管理后须关闭注销须知") { attachedSheet(to: window) == nil }
                        _ = try await node("profile.detail.title", in: window)
                        #expect(workspace.services.map(\.id) == [team.id, cloud.id])
                    } else if let sheet {
                        window.endSheet(sheet)
                    }
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil))
    func accountCancelAndDisconnectAndNarrowAppearance() async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let workspace = Workspace(local: try fixture(), defaults: nil)
        let cloud = try link("cloud", service: "cloud", role: "owner")
        workspace.services = [cloud]
        workspace.go(.profile)
        let prefs = ReaderPreferences(defaults: nil)
        let window = try host(workspace, size: CGSize(width: 680, height: 520), green: false, dark: true, preferences: prefs)
        defer { window.close() }
        try await settle(window)
        workspace.profileTab = .preferences
        try await press("profile.appearance", in: window)
        let appearance = try await attached(to: window)
        try await press("profile.appearance.green", in: appearance)
        #expect(prefs.green)
        try await press("profile.panel.close", in: appearance)
        try await waitUntil("阅读与外观面板应关闭") { attachedSheet(to: window) == nil }

        workspace.profileTab = .library
        try await press("profile.service.cloud", in: window)
        try await press("profile.detail.account", in: window)
        try await press("profile.connection.check", in: window)
        try await requireText("当前无法连接，可重试", identifiedBy: "profile.connection.status", in: window)
        try await press("profile.signOut", in: window)
        let alert = try await attached(to: window)
        try await press("profile.signOut.cancel", in: alert)
        try await waitUntil("取消退出后确认框应关闭") { attachedSheet(to: window) == nil }
        #expect(workspace.services.map(\.id) == [cloud.id])

        try await press("profile.signOut", in: window)
        let confirmation = try await attached(to: window)
        try await press("profile.signOut.confirm", in: confirmation)
        try await waitUntil { workspace.services.isEmpty }
        #expect(workspace.isLocal && workspace.route.space == .profile)

        workspace.go(.library)
        try await settle(window)
        try #require(try performShortcut("j", code: 38, in: window), "书架的 ⌘J 应进入复盘")
        try await waitUntil("书架的 ⌘J 应进入复盘") { workspace.route.space == .review }
        try await settle(window)
        #expect(try !performShortcut("j", code: 38, in: window), "复盘无正文时不重复安装 ⌘J")

        workspace.go(.library)
        let article = try #require(workspace.articles.first)
        workspace.open(article)
        try await settle(window)
        try #require(try performShortcut("j", code: 38, in: window), "正文的 ⌘J 应打开阅读助手")
        try await waitUntil("正文的 ⌘J 应打开当前文章助手") {
            workspace.route.inspector == .assistant && workspace.selected?.id == article.id
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil))
    func settingsAndPublicSubscriptionsOpenFromProfile() async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let workspace = Workspace(local: try fixture(), defaults: nil)
        workspace.go(.profile)
        workspace.profileTab = .preferences
        let window = try host(workspace, size: CGSize(width: 1260, height: 820), green: false, dark: false)
        defer { window.close() }
        for (entry, title, close) in [
            ("privacy.open", "privacy.title", "privacy.close"),
            ("profile.models", "profile.models.title", "profile.panel.close"),
        ] {
            try await press(entry, in: window)
            let sheet = try await attached(to: window)
            _ = try await node(title, in: sheet)
            try await press(close, in: sheet)
            try await waitUntil { window.attachedSheet == nil }
        }
        workspace.profileTab = .subscriptions
        try await press("profile.publicSubscriptions", in: window)
        _ = try await node("public.close", in: window)
        try await requireText("返回我的", identifiedBy: "public.close", in: window)
        try #require(attachedSheet(to: window) == nil, "公共订阅应显示在主窗口")
        try await press("public.close", in: window)
        _ = try await node("profile.title", in: window)
        _ = try await node("profile.publicSubscriptions", in: window)
        try #require(attachedSheet(to: window) == nil)
        #expect(workspace.route.space == .profile)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil))
    func managementNavigation() async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let workspace = Workspace(local: try fixture())
        workspace.services = [try link("team", service: "team", role: "owner")]
        workspace.go(.profile)
        let window = try host(workspace, size: CGSize(width: 1260, height: 820), green: false, dark: false)
        defer { window.close() }
        for (tab, entry, destination) in [(ProfileTab.tasks, "profile.jobs", "management.jobs.new"),
                                          (.library, "profile.sync", "management.sync.storage"),
                                          (.library, "profile.service.team", "profile.team.jobs")] {
            workspace.profileTab = tab
            try await press(entry, in: window)
            _ = try await node(destination, in: window)
            try #require(attachedSheet(to: window) == nil)
            try await press("profile.back", in: window)
            _ = try await node("profile.title", in: window)
        }
        try await press("profile.sync", in: window)
        try await press("management.sync.storage", in: window)
        let sources = try await attached(to: window)
        try await press("profile.sources.team", in: sources)
        try await waitUntil { attachedSheet(to: window) == nil }
        try await press("profile.team.sync", in: window)
        try await press("management.sync.publicServer", in: window)
        try await press("public.identity.sync", in: window)
        try await press("management.sync.jobs", in: window)
        _ = try await node("management.jobs.new", in: window)
        try #require(attachedSheet(to: window) == nil)
        try await requireText("返回连接与同步", identifiedBy: "profile.back", in: window)
        try await press("profile.back", in: window)
        _ = try await node("management.sync.storage", in: window)
        workspace.go(.library)
        for name in ["公共订阅", "广场"] {
            try await press("shelf.discover." + name, in: window)
            try await requireText("返回书架", identifiedBy: "public.close", in: window)
            try await press("public.close", in: window)
            _ = try await node("library.search", in: window)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil),
          arguments: AppPalette.allCases.map(\.rawValue))
    func narrowProfileSecondaryEntries(palette: String) async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let workspace = Workspace(local: try fixture(), defaults: nil)
        workspace.jobs?.log = ["合成本机任务已完成"]
        workspace.go(.profile)
        let prefs = ReaderPreferences(defaults: nil)
        let window = try host(workspace, size: CGSize(width: 680, height: 520),
                              green: false, dark: false, preferences: prefs)
        defer { window.close() }
        prefs.palette = try #require(AppPalette(rawValue: palette))
        workspace.profileTab = .tasks
        try await press("profile.recent", in: window)
        try await requireText("最近操作", identifiedBy: "profile.detail.title", in: window)
        try await settle(window)
        let folder = try outputFolder("recent-" + palette)
        try snapshot(window, sheet: nil, to: folder.appendingPathComponent("recent.png"))
        try #require(workspace.jobs?.log.first == "合成本机任务已完成")
        try await requireText("合成本机任务已完成", identifiedBy: "profile.record.0", in: window)
        try #require(try performShortcut("[", code: 33, in: window))
        _ = try await node("profile.title", in: window)

        workspace.profileTab = .account
        try await press("profile.gettingStarted", in: window)
        try await requireText("首次使用", identifiedBy: "profile.detail.title", in: window)
        _ = try await node("profile.start.library", in: window)
        try await press("profile.back", in: window)

        workspace.profileTab = .library
        try await press("profile.team.connect", in: window)
        let connection = try await attached(to: window)
        _ = try await node("资料与服务", in: connection)
        window.endSheet(connection)
        try await waitUntil { attachedSheet(to: window) == nil }

        try await press("profile.local", in: window)
        _ = try await node("profile.local.backup", in: window)
        try await press("profile.local.backup", in: window)
        try await requireText("备份、恢复与导出", identifiedBy: "profile.detail.title", in: window)
        try await press("profile.back", in: window)
        try await requireText("本机资料", identifiedBy: "profile.detail.title", in: window)
    }

    private func fixture() throws -> LocalLibrary {
        let root = try WorkflowTests().root()
        let articles = ["剪藏", "随手记", "简报"].map { kind in
            Article(id: "local:" + kind, kind: kind, source: "合成资料", title: "合成" + kind,
                    summary: "隔离验收资料", sections: ["示例正文"])
        }
        return LocalLibrary(location: try LibraryLocation(root), articles: articles, skipped: 0)
    }

    private func link(_ id: String, service: String, role: String, paired: Bool = false) throws -> ServiceLink {
        let fixtureToken = String(repeating: "fixture_", count: 4)
        let api = try ServiceConnection(address: "https://\(id).fixture.invalid", token: fixtureToken) { _ in
            throw URLError(.notConnectedToInternet)
        }
        return ServiceLink(api: api, info: .init(version: 1, workspace: id, service: service, member: "合成成员",
            role: role, paired: paired, episode: false, remaining: 0))
    }

    private func outputFolder(_ name: String) throws -> URL {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"])
        try #require(path.hasPrefix("/"))
        let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let temporaryRoots = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp"), URL(fileURLWithPath: "/var/tmp")]
        try #require(temporaryRoots.contains {
            root.pathComponents.starts(with: $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
        })
        let folder = root.appendingPathComponent("我的矩阵-\(name)-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func host(_ workspace: Workspace, size: CGSize, green: Bool, dark: Bool,
                      preferences: ReaderPreferences? = nil) throws -> NSWindow {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkProfileMatrix-\(UUID())")))
        let prefs = preferences ?? ReaderPreferences(defaults: nil)
        prefs.green = green
        let root = WorkspaceView(workspace: workspace)
            .environment(prefs).defaultAppStorage(defaults)
            .environment(\.colorScheme, dark ? .dark : .light)
            .transformEnvironment(\.accessibilityEnabled) { $0 = true }
            .frame(width: size.width, height: size.height)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: root)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func performShortcut(_ key: String, code: UInt16, in window: NSWindow) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        return window.performKeyEquivalent(with: event)
    }

    private func requireText(_ text: String, identifiedBy identifier: String, in window: NSWindow) async throws {
        for _ in 0..<20 {
            let element = try await node(identifier, in: window)
            if accessibilityText("accessibilityLabel", from: element) == text
                || accessibilityText("accessibilityValue", from: element) == text { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("找不到状态文字 \(text)")
    }

    private func accessibilityText(_ name: String, from node: AnyObject) -> String? {
        // SwiftUI may return attributed text even when AppKit declares a string.
        let selector = NSSelectorFromString(name)
        guard let object = node as? NSObject, object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
        if let richText = value as? NSAttributedString { return richText.string }
        return (value as? NSString).map { $0 as String }
    }

    private func press(_ identifier: String, in window: NSWindow) async throws {
        let control = try await node(identifier, in: window)
        try #require(control.accessibilityPerformPress?() == true, "无法操作 \(identifier)")
    }

    private func node(_ identifier: String, in window: NSWindow) async throws -> AnyObject {
        var found: AnyObject?
        try await waitUntil("找不到控件 \(identifier)") {
            window.contentView?.layoutSubtreeIfNeeded()
            var visited = Set<ObjectIdentifier>()
            @MainActor func find(_ view: AnyObject) -> AnyObject? {
                guard visited.insert(ObjectIdentifier(view)).inserted else { return nil }
                for name in ["accessibilityIdentifier", "accessibilityTitle", "accessibilityLabel"] {
                    if accessibilityText(name, from: view) == identifier { return view }
                }
                var children = (view.accessibilityChildren?() ?? []).map { $0 as AnyObject }
                if let view = view as? NSView { children += view.subviews }
                if view.accessibilityRole?() == .scrollArea, let object = view as? NSObject {
                    for name in ["accessibilityContents", "accessibilityVisibleChildren"] {
                        let selector = NSSelectorFromString(name)
                        if object.responds(to: selector),
                           let contents = object.perform(selector)?.takeUnretainedValue() as? [AnyObject] {
                            children += contents
                        }
                    }
                }
                for child in children {
                    if let match = find(child) { return match }
                }
                return nil
            }
            found = find(window) ?? window.contentView.flatMap { find($0) }
            return found != nil
        }
        return try #require(found, "找不到 \(identifier)")
    }

    private func attached(to window: NSWindow) async throws -> NSWindow {
        try await waitUntil("窗口未打开附属面板") { attachedSheet(to: window) != nil }
        return try #require(attachedSheet(to: window))
    }

    private func attachedSheet(to window: NSWindow) -> NSWindow? {
        window.attachedSheet ?? NSApp.windows.first { $0.sheetParent === window && $0.isVisible }
    }

    private func waitUntil(_ message: String = "等待窗口状态变化超时", _ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<30 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(predicate(), Comment(rawValue: message))
    }

    private func settle(_ window: NSWindow) async throws {
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(230))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func snapshot(_ window: NSWindow, sheet: NSWindow?, to url: URL) throws {
        func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }
        let host = try #require(window.contentView)
        let background = try bitmap(host)
        let result: NSBitmapImageRep
        if let sheet {
            let modal = try #require(sheet.contentView)
            let foreground = try bitmap(modal)
            let origin = window.convertToScreen(host.convert(host.bounds, to: nil)).origin
            let frame = sheet.convertToScreen(modal.convert(modal.bounds, to: nil)).offsetBy(dx: -origin.x, dy: -origin.y)
            #expect(host.bounds.insetBy(dx: -1, dy: -1).contains(frame))
            let image = NSImage(size: host.bounds.size, flipped: false) { bounds in
                _ = background.draw(in: bounds)
                _ = foreground.draw(in: frame)
                return true
            }
            let tiff = try #require(image.tiffRepresentation)
            result = try #require(NSBitmapImageRep(data: tiff))
        } else {
            result = background
        }
        try #require(result.representation(using: .png, properties: [:])).write(to: url)
    }
}
