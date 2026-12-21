#if SPARK_WINDOW_AUDIT
import AppKit
import SwiftUI

/// Compiled only by tools/audit-mac-windows.py. Never restore a saved library.
struct WindowAudit: View {
    @Environment(ReaderPreferences.self) private var prefs
    @State private var workspace: Workspace?
    @State private var route = ManagementRoute.jobs

    var body: some View {
        Group {
            if let workspace {
                WorkspaceView(workspace: workspace, initialManagement: route).id(route)
            } else {
                ProgressView()
            }
        }
        .task {
            do { try await run() }
            catch {
                FileHandle.standardError.write(Data("Window audit failed: \(error)\n".utf8))
                exit(1)
            }
        }
    }

    @MainActor private func visibleButton(_ id: String, in view: NSView) -> Bool {
        guard !view.isHidden, !view.visibleRect.isEmpty else { return false }
        if let button = view as? ProfileRowButton.RowButton,
           button.accessibilityIdentifier() == id,
           button.visibleRect.width >= 10 && button.visibleRect.height >= 10 { return true }
        return view.subviews.contains { visibleButton(id, in: $0) }
    }

    @MainActor private func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["HOME"], home == env["CFFIXED_USER_HOME"],
              home.range(of: #"^/private/tmp/spark-window-[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
              env["SPARK_NO_BROWSER"] == "1" else { throw CocoaError(.fileReadNoPermission) }
        let root = URL(fileURLWithPath: home, isDirectory: true)
        let folder = root.appendingPathComponent("test_valut")
        for directory in [root, folder] {
            var info = stat()
            guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
                throw CocoaError(.fileReadInvalidFileName)
            }
        }
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(folder)))
        guard !library.articles.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let model = Workspace(local: library)
        let api = try ServiceConnection(address: "https://studio.fixture.invalid", token: String(repeating: "fixture_", count: 4)) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let team = ServiceLink(api: api, info: .init(version: 1, workspace: "Studio", service: "team",
            member: "样本成员", role: "owner", paired: false, episode: false, remaining: 0))
        model.services = [team]
        model.go(.profile)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
              let view = window.contentView else { throw CocoaError(.fileNoSuchFile) }
        window.appearance = NSAppearance(named: .aqua)
        workspace = model
        for palette in AppPalette.allCases {
            prefs.palette = palette
            for width in [1260, 900] {
                window.setContentSize(NSSize(width: width, height: 820))
                let scenes: [(String, ManagementRoute, String)] = [
                    ("team", .team(team.id), "profile.team.shelf"),
                    ("jobs", .jobs, "management.jobs.new"),
                    ("sync", .sync, "management.sync.storage"),
                    ("public", .subscriptions, "public.open.suggest"),
                    ("square", .square, "public.open.recommendation")
                ]
                for (name, next, marker) in scenes {
                    model.go(next.isPublic ? .library : .profile)
                    route = next
                    try await Task.sleep(for: .milliseconds(550))
                    view.layoutSubtreeIfNeeded()
                    window.displayIfNeeded()
                    guard visibleButton(marker, in: view), prefs.palette == palette,
                          visibleButton(next.isPublic ? "public.close" : "profile.back", in: view) else {
                        print("找不到页面控件", marker, palette.rawValue, width)
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    guard window.isVisible, window.windowNumber > 0, view.bounds.width == CGFloat(width),
                          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    guard let data = bitmap.representation(using: .png, properties: [:]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let file = "\(palette.rawValue)-\(name)-\(width).png"
                    try data.write(to: root.appendingPathComponent(file), options: .withoutOverwriting)
                    print("pid=\(getpid()) window=\(window.windowNumber) size=\(view.bounds.size) articles=\(library.articles.count) \(file)")
                }
            }
        }
        exit(0)
    }
}
#endif
