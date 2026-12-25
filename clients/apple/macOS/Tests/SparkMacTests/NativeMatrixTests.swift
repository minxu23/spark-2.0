import AppKit
import SwiftUI
import Testing
import Vision
@testable import SparkMac

@Suite(.serialized)
@MainActor struct NativeMatrixTests {
    private static let narrow = CGSize(width: 1024, height: 768)
    private static let sizes = [narrow, CGSize(width: 1260, height: 820), CGSize(width: 1440, height: 900)]

    enum LocalScene: String, CaseIterable, Sendable {
        case review = "本机复盘", privacy = "本机隐私", export = "本机导出"
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil))
    func snapshotsAndReachability() async throws {
        let env = ProcessInfo.processInfo.environment
        try #require(env["SPARK_NO_BROWSER"] == "1", "请设置 SPARK_NO_BROWSER=1")
        let folder = try outputFolder(try #require(env["SPARK_NATIVE_MATRIX"]))
        print("第五轮原生截图目录 \(folder.lastPathComponent)")
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkNativeMatrix-\(UUID())")))
        _ = NSApplication.shared

        let capture = ShelfTests()
        for size in Self.sizes {
            let dimensions = "\(Int(size.width))×\(Int(size.height))"
            for green in [false, true] {
                for dark in [false, true] {
                    let palette = (green ? "绿" : "蓝") + (dark ? "深" : "浅")
                    for space in Space.allCases {
                        let workspace = Workspace(quietDay: false, defaults: defaults)
                        workspace.go(space)
                        let name = "\(dimensions)-\(palette)-\(space.rawValue)"
                        try await capture.capture(content(workspace, defaults, green: green), size, folder, name, dark: dark)
                    }
                }
            }
        }
        let matrix = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(matrix.filter { $0.hasSuffix(".png") }.count == 48)

        let articles = [
            longReport("中文", title: "从一只机柜到整座城市的电网，逐项复核模型推理成本、全年用电量、建设周期与电力接入条件，再比较三种扩张方案及其长期影响"),
            longReport("英文", title: "From a Single Rack to the Regional Grid: Comparing Inference Costs, Annual Electricity Demand, and Infrastructure Timelines Across Three Expansion Scenarios"),
        ]
        for article in articles {
            let workspace = Workspace(quietDay: false, defaults: defaults)
            workspace.reports = articles
            workspace.go(.review)
            workspace.open(article)
            let root = content(workspace, defaults, green: false, large: true)
            try await capture.capture(root, Self.narrow, folder, "1024×768-蓝深-大字号-\(article.id)长标题", dark: true)
        }

        try await checkNarrowWindow(defaults: defaults, articles: articles)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NATIVE_MATRIX"] != nil), arguments: LocalScene.allCases)
    func localLibrarySnapshotsAndReachability(_ scene: LocalScene) async throws {
        let env = ProcessInfo.processInfo.environment
        try #require(env["SPARK_NO_BROWSER"] == "1", "请设置 SPARK_NO_BROWSER=1")
        let folder = try outputFolder(try #require(env["SPARK_NATIVE_MATRIX"]))
        print("第五轮\(scene.rawValue)截图目录 \(folder.lastPathComponent)")
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkNativeLocal-\(UUID())")))
        let library = try await makeLocalLibrary()
        let workspace = Workspace(local: library, defaults: defaults)
        let window = narrowWindow(content(workspace, defaults, green: false))
        defer { window.close() }
        // Actions go directly to this window or its controls, so layout is enough.
        try await settle(window)
        let host = try #require(window.contentView)
        #expect(host.bounds.size == Self.narrow)

        switch scene {
        case .review: try await checkLocalReview(workspace, in: window, folder: folder)
        case .privacy: try await checkLocalPrivacy(workspace, in: window, folder: folder)
        case .export: try await checkLocalExport(workspace, in: window, folder: folder)
        }
    }

    private func checkLocalReview(_ workspace: Workspace, in window: NSWindow, folder: URL) async throws {
        let report = try #require(workspace.articles.first { $0.kind == "报告" })
        let note = try #require(workspace.articles.first { $0.kind == "随手记" })
        workspace.selection.insert(note.id)
        try shortcut("3", code: 20, in: window)
        try await press("复盘报告", in: window)
        try await requireVisibleText(report.title, in: window)
        #expect(workspace.route.space == .review && workspace.selectedMaterials.map(\.id) == [note.id])
        try capture(window, in: folder, name: "本机复盘")
    }

    private func checkLocalPrivacy(_ workspace: Workspace, in window: NSWindow, folder: URL) async throws {
        try shortcut("4", code: 21, in: window)
        workspace.profileTab = .preferences
        try await scrollProfileToEnd(in: window)
        try await press("查看隐私与数据…", identifiedBy: "privacy.open", in: window)
        let privacy = try await attachedSheet(in: window)
        try await requireVisibleText("隐私与数据", identifiedBy: "privacy.title", in: privacy)
        try capture(window, in: folder, name: "本机隐私", sheet: privacy)
        try await press("完成", identifiedBy: "privacy.close", in: privacy)
        try await waitFor("关闭隐私面板后应回到我的", in: window) { window.attachedSheet == nil ? true : nil }
        try await requireVisibleText("查看隐私与数据…", identifiedBy: "privacy.open", in: window)
        #expect(workspace.route.space == .profile)
    }

    private func scrollProfileToEnd(in window: NSWindow) async throws {
        try await settle(window)
        let host = try #require(window.contentView)
        let form = try #require(descendants(of: host).compactMap { $0 as? NSScrollView }.first {
            $0.bounds.width > Self.narrow.width / 2 && $0.bounds.height > Self.narrow.height / 2
        }, "我的应有可滚动的首页")
        let document = try #require(form.documentView)
        let clip = form.contentView
        let endY = document.isFlipped ? document.bounds.maxY - clip.bounds.height : document.bounds.minY
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: endY))
        form.reflectScrolledClipView(clip)
        try await settle(window)
    }

    private func checkLocalExport(_ workspace: Workspace, in window: NSWindow, folder: URL) async throws {
        try shortcut("4", code: 21, in: window)
        try await scrollProfileToEnd(in: window)
        try await press("备份与导出", identifiedBy: "profile.export", in: window)
        try await requireVisibleText("预览导出…", in: window)
        try capture(window, in: folder, name: "本机导出入口")
        try await press("预览导出…", in: window)
        let export = try await attachedSheet(in: window)
        let destination = try await waitFor("导出预览完成后应显示本机位置入口", in: export) {
            visibleElement("选择本机位置…", in: export, role: .button)
        }
        #expect(destination.isAccessibilityEnabled?() == true)
        try await requireVisibleText("3 份 Markdown · 1 个附件", in: export)
        let commit = try #require(visibleElement("导出 ZIP", in: export, role: .button))
        #expect(commit.isAccessibilityEnabled?() == false, "未选本机位置时导出应禁用")
        try capture(window, in: folder, name: "本机导出预览", sheet: export)
        try await press("取消", in: export)
        try await waitFor("取消导出后应回到备份、恢复与导出", in: window) { window.attachedSheet == nil ? true : nil }
        try await requireVisibleText("预览导出…", in: window)
        #expect(workspace.route.space == .profile)
    }

    private func makeLocalLibrary() async throws -> LocalLibrary {
        let location = try LibraryLocation(WorkflowTests().root())
        for (path, title, kind, body) in [
            ("Spark/信息/观测.md", "用电观测", "信息", "## 观测\n\n用合成数据记录三个负载时段。\n\n![观测图](观测图.png)"),
            ("Spark/笔记/复核.md", "待复核问题", "随手记", "核对三个时段的统计口径。"),
            ("output/复盘/周报.md", "合成负载复盘", "报告", "## 结论\n\n先核对单位，再比较不同用电时段。"),
        ] {
            let text = LibraryWriter.document(title, kind: kind, source: "隔离验收库", body: body)
            try LibraryWriter.write(location, path: path, text: text)
        }
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMQjb4OAAHQAUj7sOCkAAAAAElFTkSuQmCC"))
        try png.write(to: location.folder.appendingPathComponent("Spark/信息/观测图.png"), options: .withoutOverwriting)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        try #require(library.prefix == "Spark/" && library.articles.count == 3 && library.assets.count == 1)
        return library
    }

    private func outputFolder(_ path: String) throws -> URL {
        try #require(path.hasPrefix("/"), "SPARK_NATIVE_MATRIX 须为临时目录的绝对路径")
        let fm = FileManager.default
        let target = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let temporaryRoots = [fm.temporaryDirectory, URL(fileURLWithPath: "/tmp"), URL(fileURLWithPath: "/var/tmp")]
        try #require(temporaryRoots.contains { root in
            let prefix = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return target.pathComponents.starts(with: prefix)
        }, "截图目录须位于系统临时目录内")
        let run = target.appendingPathComponent("原生矩阵-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: run, withIntermediateDirectories: false)
        return run
    }

    private func content(_ workspace: Workspace, _ defaults: UserDefaults, green: Bool, large: Bool = false) -> some View {
        let prefs = ReaderPreferences(defaults: nil)
        prefs.green = green
        if large {
            prefs.layout.size = 32
            prefs.layout.scale = 1.2
        }
        return WorkspaceView(workspace: workspace)
            .environment(prefs)
            .defaultAppStorage(defaults)
    }

    private func longReport(_ language: String, title: String) -> Article {
        let summary = "比较单次请求成本与全年用电量，逐项核对材料中的假设与证据。"
        return Article(id: language, kind: "报告", source: "合成复盘", title: title, summary: summary,
                       sections: (1...16).map { "第 \($0) 节。\(summary)" })
    }

    private func checkNarrowWindow(defaults: UserDefaults, articles: [Article]) async throws {
        let workspace = Workspace(quietDay: false, defaults: defaults)
        workspace.reports = articles
        // Start on a different page so every shortcut must change the route.
        workspace.go(.profile)
        let size = Self.narrow
        let window = narrowWindow(content(workspace, defaults, green: false, large: true))
        defer { window.close() }
        try await settle(window)
        let host = try #require(window.contentView)
        #expect(host.bounds.size == size)

        for (index, pair) in zip(Space.allCases, [18, 19, 20, 21]).enumerated() {
            let (space, code) = pair
            try shortcut(String(index + 1), code: UInt16(code), in: window)
            try await settle(window)
            #expect(workspace.route.space == space && workspace.selected == nil, "⌘\(index + 1) · \(space.rawValue)")
        }

        try shortcut("2", code: 19, in: window)
        try await settle(window)
        try shortcut("k", code: 40, in: window)
        for _ in 0..<30 where !(window.firstResponder is NSTextView) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let editor = try #require(window.firstResponder as? NSTextView, "⌘K 应聚焦书架搜索")
        editor.insertText("合成复盘", replacementRange: NSRange(location: 0, length: 0))
        try await settle(window)
        #expect(workspace.shelfQuery == "合成复盘")

        try shortcut("3", code: 20, in: window)
        try await settle(window)
        for article in articles {
            workspace.open(article)
            try await settle(window)
            let viewport = try #require(descendants(of: host).compactMap { $0 as? NSScrollView }.first {
                $0.bounds.width > size.width / 2 && $0.bounds.height > size.height / 2
            }, "\(article.id)长标题应保留正文滚动区")
            let document = try #require(viewport.documentView)
            let clip = viewport.contentView
            let start = clip.bounds.origin
            let endY = document.isFlipped ? document.bounds.maxY - clip.bounds.height : document.bounds.minY
            try #require(abs(start.y - endY) > 1, "\(article.id)长标题样本应包含首屏之外的正文")
            clip.scroll(to: CGPoint(x: start.x, y: endY))
            viewport.reflectScrolledClipView(clip)
            #expect(abs(clip.bounds.minY - endY) <= 1, "\(article.id)正文应能滚至末尾")

            try shortcut("j", code: 38, in: window)
            try await settle(window)
            #expect(workspace.route.inspector == .assistant)
            let escape = try key("\u{1b}", code: 53, modifiers: [], in: window)
            try #require(window.performKeyEquivalent(with: escape), "\(article.id)正文的 Esc 应命中关闭面板快捷键")
            try await settle(window)
            #expect(workspace.route.inspector == nil, "Esc 应关闭\(article.id)正文的助手")
            #expect(workspace.route.space == .review && workspace.selected?.id == article.id && workspace.canGoBack,
                    "Esc 后应留在\(article.id)正文并保留返回路径")

            let back = try #require(descendants(of: window).first { $0.accessibilityLabel?() == "返回" })
            let frame = try #require(back.accessibilityFrame?())
            let contentFrame = window.convertToScreen(host.convert(host.bounds, to: nil))
            #expect(!frame.isEmpty && contentFrame.insetBy(dx: -1, dy: -1).contains(frame), "返回按钮应完整位于窗口内容区")
            try #require(back.accessibilityPerformPress?() == true)
            try await settle(window)
            #expect(workspace.route.space == .review && workspace.selected == nil, "从\(article.id)长标题正文返回复盘")
        }
    }

    private func narrowWindow(_ root: some View) -> NSWindow {
        _ = NSApplication.shared
        let size = Self.narrow
        let host = NSHostingView(rootView: root.environment(\.colorScheme, .dark)
            .transformEnvironment(\.accessibilityEnabled) { $0 = true }
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func capture(_ window: NSWindow, in folder: URL, name: String, sheet: NSWindow? = nil) throws {
        func bitmap(_ view: NSView) throws -> NSBitmapImageRep {
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        let host = try #require(window.contentView)
        let background = try bitmap(host)
        let screenshot: NSBitmapImageRep
        if let sheet {
            let modal = try #require(sheet.contentView)
            let overlay = NSImage(size: modal.bounds.size)
            overlay.addRepresentation(try bitmap(modal))
            let frame = screenFrame(modal, in: sheet)
            let origin = screenFrame(host, in: window).origin
            let rect = frame.offsetBy(dx: -origin.x, dy: -origin.y)
            #expect(CGRect(origin: .zero, size: host.bounds.size).insetBy(dx: -1, dy: -1).contains(rect))
            let appearance = sheet.effectiveAppearance
            let image = NSImage(size: host.bounds.size, flipped: false) { bounds in
                _ = background.draw(in: bounds)
                appearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    rect.fill(using: .sourceOver)
                }
                overlay.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                return true
            }
            let tiff = try #require(image.tiffRepresentation)
            screenshot = try #require(NSBitmapImageRep(data: tiff))
        } else {
            screenshot = background
        }
        let bytes = try #require(screenshot.representation(using: .png, properties: [:]))
        try bytes.write(to: folder.appendingPathComponent("原生1024×768-蓝深-\(name).png"), options: .withoutOverwriting)
    }

    private func screenFrame(_ view: NSView, in window: NSWindow) -> CGRect {
        window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    private func attachedSheet(in window: NSWindow) async throws -> NSWindow {
        try await waitFor("应打开原生面板", in: window) { window.attachedSheet }
    }

    @discardableResult
    private func waitFor<Value>(_ message: String, in window: NSWindow, _ read: () -> Value?) async throws -> Value {
        for _ in 0..<40 {
            window.displayIfNeeded()
            window.contentView?.layoutSubtreeIfNeeded()
            if let value = read() { return value }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(read(), "\(message)")
    }

    private func press(_ name: String, identifiedBy identifier: String? = nil, in window: NSWindow) async throws {
        try await settle(window)
        if let button = visibleElement(identifier ?? name, in: window, role: .button) {
            try #require(button.accessibilityPerformPress?() == true, "应能按下 \(name)")
            return
        }

        // SwiftUI can omit the controls inside a scroll viewport from the host's AX tree.
        // Use the position of the rendered label and send a click to the same test window.
        let point = try #require(try renderedPosition(of: name, in: window), "找不到可见按钮 \(name)")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            window.sendEvent(event)
        }
    }

    private func requireVisibleText(_ text: String, identifiedBy identifier: String? = nil, in window: NSWindow) async throws {
        try await settle(window)
        guard visibleElement(identifier ?? text, in: window, allowingPartialLabel: identifier == nil) == nil else { return }
        try #require(try renderedPosition(of: text, in: window) != nil, "窗口应显示 \(text)")
    }

    private func renderedPosition(of text: String, in window: NSWindow) throws -> CGPoint? {
        let view = try #require(window.contentView)
        let bounds = view.bounds
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: bounds))
        view.cacheDisplay(in: bounds, to: rep)
        let image = try #require(rep.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.008
        try VNImageRequestHandler(cgImage: image).perform([request])
        let pattern = text.trimmingCharacters(in: CharacterSet(charactersIn: "….")).filter { !$0.isWhitespace }
            .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s*")
        for observation in request.results ?? [] {
            guard let match = observation.topCandidates(1).first,
                  let range = match.string.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
                  let box = try match.boundingBox(for: range)?.boundingBox else { continue }
            let y = view.isFlipped ? 1 - box.midY : box.midY
            return view.convert(CGPoint(x: bounds.minX + box.midX * bounds.width, y: bounds.minY + y * bounds.height), to: nil)
        }
        return nil
    }

    private func visibleElement(_ name: String, in window: NSWindow, role: NSAccessibility.Role? = nil,
                                allowingPartialLabel: Bool = false) -> AnyObject? {
        guard let view = window.contentView else { return nil }
        let frame = screenFrame(view, in: window).insetBy(dx: -1, dy: -1)
        return descendants(of: window).first { node in
            guard role == nil || node.accessibilityRole?() == role,
                  let bounds = node.accessibilityFrame?(), !bounds.isEmpty, frame.contains(bounds) else { return false }
            if node.accessibilityIdentifier?() == name { return true }
            let labels = [node.accessibilityLabel?(), node.accessibilityTitle?()].compactMap { $0 }
            return labels.contains { $0 == name || (allowingPartialLabel && $0.contains(name)) }
        }
    }

    private func descendants(of root: AnyObject) -> [AnyObject] {
        var seen = Set<ObjectIdentifier>()
        var nodes = [AnyObject]()
        func visit(_ node: AnyObject) {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return }
            nodes.append(node)
            for child in node.accessibilityChildren?() ?? [] { visit(child as AnyObject) }
            if node.accessibilityRole?() == .scrollArea, let object = node as? NSObject {
                for name in ["accessibilityVisibleChildren", "accessibilityContents"] {
                    let selector = NSSelectorFromString(name)
                    guard object.responds(to: selector),
                          let children = object.perform(selector)?.takeUnretainedValue() as? [AnyObject] else { continue }
                    for child in children { visit(child) }
                }
            }
            if let view = node as? NSView {
                for child in view.subviews { visit(child) }
            }
        }
        visit(root)
        return nodes
    }

    private func settle(_ window: NSWindow) async throws {
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(230))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func shortcut(_ character: String, code: UInt16, in window: NSWindow) throws {
        let event = try key(character, code: code, modifiers: .command, in: window)
        try #require(window.performKeyEquivalent(with: event), "⌘\(character) 应由窗口处理")
    }

    private func key(_ character: String, code: UInt16, modifiers: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    }
}
