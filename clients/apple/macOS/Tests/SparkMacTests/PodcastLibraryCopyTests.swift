import AppKit
import Darwin
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

@MainActor struct PodcastLibraryCopyTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_EPISODE_COPY"] != nil))
    func legacyEpisodes() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_EPISODE_COPY"])
        let base = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        try #require(base.deletingLastPathComponent().path == URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath().path && base.lastPathComponent.hasPrefix("spark2-episode-"))
        let root = base.appendingPathComponent("library")
        try requireUnlinkedCopy(at: root)
        let location = try LibraryLocation(root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let episodes = library.articles.filter {
            $0.kind == "播客" && Set($0.documents.map(\.tab)).isSuperset(of: ["note", "speech", "transcript"])
        }
        print("旧库副本", library.articles.count, "篇，三稿节目", episodes.count)
        try #require(episodes.count >= 3)
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: testSuite("episode.copy." + UUID().uuidString)))
        for (i, article) in episodes.prefix(3).enumerated() {
            let workspace = Workspace(local: library, defaults: defaults)
            workspace.open(article)
            let reader = RichArticle(workspace: workspace, article: article, library: library,
                                     style: .init(), green: false, night: false, jump: nil,
                                     pdf: .constant(nil), external: .constant(nil), failed: .constant(false))
            let coordinator = reader.makeCoordinator()
            let web = coordinator.makeView()
            web.frame = NSRect(x: 0, y: 0, width: 820, height: 680)
            let window = NSWindow(contentRect:web.frame,styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            window.contentView = web
            defer { RichArticle.dismantleNSView(web,coordinator:coordinator); window.close() }
            for _ in 0..<1200 {
                if coordinator.loaded || coordinator.lastError != nil { break }
                try await Task.sleep(for:.milliseconds(25))
            }
            try #require(coordinator.loaded)
            let ok = try await web.evaluateJavaScript("""
            (() => {
              const nav=document.querySelector('#episode-nav')
              const go=id=>nav.querySelector('[data-edition="'+id+'"]').click()
              if(!nav || !nav.querySelector('#legacy-source') || !['note','speech'].every(k=>nav.querySelector('[data-edition="'+k+'"]')))return 'missing'
              go('speech')
              scrollTo(0,Math.min(1100,document.documentElement.scrollHeight/3))
              const first=spot(), y=scrollY
              if (y<=0 || nav.getBoundingClientRect().top!==0) return 'scroll'
              nav.querySelector('#legacy-source').click()
              if (episode.current!=='transcript' || parts[spot().part].root.hidden) return 'original'
              go('note')
              if (episode.current!=='note') return 'summary'
              go('speech')
              if (Math.abs(y-scrollY)>3 || first.block!==spot().block) return ['resume',y,scrollY,first.block,spot().block].join(',')
              return 'ok'
            })()
            """) as? String
            try #require(ok == "ok")
            if i == 0 {
                let shot = try await web.takeSnapshot(configuration: nil)
                let data = try #require(shot.tiffRepresentation)
                let png = try #require(NSBitmapImageRep(data:data)?.representation(using:.png,properties:[:]))
                try png.write(to:base.appendingPathComponent("episode.png"), options:.atomic)
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_COPY_WINDOW"] != nil))
    func copyWindow() async throws {
        let environment = ProcessInfo.processInfo.environment
        let path = try #require(environment["SPARK_COPY_WINDOW"])
        try #require(environment["SPARK_NO_BROWSER"] == "1")
        let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let base = root.deletingLastPathComponent()
        try #require(root.lastPathComponent == "library" &&
                     base.lastPathComponent.hasPrefix("spark2-episode-") &&
                     base.deletingLastPathComponent().path == URL(fileURLWithPath: "/private/tmp").resolvingSymlinksInPath().path)
        try requireUnlinkedCopy(at: root)
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let target = library.articles.first {
            $0.kind == "播客" && Set($0.documents.map(\.tab)).isSuperset(of: ["note", "speech", "transcript"])
        }
        let episode = try #require(target, "复制库须包含同时具有小结、整理稿和原始稿的播客。")
        let output = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("spark2-copy-window-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        print("复制库原生截图目录", output.path)

        let suite = "spark2.copy-window." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let workspace = Workspace(quietDay: false, local: library, defaults: defaults)
        _ = NSApplication.shared
        let size = CGSize(width: 1260, height: 820)
        let host = NSHostingView(rootView: WorkspaceView(workspace: workspace)
            .environment(ReaderPreferences(defaults: defaults))
            .defaultAppStorage(defaults)
            .environment(\.colorScheme, .light)
            .frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func capture(_ name: String, web: WKWebView? = nil) async throws {
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let background = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: background)
            let bitmap: NSBitmapImageRep
            if let web {
                let body = try await web.takeSnapshot(configuration: nil)
                try #require(body.isValid && body.size.width > 0 && body.size.height > 0,
                             "WebKit 快照必须包含可绘制的图像。")
                var rect = web.convert(web.bounds, to: host)
                rect.origin.x -= host.bounds.minX
                rect.origin.y -= host.bounds.minY
                if host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
                let bodyRect = rect
                let composite = NSImage(size: host.bounds.size, flipped: false) { bounds in
                    _ = background.draw(in: bounds)
                    body.draw(in: bodyRect, from: .zero, operation: .sourceOver, fraction: 1)
                    return true
                }
                let data = try #require(composite.tiffRepresentation)
                bitmap = try #require(NSBitmapImageRep(data: data))
            } else {
                bitmap = background
            }
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        }

        workspace.go(.today)
        try await capture("今天")
        workspace.go(.library)
        for scope in ["全部", "剪藏", "播客", "会议", "信息", "论文"] {
            workspace.libraryScope = scope
            try await capture(scope == "全部" ? "全部书架" : scope)
        }
        workspace.go(.review)
        try await capture("复盘")
        workspace.go(.profile)
        try await capture("我的")

        workspace.go(.library)
        workspace.libraryScope = "播客"
        workspace.open(episode)
        var status = [String]()
        for (edition, name) in [("note", "旧库播客小结"), ("speech", "旧库播客整理稿")] {
            print("正在截取", name)
            let web = try await selectEdition(edition, in: host)
            try await capture(name, web: web)
            status.append(name + "已截取原生窗口和 WebKit 正文。")
        }
        let report = status.joined(separator: "\n")
        try report.write(to: output.appendingPathComponent("状态.txt"), atomically: true, encoding: .utf8)
        print(report)
    }

    private func requireUnlinkedCopy(at root: URL) throws {
        var rootInfo = stat()
        try #require(lstat(root.path, &rootInfo) == 0 && rootInfo.st_mode & S_IFMT == S_IFDIR,
                     "复制库根路径须为真实目录。")
        var directories = [root]
        while let directory = directories.popLast() {
            try Task.checkCancellation()
            for entry in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                var info = stat()
                try #require(lstat(entry.path, &info) == 0, "无法检查复制库目录项。")
                let type = info.st_mode & S_IFMT
                try #require(type != S_IFLNK, "复制库中发现符号链接。")
                if type == S_IFDIR {
                    directories.append(entry)
                } else {
                    try #require(info.st_nlink == 1, "复制库中发现硬链接。")
                }
            }
        }
    }

    private func selectEdition(_ edition: String, in host: NSView) async throws -> WKWebView {
        func webViews(in view: NSView) -> [WKWebView] {
            if let web = view as? WKWebView { return [web] }
            return view.subviews.flatMap { webViews(in: $0) }
        }

        for _ in 0..<50 {
            for web in webViews(in: host) where !web.isLoading && web.url != nil && !web.visibleRect.isEmpty {
                if try await web.callAsyncJavaScript("""
                    const button = document.querySelector('#episode-nav [data-edition="' + edition + '"]');
                    if (!button || typeof episode === 'undefined') return false;
                    button.click();
                    const part = parts[spot().part]?.root;
                    return episode.current === edition && !!part && !part.hidden && !!part.innerText.trim();
                    """, arguments: ["edition": edition], in: nil, contentWorld: .page) as? Bool == true {
                    return web
                }
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        throw CocoaError(.fileReadUnknown)
    }
}
