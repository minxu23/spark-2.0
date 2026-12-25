import AppKit
import CoreImage
import SwiftUI
import Testing
import Vision
@testable import SparkMac

/// The default demo pack and standalone snapshot runs use the same local fixtures.
/// SPARK_PUBLIC_MATRIX=1 groups captures by the same sizes and palettes as SceneCaptureTests.
@Suite(.serialized)
@MainActor
struct PublicSubscriptionSnapshotTests {
    private static let runID = UUID().uuidString
    private static let privateBody = "不应显示的私密正文"

    enum Frame: String, CaseIterable {
        case narrow = "1024x768", standard = "1260x820", wide = "1440x900"

        var size: CGSize {
            switch self {
            case .narrow: CGSize(width: 1024, height: 768)
            case .standard: CGSize(width: 1260, height: 820)
            case .wide: CGSize(width: 1440, height: 900)
            }
        }
    }

    enum Palette: String, CaseIterable {
        case blueLight = "blue-light", blueDark = "blue-dark", greenLight = "green-light", greenDark = "green-dark"

        var green: Bool { self == .greenLight || self == .greenDark }
        var dark: Bool { self == .blueDark || self == .greenDark }
    }

    struct Presentation: Sendable, CustomTestStringConvertible {
        let frame: Frame
        let palette: Palette
        var testDescription: String { frame.rawValue + "-" + palette.rawValue }
    }

    private nonisolated static var presentations: [Presentation] {
        if ProcessInfo.processInfo.environment["SPARK_PUBLIC_MATRIX"] == "1" {
            return Frame.allCases.flatMap { frame in
                Palette.allCases.map { Presentation(frame: frame, palette: $0) }
            }
        }
        return [Presentation(frame: .standard, palette: .blueLight)]
    }

    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil),
        arguments: ["connect", "disconnect", "public", "square", "share", "highlights", "missing"],
        Self.presentations
    )
    func capturesNativeScene(_ id: String, presentation: Presentation) async throws {
        let env = ProcessInfo.processInfo.environment
        try #require(!ReaderPreferences.preview)
        if env["SPARK_PUBLIC_MATRIX"] == "1" {
            try #require(env["SPARK_NO_BROWSER"] == "1")
        }
        let target = try #require(env["SPARK_SNAPSHOT_DIR"])
        var folder = URL(fileURLWithPath: target, isDirectory: true)
            .appendingPathComponent("PublicSubscriptionScenes-" + Self.runID, isDirectory: true)
        if env["SPARK_PUBLIC_MATRIX"] == "1" {
            folder.appendPathComponent(presentation.testDescription, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(id + ".png")
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPublicSnapshot-\(UUID())")))
        _ = NSApplication.shared

        let png = if id == "missing" {
            try await captureMissing(defaults: defaults, presentation: presentation)
        } else {
            try await capturePublic(id, defaults: defaults, presentation: presentation)
        }
        try png.write(to: destination, options: .withoutOverwriting)
        print("已保存原生场景 \(id) \(destination.path)")
    }

    private func capturePublic(_ id: String, defaults: UserDefaults, presentation: Presentation) async throws -> Data {
        let workspace = try fixture(defaults: defaults, example: id == "share")
        let initialSubscriptions = workspace.jobs?.subscriptions
        workspace.go(.profile)
        workspace.profileTab = .subscriptions
        let host = window(WorkspaceView(workspace: workspace), defaults: defaults, presentation: presentation)
        defer { host.close() }

        try await press("profile.publicSubscriptions", label: "公共订阅", in: host)
        let page = host
        _ = try await locate("public.page.title", label: "公共订阅", in: page)
        try #require(attached(to: host) == nil, "公共订阅应显示在主窗口")
        _ = try await locate("public.service.status", label: id == "share" ? "示例无真实连接" : "尚未连接支持发布的服务", in: page, reveal: true)
        if id == "square" || id == "share" {
            try await press("public.tab.square", label: "广场", in: page, reveal: true)
            _ = try await locate("public.page.title", label: "广场", in: page)
            try #require(attached(to: host) == nil, "广场应显示在主窗口")
        }

        let png: Data
        switch id {
        case "public":
            _ = try await locate("public.sources.filter", label: "筛选来源名称或分类", in: page, reveal: true)
            let source = try #require(initialSubscriptions?.first)
            _ = try await locate("public.source." + source.id.uuidString, label: "合成研究周报", in: page, reveal: true)
            png = try await snapshot([page])
        case "square":
            try await press("public.open.recommendation", label: "推荐我的剪藏", in: page, reveal: true)
            _ = try await locate("public.clips.filter", label: "筛选剪藏标题", in: page, reveal: true)
            let library = try #require(workspace.local)
            let clip = try #require(library.articles.first)
            let rowID = "public.clip." + clip.id
            _ = try await locate(rowID, label: "合成网页剪藏", in: page, reveal: true)
            #expect(!accessibilityElements(in: page).contains { labels(of: $0).contains { $0.contains(Self.privateBody) } })
            _ = page.makeFirstResponder(nil)
            png = try await snapshot([page])
            let before = try bitmap(of: page).image
            var changed = library
            let replacement = "替换后的私密段落。\n这里故意使用不同的字和行数。"
            changed.articles[0].sections = [replacement]
            changed.articles[0].documents = [.init(path: "剪藏/合成网页.md", markdown: replacement)]
            workspace.reload(changed)
            try #require(workspace.local?.articles.first?.sections == [replacement])
            // Give the hosted view a turn to process the observed library update before comparing pixels.
            try await Task.sleep(for: .milliseconds(220))
            _ = try await locate(rowID, label: "合成网页剪藏", in: page)
            let privateLines = replacement.split(separator: "\n")
            #expect(!accessibilityElements(in: page).contains { element in
                labels(of: element).contains { label in privateLines.contains { label.contains($0) } }
            })
            let after = try bitmap(of: page).image
            let beforePNG = try #require(before.representation(using: .png, properties: [:]))
            let afterPNG = try #require(after.representation(using: .png, properties: [:]))
            #expect(beforePNG == afterPNG, "改变私密正文后，广场的可见内容应完全一致")
        default:
            let (entry, action) = try #require([
                "connect": ("查看连接范围", "连接并选择来源"),
                "disconnect": ("查看断开范围", "断开并保留文件"),
                "share": ("预览单条批注范围", "确认公开"),
                "highlights": ("查看划线发送范围", "允许整篇替换")
            ][id])
            try await press("public.open." + id, label: entry, in: page, reveal: true)
            let modal = try await sheet(of: page)
            _ = try await locate("public.sheet.status", label: id == "share" ? "范围演练" : "公共服务不可用", in: modal)
            let control = try await locate("public.unavailable." + id, label: action + "（不可用）", in: modal)
            try #require(control.enabled == false, "公共操作应保持禁用")
            if id == "share" {
                let sample = try #require(Article.samples.first { $0.id == "reason" })
                let extract = try #require(sample.sections.first)
                _ = try await locate("public.share.example.heading", label: "示例摘录", in: modal)
                _ = try await locate("public.share.example", label: extract, in: modal)
            }
            try click(control.frame, in: modal)
            try await Task.sleep(for: .milliseconds(180))
            try #require(attached(to: page) === modal && attached(to: modal) == nil)
            #expect(workspace.services.isEmpty)
            png = try await snapshot([page, modal])
            try await press("public.sheet.back", label: "返回", in: modal)
            try await waitUntil("返回后应关闭操作说明") { attached(to: page) == nil }
        }

        if let content = page.contentView,
           let document = anchor(named: "public.page.title", in: content)?.enclosingScrollView?.documentView {
            let bounds = document.bounds
            let top = CGRect(x: bounds.minX, y: document.isFlipped ? bounds.minY : bounds.maxY - 1,
                             width: 1, height: 1)
            _ = document.scrollToVisible(top)
        }
        try await press("public.close", label: "返回我的", in: page, reveal: true)
        // The lazy page does not list its plain text for accessibility here, so the row stands for the page.
        _ = try await locate("profile.publicSubscriptions", label: "公共订阅", in: host)
        try #require(attached(to: host) == nil)
        #expect(workspace.route.space == .profile)
        #expect(workspace.services.isEmpty)
        #expect(workspace.jobs?.subscriptions == initialSubscriptions)
        return png
    }

    private func captureMissing(defaults: UserDefaults, presentation: Presentation) async throws -> Data {
        let root = try fixtureFolder()
        let original = root.appendingPathComponent("合成笔记库", isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let saved = try LibraryLocation(original)
        try FileManager.default.moveItem(at: original, to: root.appendingPathComponent("已移走的合成笔记库"))
        defaults.set(try JSONEncoder().encode(saved), forKey: LibrarySession.key)

        let host = window(MacLibraryWindow(defaults: defaults), defaults: defaults, presentation: presentation)
        defer { host.close() }
        // The recovery ScrollView may report its full width as the AX text frame.
        // Use the rendered text positions for the two-column layout assertion.
        let labels = ["保留旧索引", "重新连接时", "重新选择原文件夹", "打开其他库"]
        try await Task.sleep(for: .milliseconds(220))
        let frames = try renderedLabels(labels, in: host)
        let missing = labels.filter { frames[$0] == nil }
        try #require(missing.isEmpty, "失联页应显示保留说明、排查说明和两个恢复按钮")
        let retained = try #require(frames["保留旧索引"])
        let troubleshooting = try #require(frames["重新连接时"])
        try #require(troubleshooting.minX > retained.maxX, "宽窗排查说明应在保留范围的右侧")
        let originalButton = try #require(frames["重新选择原文件夹"])
        let otherButton = try #require(frames["打开其他库"])
        try #require(abs(originalButton.midY - otherButton.midY) < originalButton.height)
        return try await snapshot([host])
    }

    private func fixture(defaults: UserDefaults, example: Bool) throws -> Workspace {
        if example { return Workspace(quietDay: false, defaults: defaults) }
        let folder = try fixtureFolder()
        let location = try LibraryLocation(folder)
        var clip = Article(id: "local:剪藏/合成网页.md", kind: "剪藏", source: "合成来源",
                           title: "合成网页剪藏", summary: "", sections: [Self.privateBody])
        clip.meta = ShelfMetadata(["url": "https://example.invalid/article", "captured_at": "2026-12-14"])
        clip.documents = [.init(path: "剪藏/合成网页.md", markdown: Self.privateBody)]
        let workspace = Workspace(local: LocalLibrary(location: location, articles: [clip], skipped: 0), defaults: defaults)
        let noteFeed = try #require(URL(string: "https://example.invalid/news.xml"))
        let audioFeed = try #require(URL(string: "https://example.invalid/audio.xml"))
        workspace.jobs?.subscriptions = [
            Subscription(title: "合成研究周报", kind: "信息", url: noteFeed),
            Subscription(title: "合成访谈", kind: "播客", url: audioFeed)
        ]
        return workspace
    }

    private func fixtureFolder() throws -> URL {
        let scratch = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let folder = scratch.appendingPathComponent("SparkPublicFixture-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func window<Content: View>(_ content: Content, defaults: UserDefaults,
                                      presentation: Presentation) -> NSWindow {
        let size = presentation.frame.size
        let preferences = ReaderPreferences(defaults: nil)
        preferences.green = presentation.palette.green
        let host = NSHostingView(rootView: content
            .environment(preferences)
            .environment(\.colorScheme, presentation.palette.dark ? .dark : .light)
            .defaultAppStorage(defaults)
            .transformEnvironment(\.accessibilityEnabled) { $0 = true }
            .environment(\.publicSnapshotIdentifiers, true)
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: presentation.palette.dark ? .darkAqua : .aqua)
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func attached(to window: NSWindow) -> NSWindow? {
        window.attachedSheet ?? NSApp.windows.first { $0.sheetParent === window && $0.isVisible }
    }

    private func sheet(of window: NSWindow) async throws -> NSWindow {
        try await waitUntil("应打开原生附属面板") { attached(to: window) != nil }
        return try #require(attached(to: window))
    }

    private func waitUntil(_ message: String, _ done: () -> Bool) async throws {
        for _ in 0..<50 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(done(), Comment(rawValue: message))
    }

    private struct Target {
        let node: AnyObject?
        let frame: CGRect
        let enabled: Bool?
    }

    private func locate(_ marker: String, label: String, in window: NSWindow, reveal: Bool = false) async throws -> Target {
        for _ in 0..<20 {
            window.displayIfNeeded()
            if let host = window.contentView {
                host.layoutSubtreeIfNeeded()
                if let anchor = anchor(named: marker, in: host), anchor.label.contains(label) {
                    if reveal, anchor.visibleRect.isEmpty {
                        _ = anchor.scrollToVisible(anchor.bounds)
                    }
                    let rect = anchor.bounds.intersection(anchor.visibleRect)
                    if !rect.isEmpty {
                        let frame = window.convertToScreen(anchor.convert(rect, to: nil))
                        return Target(node: nil, frame: frame, enabled: anchor.isEnabled)
                    }
                }
                let visible = window.convertToScreen(host.convert(host.bounds, to: nil))
                for node in accessibilityElements(in: window) {
                    guard accessibilityText("accessibilityIdentifier", of: node) == marker,
                          labels(of: node).contains(where: { $0.contains(label) }),
                          let frame = node.accessibilityFrame?(), !frame.isEmpty,
                          visible.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
                    return Target(node: node, frame: frame, enabled: node.isAccessibilityEnabled?())
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SnapshotIssue.controlMissing(marker, label)
    }

    private func anchor(named marker: String, in view: NSView) -> PublicSceneAnchorView? {
        guard !view.isHidden else { return nil }
        if let anchor = view as? PublicSceneAnchorView, anchor.identifier?.rawValue == marker { return anchor }
        for child in view.subviews {
            if let anchor = anchor(named: marker, in: child) { return anchor }
        }
        return nil
    }

    private func press(_ marker: String, label: String, in window: NSWindow, reveal: Bool = false) async throws {
        let button = try await locate(marker, label: label, in: window, reveal: reveal)
        try #require(button.enabled != false)
        if button.node?.accessibilityPerformPress?() == true { return }
        try click(button.frame, in: window)
    }

    private enum SnapshotIssue: Error {
        case controlMissing(String, String)
    }

    private func click(_ bounds: CGRect, in window: NSWindow) throws {
        let center = window.convertPoint(fromScreen: CGPoint(x: bounds.midX, y: bounds.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }

    private func accessibilityText(_ name: String, of node: AnyObject) -> String? {
        let selector = NSSelectorFromString(name)
        guard let object = node as? NSObject, object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue() else { return nil }
        if let text = value as? NSAttributedString { return text.string }
        return value as? String
    }

    private func labels(of node: AnyObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
            .compactMap { accessibilityText($0, of: node) }
    }

    private func accessibilityElements(in window: NSWindow) -> [AnyObject] {
        var visited = Set<ObjectIdentifier>()
        var elements: [AnyObject] = []

        func visit(_ node: AnyObject) {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return }
            elements.append(node)
            for child in node.accessibilityChildren?() ?? [] { visit(child as AnyObject) }
            if node.accessibilityRole?() == .scrollArea, let object = node as? NSObject {
                for name in ["accessibilityContents", "accessibilityVisibleChildren"] {
                    let selector = NSSelectorFromString(name)
                    if object.responds(to: selector),
                       let children = object.perform(selector)?.takeUnretainedValue() as? [AnyObject] {
                        for child in children { visit(child) }
                    }
                }
            }
            if let view = node as? NSView {
                for child in view.subviews { visit(child) }
            }
        }

        if let host = window.contentView { visit(host) }
        return elements
    }

    private func bitmap(of window: NSWindow) throws -> (image: NSBitmapImageRep, frame: CGRect) {
        window.displayIfNeeded()
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return (rep, window.convertToScreen(view.convert(view.bounds, to: nil)))
    }

    private func renderedLabels(_ labels: [String], in window: NSWindow) throws -> [String: CGRect] {
        let image = try #require(bitmap(of: window).image.cgImage)
        var frames: [String: CGRect] = [:]

        func recognize(_ image: CGImage) throws {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = false
            request.minimumTextHeight = 0.008
            try VNImageRequestHandler(cgImage: image).perform([request])

            for observation in request.results ?? [] {
                guard let candidate = observation.topCandidates(1).first else { continue }
                for label in labels where frames[label] == nil {
                    let pattern = "^" + label.map(String.init).joined(separator: #"\s*"#)
                    guard let range = candidate.string.range(of: pattern, options: .regularExpression),
                          let box = try candidate.boundingBox(for: range)?.boundingBox else { continue }
                    frames[label] = box
                }
            }
        }

        try recognize(image)
        if frames.count < labels.count {
            // Vision can misread the last character of a light button label on a dark fill.
            let inverted = CIImage(cgImage: image).applyingFilter("CIColorInvert")
            let context = CIContext(options: [.useSoftwareRenderer: true])
            let contrasting = try #require(context.createCGImage(inverted, from: inverted.extent))
            try recognize(contrasting)
        }
        return frames
    }

    private func snapshot(_ windows: [NSWindow]) async throws -> Data {
        try await Task.sleep(for: .milliseconds(220))
        // Capture only this scene's windows, even when another process is taking screenshots.
        let layers = try windows.map { try bitmap(of: $0) }
        let (base, frame) = try #require(layers.first)
        let nativeImage = NSImage(size: frame.size, flipped: false) { bounds in
            _ = base.draw(in: bounds)
            for (layer, position) in layers.dropFirst() {
                NSColor.black.withAlphaComponent(0.14).setFill()
                bounds.fill(using: .sourceOver)
                let rect = position.offsetBy(dx: -frame.minX, dy: -frame.minY)
                _ = layer.draw(in: rect)
            }
            return true
        }
        let tiff = try #require(nativeImage.tiffRepresentation)
        let representation = try #require(NSBitmapImageRep(data: tiff))
        return try #require(representation.representation(using: .png, properties: [:]))
    }
}
