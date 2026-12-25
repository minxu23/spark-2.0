import Testing
import SwiftUI
import AppKit
@testable import SparkMac

@MainActor struct PaletteTests {
    @Test func migrateAndRestore() throws {
        let key = "spark.palette.tests." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: testSuite(key)))
        defer { store.removePersistentDomain(forName: testSuite(key)) }
        store.set(true, forKey: "demo.green")
        let prefs = ReaderPreferences(defaults: store)
        #expect(prefs.palette == .pine)
        #expect(AppPalette.allCases.map(\.title) == ["云卷天青","松风白露","星河入海","雨过山林"])
        for p in AppPalette.allCases {
            prefs.palette = p
            #expect(ReaderPreferences(defaults: store).palette == p)
            #expect(ReaderSurface.paper("跟随", night: false, palette: p) == p.hex(p.paper))
            #expect(ReaderSurface.paper("云舞白", night: false, palette: p) == "#F0EEE9")
            #expect(ThemeArtwork.images[p]?.isValid == true)
        }
    }

    @Test func appIconsRestoreAndLoad() throws {
        let key = "spark.icon.tests." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: testSuite(key)))
        defer { store.removePersistentDomain(forName: testSuite(key)) }
        #expect(ReaderPreferences(defaults: store).icon == .stars)
        for icon in AppIcon.allCases {
            ReaderPreferences(defaults: store).icon = icon
            #expect(ReaderPreferences(defaults: store).icon == icon)
            let image = try #require(AppIcon.images[icon])
            #expect(image.isValid)
            #expect(image.representations.map(\.pixelsWide).sorted() == [64, 1024])
        }
        store.set("已删除的图标", forKey: "appearance.icon")
        #expect(ReaderPreferences(defaults: store).icon == .stars)
    }

    @Test func appIconInFinder() throws {
        let key = "spark.finder.tests." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: testSuite(key)))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = folder.appendingPathComponent("图标测试.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer {
            store.removePersistentDomain(forName: testSuite(key))
            try? FileManager.default.removeItem(at: folder)
        }
        func contents() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: app.path) }
        #expect(AppIcon.stars.showInFinder(app, defaults: store))
        #expect(try contents().isEmpty)
        #expect(AppIcon.sea.showInFinder(app, defaults: store))
        #expect(try contents() == ["Icon\r"])
        // 另一份副本换过图标后，这一份也要跟上最新的选择。
        let copy = folder.appendingPathComponent("副本.app")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        #expect(AppIcon.book.showInFinder(copy, defaults: store))
        let before = NSWorkspace.shared.icon(forFile: app.path).tiffRepresentation
        #expect(AppIcon.book.showInFinder(app, defaults: store))
        #expect(NSWorkspace.shared.icon(forFile: app.path).tiffRepresentation != before)
        // 更新安装后应用包是新的，已存的选择要重新写入。
        try FileManager.default.removeItem(at: app)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(AppIcon.sea.showInFinder(app, defaults: store))
        #expect(try contents() == ["Icon\r"])
        #expect(AppIcon.stars.showInFinder(app, defaults: store))
        #expect(try contents().isEmpty)
    }

    @Test func briefRows() {
        var article = Article.samples[0]
        article.sections = ["## 用电", "**原文要点：** 需等待并网。", "## 设备", "- 来源：[资料](a.md)"]
        let rows = article.todayLines(headings: ["用电", "设备"])
        #expect(rows.map(\.text) == ["需等待并网。", ""])
        #expect(article.todayLines(headings: []).first?.topic == article.title)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PALETTE_DIR"] != nil))
    func snapshots() async throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_PALETTE_DIR"]))
        let old = PaletteSelection.app.value
        defer { PaletteSelection.app.value = old }
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let ws = Workspace()
        for palette in AppPalette.allCases {
            prefs.palette = palette
            try await ShelfTests().capture(WorkspaceView(workspace: ws).environment(prefs),
                CGSize(width: 1260, height: 820), dir, palette.title)
        }
        ws.go(.library); ws.libraryScope = "播客"
        try await ShelfTests().capture(WorkspaceView(workspace: ws).environment(prefs),
            CGSize(width: 920, height: 760), dir, "窄窗口")
        try await ShelfTests().capture(ProfileAppearancePanel(canPreview: true, preview: {}).environment(prefs),
            CGSize(width: 450, height: 720), dir, "外观")
    }
}
