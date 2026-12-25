import AppKit
import ServiceManagement
import SwiftUI
import Testing
@testable import SparkMac

@MainActor
struct PrivacySectionTests {
    @Test func backgroundStatusBelongsToTheCurrentLibrary() throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let other = try LibraryLocation(WorkflowTests().root())
        let encoder = JSONEncoder()
        let grant = try encoder.encode(BackgroundRefresh.Authorization(location: location, generation: UUID()))
        let legacyGrant = try encoder.encode(location)
        let invalid = try encoder.encode(BackgroundRefresh.Authorization(location: location, generation: nil))
        var registrationReads = 0
        func registration() -> SMAppService.Status {
            registrationReads += 1
            return .enabled
        }

        #expect(PrivacyBackgroundStatus(location: other, grant: grant, registration: registration()) == .notGranted)
        #expect(PrivacyBackgroundStatus(location: location, grant: nil, registration: registration()) == .notGranted)
        #expect(PrivacyBackgroundStatus(location: location, grant: invalid, registration: registration()) == .notGranted)
        #expect(registrationReads == 0)
        #expect(PrivacyBackgroundStatus(location: location, grant: grant, registration: registration()) == .enabled)
        #expect(registrationReads == 1)
        #expect(PrivacyBackgroundStatus(location: location, grant: legacyGrant, registration: .requiresApproval) == .needsApproval)
        #expect(PrivacyBackgroundStatus(location: location, grant: grant, registration: .notRegistered) == .unavailable)
    }

    @Test func serviceScopeUsesReportedRoleAndCapabilities() {
        let team = access("team", role: "member", episode: true, remaining: 1)
        let cloud = access("cloud", role: "owner")
        let paired = access("team", role: "owner", paired: true, episode: true, remaining: 1)
        let guest = access("team", role: "guest", episode: true, remaining: 1)
        let unknown = access("cloud", role: "other", episode: true, remaining: 1)

        #expect(team.identity == "成员 · 主凭据")
        #expect(team.sharing?.contains("包括后续加入者") == true)
        #expect(team.management == "可管理本人配对设备。")
        #expect(team.episodes.contains("结果仅本人可见"))
        #expect(cloud.sharing == "本人远端资料仅可单独授权指定成员一小时。")
        #expect(cloud.management == "可管理成员和本人配对设备。")
        #expect(cloud.episodes == "当前连接无法提交远端节目任务。")
        #expect(paired.identity == "所有者 · 配对设备")
        #expect(paired.sharing?.contains("无法共享资料") == true)
        #expect(paired.management == nil)
        #expect(paired.episodes == team.episodes)
        #expect(guest.documents == "只读。仅可阅读指定给自己的共享资料。")
        #expect(guest.sharing == nil)
        #expect(guest.management == nil)
        #expect(guest.episodes == cloud.episodes)
        #expect(unknown.sharing == nil)
        #expect(unknown.episodes == "远端节目任务权限无法确认。")
    }

    @Test func remoteEpisodeSubmissionRequiresRemainingQuota() {
        let exhausted = access("team", role: "member", episode: true, remaining: 0)
        let pairedExhausted = access("cloud", role: "owner", paired: true, episode: true, remaining: 0)
        let available = access("team", role: "member", episode: true, remaining: 1)

        #expect(exhausted.episodes == "远端节目任务额度已用完，无法提交新任务。")
        #expect(pairedExhausted.episodes == exhausted.episodes)
        #expect(available.episodes == "可提交远端节目任务，剩余 1 次。结果仅本人可见，可手动收录到本机。")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil))
    func profileShowsPrivacyOnlyForALocalLibrary() async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        let folder = try WorkflowTests().root()
        let location = try LibraryLocation(folder)
        let local = LocalLibrary(location: location, articles: [], skipped: 0, prefix: "Spark/")
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPrivacyTests-\(UUID())")))
        _ = NSApplication.shared

        do {
            let sample = Workspace(quietDay: false, defaults: defaults)
            sample.go(.profile)
            sample.profileTab = .preferences
            let sampleWindow = host(sample, defaults: defaults, size: CGSize(width: 1260, height: 820), dark: false)
            defer { sampleWindow.close() }
            try await expectVisibleProfileTitle(in: sampleWindow)
            #expect(find("privacy.open", in: sampleWindow) == nil)
        }

        let workspace = Workspace(local: local, defaults: defaults)
        workspace.go(.profile)
        workspace.profileTab = .preferences
        let narrow = host(workspace, defaults: defaults, size: CGSize(width: 680, height: 520), dark: true)
        defer { narrow.close() }
        try await expectVisibleProfileTitle(in: narrow)
        let open = try await waitFor("privacy.open", in: narrow)
        try #require(open.accessibilityPerformPress?() == true)
        let privacy = try await waitFor("privacy.title", in: narrow)
        #expect(privacy.accessibilityLabel?() == "隐私与数据")
        let close = try await waitFor("privacy.close", in: narrow)
        try #require(close.accessibilityPerformPress?() == true)
        for _ in 0..<20 where sheet(for: narrow) != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(sheet(for: narrow) == nil)
        try await expectVisibleProfileTitle(in: narrow)
        _ = try await waitFor("privacy.open", in: narrow)
        #expect(workspace.route.space == .profile)
    }

    private func access(_ service: String, role: String, paired: Bool = false, episode: Bool = false,
                        remaining: Int = 0) -> PrivacyServiceAccess {
        PrivacyServiceAccess(info: .init(version: 1, workspace: "fixture", service: service, member: "fixture",
                                         role: role, paired: paired, episode: episode, remaining: remaining))
    }

    private func host(_ workspace: Workspace, defaults: UserDefaults, size: CGSize, dark: Bool) -> NSWindow {
        let frame = CGRect(origin: .zero, size: size)
        let view = WorkspaceView(workspace: workspace)
            .environment(ReaderPreferences(defaults: nil))
            .defaultAppStorage(defaults)
            .environment(\.colorScheme, dark ? .dark : .light)
            .transformEnvironment(\.accessibilityEnabled) { $0 = true }
            .frame(width: size.width, height: size.height)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func expectVisibleProfileTitle(in window: NSWindow) async throws {
        let title = try await waitFor("profile.title", in: window)
        #expect(title.accessibilityLabel?() == "我的")
        let frame = try #require(title.accessibilityFrame?())
        let content = try #require(window.contentView)
        let bounds = window.convertToScreen(content.convert(content.bounds, to: nil))
        #expect(!frame.isEmpty && bounds.insetBy(dx: -1, dy: -1).contains(frame))
    }

    private func waitFor(_ identifier: String, in window: NSWindow) async throws -> AnyObject {
        for _ in 0..<20 {
            window.displayIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            if let node = find(identifier, in: window) { return node }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(find(identifier, in: window), "找不到控件 \(identifier)")
    }

    private func sheet(for window: NSWindow) -> NSWindow? {
        window.attachedSheet ?? NSApp.windows.first { $0.isVisible && $0.sheetParent === window }
    }

    private func find(_ identifier: String, in window: NSWindow) -> AnyObject? {
        var visited = Set<ObjectIdentifier>()
        func walk(_ node: AnyObject) -> AnyObject? {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            if node.accessibilityIdentifier?() == identifier { return node }
            var children = (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            if node.accessibilityRole?() == .scrollArea, let object = node as? NSObject {
                for name in ["accessibilityVisibleChildren", "accessibilityContents"] {
                    let selector = NSSelectorFromString(name)
                    guard object.responds(to: selector),
                          let contents = object.perform(selector)?.takeUnretainedValue() as? [AnyObject] else { continue }
                    children.append(contentsOf: contents)
                }
            }
            if let view = node as? NSView { children.append(contentsOf: view.subviews) }
            if let window = node as? NSWindow, let content = window.contentView { children.append(content) }
            for child in children {
                if let match = walk(child) { return match }
            }
            return nil
        }
        if let sheet = sheet(for: window), let node = walk(sheet) { return node }
        return walk(window)
    }
}
