import AppKit
import SwiftUI
import Testing
@testable import SparkMac

/// A page is left at a height, and is found there again. The top is a height like any other.
@Suite(.serialized)
@MainActor struct PagePositionTests {
    /// The window and the scroll view of the page in it, which is the widest one.
    @MainActor private struct Stage {
        let window: PublicSceneWindow
        let workspace: Workspace

        private var page: NSScrollView? {
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return all(window.content).compactMap { $0 as? NSScrollView }.max { $0.frame.width < $1.frame.width }
        }

        var offset: CGFloat { page?.contentView.bounds.minY ?? -1 }

        /// Waits until the page has stood still for a while.
        func settle() async throws {
            var last = -2.0 as CGFloat, still = 0
            for _ in 0..<100 where still < 12 {
                try await Task.sleep(for: .milliseconds(50))
                still = offset == last && offset >= 0 ? still + 1 : 0
                last = offset
            }
        }

        func scroll(to y: CGFloat) async throws {
            let view = try #require(page)
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: view)
            view.contentView.scroll(to: CGPoint(x: 0, y: y))
            view.reflectScrolledClipView(view.contentView)
            NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: view)
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: view)
            try await settle()
            try #require(abs(offset - y) < 1, "页面滚不到 \(y)，停在 \(offset)")
        }
    }

    private func stage() async throws -> Stage {
        let location = try LibraryLocation(WorkflowTests().root())
        for index in 0..<30 {
            for (kind, folder) in [("报告", "复盘"), ("随手记", "笔记")] {
                let title = "合成\(kind)\(index)"
                try LibraryWriter.write(location, path: "Spark/\(folder)/\(title).md",
                                        text: LibraryWriter.document(title, kind: kind, source: "隔离验收库", body: "正文"))
            }
        }
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPagePosition-\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        let prefs = ReaderPreferences(defaults: nil)
        prefs.layout.split = true
        let window = PublicSceneWindow(WorkspaceView(workspace: workspace).environment(prefs).defaultAppStorage(defaults),
                                       size: CGSize(width: 1260, height: 820))
        return Stage(window: window, workspace: workspace)
    }

    /// Enters, leaves at several heights, and comes back.
    private func keeps(_ stage: Stage, enter: () -> Void, leave: () -> Void) async throws {
        enter()
        try await stage.settle()
        #expect(stage.offset == 0, "第一次进来应在最上面")
        // Far down, back at the top, and between the top and the first row.
        for y: CGFloat in [400, 0, 60, 0] {
            try await stage.scroll(to: y)
            leave()
            try await stage.settle()
            enter()
            try await stage.settle()
            #expect(abs(stage.offset - y) < 1, "离开时在 \(y)，回来时在 \(stage.offset)")
        }
    }

    @Test func theReportsPageIsFoundWhereItWasLeft() async throws {
        let stage = try await stage()
        defer { stage.window.close() }
        try await keeps(stage, enter: { stage.workspace.show(.page(.reports), fresh: true) }, leave: { stage.workspace.go(.today) })
    }

    @Test func theShelfIsFoundWhereItWasLeft() async throws {
        let stage = try await stage()
        defer { stage.window.close() }
        try await keeps(stage, enter: { stage.workspace.libraryScope = "全部"; stage.workspace.go(.library) },
                        leave: { stage.workspace.go(.today) })
    }

    /// A grouped category goes into a group and back. Back leads to the row it showed, and from the top to the top.
    @Test func goingBackFromAGroupKeepsTheTopOfTheShelf() async throws {
        let stage = try await stage()
        defer { stage.window.close() }
        let workspace = stage.workspace
        workspace.catalog.group("随手记", true)
        workspace.libraryScope = "随手记"
        workspace.go(.library)
        try await stage.settle()
        let source = try #require(workspace.articles.first { $0.kind == "随手记" }).source
        func intoAGroupAndBack() async throws {
            workspace.catalog.drill(source, workspace: workspace)
            try await stage.settle()
            workspace.catalog.back(workspace)
            try await stage.settle()
        }
        // Down and up again: the scroll view has then named a first row, though the page is at its top.
        try await stage.scroll(to: 400)
        try await stage.scroll(to: 0)
        try await intoAGroupAndBack()
        #expect(stage.offset == 0, "从最上面进组再返回，停在 \(stage.offset)")
        try await stage.scroll(to: 400)
        try await intoAGroupAndBack()
        #expect(stage.offset > 0)
    }

    @Test func eachListOfTheShelfKeepsItsOwnPlace() async throws {
        let stage = try await stage()
        defer { stage.window.close() }
        func show(_ scope: String) async throws {
            stage.workspace.selectSearchCategory(scope)
            try await stage.settle()
        }
        stage.workspace.libraryScope = "全部"
        stage.workspace.go(.library)
        try await stage.settle()
        try await stage.scroll(to: 1500)
        try await show("随手记")
        #expect(stage.offset == 0, "没看过的列表应从最上面开始，停在 \(stage.offset)")
        try await stage.scroll(to: 400)
        try await show("全部")
        #expect(abs(stage.offset - 1500) < 1, "应回到 1500，停在 \(stage.offset)")
        try await show("随手记")
        #expect(abs(stage.offset - 400) < 1, "应回到 400，停在 \(stage.offset)")
    }

    @Test func theListBesideAnArticleStartsWhereTheShelfWas() async throws {
        let stage = try await stage()
        defer { stage.window.close() }
        stage.workspace.libraryScope = "全部"
        stage.workspace.go(.library)
        try await stage.settle()
        try await stage.scroll(to: 1500)
        stage.workspace.open(try #require(stage.workspace.articles.first))
        try await stage.settle()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        // The narrow list is the one with a tall page next to the sidebar.
        let list = try #require(all(stage.window.content).compactMap { $0 as? NSScrollView }
            .first { $0.frame.width < 254 && ($0.documentView?.frame.height ?? 0) > 1000 })
        #expect(list.contentView.bounds.minY > 0)
    }

    /// Rows of many heights. Those that were never drawn only have guessed heights, so the same offset shows another row.
    @Test func aPageLeftFarDownShowsTheSameRowAgain() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        for index in 0..<120 {
            let title = "合成报告\(index) " + String(repeating: "长标题需要换行", count: index % 7 == 0 ? 14 : (index % 3 == 0 ? 7 : 0))
            try LibraryWriter.write(location, path: "Spark/复盘/合成\(index).md",
                                    text: LibraryWriter.document(title, kind: "报告", source: "隔离验收库",
                                                                 body: String(repeating: "正文很长。", count: index % 5 == 0 ? 40 : 1)))
        }
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPageRows-\(UUID())")))
        let workspace = Workspace(local: library, defaults: defaults)
        let window = PublicSceneWindow(WorkspaceView(workspace: workspace).defaultAppStorage(defaults),
                                       size: CGSize(width: 1260, height: 820))
        defer { window.close() }
        let stage = Stage(window: window, workspace: workspace)
        let spot = workspace.reviewSpots(.page(.reports))
        workspace.show(.page(.reports), fresh: true)
        try await stage.settle()
        for step in stride(from: 500, through: 5000, by: 500) { try await stage.scroll(to: CGFloat(step)) }
        for y: CGFloat in [5000, 2300] {
            try await stage.scroll(to: y)
            let row = try #require(spot.row), below = spot.below
            for _ in 0..<2 {
                workspace.go(.today)
                try await stage.settle()
                workspace.show(.page(.reports), fresh: true)
                try await stage.settle()
                #expect(spot.row == row && abs(spot.below - below) < 2,
                        "离开时是 \(row) \(below)，回来时是 \(spot.row ?? "无") \(spot.below)")
            }
        }
    }
}
