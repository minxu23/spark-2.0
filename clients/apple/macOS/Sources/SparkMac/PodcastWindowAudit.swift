#if SPARK_PODCAST_AUDIT
import AppKit
import Darwin
import SwiftUI
import WebKit
import ScreenCaptureKit

/// SparkMacApp mounts this view in its regular WindowGroup for podcast audits.
@MainActor
struct PodcastWindowAudit: View {
    @State private var prefs = ReaderPreferences(defaults: nil, selection: .app)
    @State private var workspace: Workspace?

    private struct Fixture: Decodable {
        let prototypePath: String
        let quote: String
        let translation: String
        let chapter: String
    }

    private struct Failure: LocalizedError {
        let detail: String
        init(_ detail: String) { self.detail = detail }
        var errorDescription: String? { detail }
    }

    var body: some View {
        Group {
            if let workspace {
                WorkspaceView(workspace: workspace)
            } else {
                ProgressView()
            }
        }
        .environment(prefs)
        .preferredColorScheme(.light)
        .task {
            do {
                try await run()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("播客验收失败：\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
    }

    private func run() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["HOME"], home == env["CFFIXED_USER_HOME"],
              home.range(of: #"^/private/tmp/spark-podcast-[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
              env["SPARK_NO_BROWSER"] == "1" else { throw Failure("需要独立的验收应用与临时目录") }
        let root = URL(fileURLWithPath: home, isDirectory: true)
        let folder = root.appendingPathComponent("test_valut", isDirectory: true)
        for directory in [root, folder] {
            var info = stat()
            guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
                throw Failure("验收目录无效：\(directory.path)")
            }
        }

        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(folder)))
        if env["SPARK_PODCAST_A16Z"] == "1" {
            try await runA16z(library, in: root)
            return
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: root.appendingPathComponent("fixture.json")))
        guard let prototype = library.articles.first(where: { item in
            item.kind == "播客" && item.documents.contains { $0.path == fixture.prototypePath }
        }), await TranscriptEvidence.read(prototype, in: library) != nil,
            prototype.track(library) != nil else {
            throw Failure("未能载入合成播客、字幕附件或本地音轨")
        }

        let multiDrafts = library.articles.filter {
            $0.kind == "播客" && Set(["note", "speech", "transcript"]).isSubset(of: $0.documents.map(\.tab))
        }
        guard let legacy = multiDrafts.first(where: { $0.legacyEntry == "RN0RgOeBXNE" })
                ?? multiDrafts.min(by: { $0.id < $1.id }) else {
            throw Failure("副本缺少小结、整理稿与旧稿原文齐全的真实播客")
        }
        for (label, item) in [("legacy", legacy), ("prototype", prototype)] {
            print("\(label) \(item.title) \(item.documents.map(\.path))")
        }

        let (model, window) = try await openWorkspace(library)
        model.go(.library)
        model.open(legacy)
        let reader = try await readyReader(window, title:legacy.title)
        window.makeFirstResponder(reader)
        guard let menu = NSApp.mainMenu?.items.first?.submenu else { throw Failure("未找到应用菜单") }
        try await waitFor("活动窗口") { window.isKeyWindow }
        try await waitFor("配置命令启用") {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.contains { $0.title == "配置…" && $0.isEnabled }
        }
        for item in menu.items where item.keyEquivalent == "," || item.title.contains("配置") {
            print("menu",item.title,item.keyEquivalent,item.isEnabled)
        }
        guard let item = menu.items.first(where: { $0.title == "配置…" }),
              item.keyEquivalent == ",", item.keyEquivalentModifierMask.intersection([.command,.option,.shift,.control]) == .command, item.isEnabled
        else { throw Failure("配置菜单或快捷键未生效") }
        guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
            timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
            characters:",",charactersIgnoringModifiers:",",isARepeat:false,keyCode:43)
        else { throw Failure("无法生成配置快捷键") }
        NSApp.sendEvent(event)
        try await waitFor("配置菜单进入我的") { model.route.space == .profile && model.selected == nil }
        print("配置菜单和 ⌘, 通过")


        for (sample, article) in [("legacy", legacy), ("prototype", prototype)] {
            model.go(.library)
            model.open(article)
            let web = try await readyReader(window, title: article.title)
            for palette in AppPalette.allCases {
                prefs.palette = palette
                for width in Self.widths {
                    let size = try await resize(window, web: web, palette: palette, width: width)

                    var scenes = [("note", "note"), ("speech", "speech")]
                    scenes.append(sample == "legacy" ? ("original", "transcript") : ("quote", "speech"))
                    for (name, edition) in scenes {
                        let file = "\(sample)-\(palette.rawValue)-\(name)-\(width)x940.png"
                        do {
                            try await show(web, edition: edition, quote: name == "quote" ? fixture : nil,
                                           chapter: sample == "prototype" && edition == "speech" ? fixture.chapter : nil)
                            try await save(window, size: size, to: root.appendingPathComponent(file))
                            print("window=\(window.windowNumber) \(file)")
                        } catch {
                            let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                            throw Failure("\(file)：\(detail ?? error.localizedDescription)")
                        }
                    }
                }
            }
        }
    }

    private func openWorkspace(_ library: LocalLibrary) async throws -> (Workspace, NSWindow) {
        let model = Workspace(local: library)
        model.readingLanguage = "zh"
        workspace = model
        let window = try await auditWindow()
        window.appearance = NSAppearance(named: .aqua)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return (model, window)
    }

    private func resize(_ window: NSWindow, web: WKWebView, palette: AppPalette, width: Int) async throws -> NSSize {
        let size = NSSize(width: width, height: 940)
        window.setContentSize(size)
        let accent = palette.hex(palette.accent)
        try await waitFor("主题 \(palette.rawValue) / \(width)") {
            let actual = try await web.evaluateJavaScript(
                "getComputedStyle(document.documentElement).getPropertyValue('--accent').trim().toUpperCase()"
            ) as? String
            let wide = try await web.evaluateJavaScript(
                "document.documentElement.classList.contains('episode-wide')"
            ) as? Bool
            return actual == accent && wide == (width == 1440) && window.contentView?.bounds.size == size
        }
        return size
    }

    private static let widths = [1440, 900]

    private func runA16z(_ library: LocalLibrary, in root: URL) async throws {
        let title = "The Two Things That Changed in AI This Year"
        let paths = Set([
            "播客/a16z Podcast/notes/20261211 \(title).md",
            "播客/a16z Podcast/speech/20261211_\(title).md",
            "播客/a16z Podcast/transcripts/20261211_\(title).md"
        ])
        guard let article = library.articles.first(where: {
            $0.kind == "播客" && $0.title == title && $0.legacyEntry == "RN0RgOeBXNE"
                && Set($0.documents.map(\.path)) == paths
                && Set($0.documents.map(\.tab)) == ["note", "speech", "transcript"]
        }) else { throw Failure("未能从三份旧版 Markdown 载入 a16z 节目") }

        let (model, window) = try await openWorkspace(library)
        model.go(.library)
        model.open(article)
        let web = try await readyReader(window, title: article.title)
        for palette in AppPalette.allCases {
            prefs.palette = palette
            for width in Self.widths {
                let size = try await resize(window, web: web, palette: palette, width: width)
                for scene in ["note", "speech", "quote", "info"] {
                    let file = "a16z-\(palette.rawValue)-\(scene)-\(width)x940.png"
                    do {
                        if scene == "quote" {
                            try await showA16zQuote(web, hasTrack: article.track(library) != nil)
                        } else if scene == "info" {
                            try await showA16zInfo(web, window: window)
                        } else {
                            try await show(web, edition: scene, quote: nil, chapter: nil)
                        }
                        if scene == "note" {
                            guard try await web.evaluateJavaScript("""
                                (() => {
                                  const lead = document.querySelector('[data-episode-points-heading]')
                                  const wide = \(width) === 1440
                                  const tab = document.querySelector('.episode-group [aria-pressed=true]')
                                  return getComputedStyle(tab).fontWeight === '650' && !!lead && getComputedStyle(lead,'::before').content.includes('本期要点') &&
                                    lead.getBoundingClientRect().height > 0 &&
                                    document.querySelectorAll('#episode-rail .chapter-link').length === 7 &&
                                    [...document.querySelectorAll('#episode-rail .chapter-link')].every(button =>
                                      button.title && button.getAttribute('aria-label') &&
                                      (wide ? button.offsetWidth > 0 && button.lastElementChild.offsetHeight > 0 &&
                                        button.lastElementChild.offsetHeight <= 22 : !button.offsetWidth)) &&
                                    !!document.querySelector('.episode-topics')
                                })()
                                """) as? Bool == true else { throw Failure("未显示本期要点、目录或话题") }
                        }
                        try await save(window, size: size, to: root.appendingPathComponent(file), scale: 2)
                        print("window=\(window.windowNumber) \(file)")
                        if scene == "info" {
                            _ = try await web.evaluateJavaScript("document.querySelector('details#episode-info[open] > summary').click()")
                        }
                    } catch {
                        let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
                        throw Failure("\(file)：\(detail ?? error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func showA16zInfo(_ web: WKWebView, window: NSWindow) async throws {
        guard try await web.evaluateJavaScript("""
            !!document.querySelector('#subtitle-viewer[open] .cue.current time[datetime="PT109S"]') &&
            !!document.querySelector('details#episode-info:not([open])')
            """) as? Bool == true else { throw Failure("节目资料验收前应打开原话且收起资料") }
        var visited = Set<ObjectIdentifier>()
        func pressInfo(_ node: AnyObject) -> Bool {
            guard visited.insert(ObjectIdentifier(node)).inserted, !(node is WKWebView) else { return false }
            if node.accessibilityIdentifier?() == "reader.episode.info" {
                return node.accessibilityPerformPress?() == true
            }
            for child in node.accessibilityChildren?() ?? [] {
                if pressInfo(child as AnyObject) { return true }
            }
            if let view = node as? NSView {
                for subview in view.subviews where pressInfo(subview) { return true }
            }
            return false
        }
        guard let view = window.contentView, pressInfo(view) else { throw Failure("无法点击节目资料按钮") }
        try await waitFor("原话自动关闭且节目资料展开") {
            try await web.evaluateJavaScript("""
                !document.querySelector('#subtitle-viewer[open]') &&
                !!document.querySelector('details#episode-info[open] > dl')?.getClientRects().length
                """) as? Bool == true
        }
    }

    private func showA16zQuote(_ web: WKWebView, hasTrack: Bool) async throws {
        _ = try await web.callAsyncJavaScript("""
            const frame = () => new Promise(resolve => requestAnimationFrame(resolve))
            const visible = node => node && !!node.getClientRects().length &&
              getComputedStyle(node).visibility === 'visible' &&
              !node.closest('[hidden], .translation-hidden')
            if (episode.current !== 'speech') throw new Error('原话应从整理稿打开')
            const link = [...document.querySelectorAll('.quote-link[data-legacy="01:49"]')].find(visible)
            if (!link) throw new Error('找不到 01:49 的旧稿原话入口')
            link.scrollIntoView({block:'center', behavior:'instant'})
            link.click()
            await frame()
            const panel = document.querySelector('#subtitle-viewer[open]')
            const stamp = panel?.querySelector('.cue.current time[datetime="PT109S"]')
            const line = stamp?.closest('.cue.current')
            const body = stamp?.nextElementSibling
            if (!visible(stamp) || !visible(body) || !body.textContent.includes('three of the big four')) {
              throw new Error('旧稿原话未定位到 PT109S 的指定句子')
            }
            const title = panel.querySelector('#subtitle-title')
            if (!visible(title) || title.textContent.trim() !== '查看原话') {
              throw new Error('原话弹层缺少“查看原话”标题')
            }
            if (getComputedStyle(stamp).fontWeight !== '600') throw new Error('选中时间的字重应为 600')
            const clear = 'rgba(0, 0, 0, 0)'
            const lineStyle = getComputedStyle(line)
            const bodyStyle = getComputedStyle(body)
            if (bodyStyle.fontWeight !== '400' || [lineStyle, bodyStyle].some(style =>
                style.backgroundColor !== clear || style.backgroundImage !== 'none')) {
              throw new Error('PT109S 的原话正文应为字重 400 且无底色')
            }
            if (lineStyle.borderLeftWidth !== '2px' || lineStyle.borderLeftStyle !== 'solid' ||
                lineStyle.borderLeftColor === clear) throw new Error('选中原话缺少左侧色条')
            if ([lineStyle.borderTopWidth, lineStyle.borderRightWidth, lineStyle.borderBottomWidth,
                 bodyStyle.borderTopWidth, bodyStyle.borderRightWidth,
                 bodyStyle.borderBottomWidth, bodyStyle.borderLeftWidth]
                 .some(width => parseFloat(width) !== 0) ||
                 [bodyStyle,lineStyle].some(style => style.outlineStyle !== 'none' && parseFloat(style.outlineWidth) > 0) || lineStyle.boxShadow !== 'none' ||
                 bodyStyle.boxShadow !== 'none') throw new Error('选中原话不应有外框')
            const faces = await document.fonts.load('18px SparkKai','文楷')
            if (!faces.length || !faces.every(face => face.status === 'loaded') ||
                !getComputedStyle(document.body).fontFamily.includes('SparkKai') ||
                !bodyStyle.fontFamily.includes('SparkKai')) throw new Error('文楷未应用')
            const rootStyle = document.documentElement.style
            const previous = rootStyle.getPropertyValue('--body')
            try {
              rootStyle.setProperty('--body', 'system-ui')
              if (!getComputedStyle(body).fontFamily.startsWith('system-ui')) throw new Error('原话未跟随正文字体')
            } finally {
              rootStyle.setProperty('--body',previous)
            }
            if (Number(getComputedStyle(document.querySelector('main header h1')).fontWeight) < 650 ||
                getComputedStyle(title).fontWeight !== '600') throw new Error('标题字重不符')
            if (hasTrack && !visible(panel.querySelector('.episode-player'))) {
              throw new Error('有本地音轨的原话缺少播放器')
            }
            await document.fonts.ready
            await frame()
            await frame()
            return true
            """, arguments: ["hasTrack": hasTrack], in: nil, contentWorld: .page)
    }

    private func waitFor(_ label: String, _ check: () async throws -> Bool) async throws {
        for _ in 0..<100 {
            if try await check() { return }
            try await Task.sleep(for: .milliseconds(120))
        }
        throw Failure("等待超时：\(label)")
    }

    private func auditWindow() async throws -> NSWindow {
        var window: NSWindow?
        try await waitFor("NSWindow") {
            window = NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.windowNumber > 0 }
            return window != nil
        }
        guard let window else { throw Failure("缺少验收窗口") }
        return window
    }

    private func reader(in view: NSView) -> WKWebView? {
        guard !view.isHiddenOrHasHiddenAncestor, !view.visibleRect.isEmpty else { return nil }
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { self.reader(in: $0) }.first
    }

    private func readyReader(_ window: NSWindow, title: String) async throws -> WKWebView {
        var result: WKWebView?
        try await waitFor(title) {
            guard let content = window.contentView, let web = reader(in: content),
                  let heading = try? await web.evaluateJavaScript("""
                      typeof ready !== 'undefined' && ready && document.querySelector('#episode-nav')
                        ? document.querySelector('header h1')?.textContent : ''
                      """) as? String, heading == title else { return false }
            guard try await web.evaluateJavaScript("document.querySelector('.episode-player') === null") as? Bool == true else {
                throw Failure("阅读正文不应显示播放控件")
            }
            guard try await web.callAsyncJavaScript("""
                const faces = await document.fonts.load('18px SparkKai','正文')
                return faces.length > 0 && faces.every(face => face.status === 'loaded') &&
                    getComputedStyle(document.body).fontFamily.includes('SparkKai')
                """, arguments: [:], in: nil, contentWorld: .page) as? Bool == true
            else { throw Failure("默认正文必须加载文楷") }
            result = web
            return true
        }
        guard let result else { throw Failure("找不到播客阅读器") }
        return result
    }

    private func show(_ web: WKWebView, edition: String, quote: Fixture?, chapter: String?) async throws {
        let args: [String: Any] = [
            "edition": edition,
            "quote": quote?.quote ?? "",
            "translation": quote?.translation ?? "",
            "chapter": chapter ?? ""
        ]
        _ = try await web.callAsyncJavaScript("""
            const visible = node => node && !!node.getClientRects().length &&
              !node.closest('[hidden], .translation-hidden')
            document.querySelector('#subtitle-viewer[open]')?.close()
            const tab = edition === 'transcript' ? document.querySelector('#legacy-source') :
              document.querySelector('#episode-nav [data-edition="' + edition + '"]')
            if (!visible(tab)) throw new Error('找不到可见文稿入口 ' + edition)
            if (episode.current !== edition) tab.click()
            if (episode.current !== edition ||
                (edition !== 'transcript' && tab.getAttribute('aria-pressed') !== 'true') ||
                ![...document.querySelectorAll('article p')].some(visible)) {
              throw new Error('文稿未切换或正文不可见 ' + edition)
            }
            window.scrollTo({ top: 0, behavior: 'instant' })
            if (chapter) {
              const heading = [...document.querySelectorAll('article h3')]
                .find(node => visible(node) && node.textContent.trim() === chapter)
              if (!heading) throw new Error('找不到原型章节 ' + chapter)
              if (heading.getBoundingClientRect().top > episode.height()) {
                heading.scrollIntoView({block:'start', behavior:'instant'})
              }
            }
            if (quote) {
              const matches = [...document.querySelectorAll('article blockquote.translated-zh')]
                .filter(node => visible(node) && node.textContent.trim() === translation)
              const paragraph = matches[0]
              if (matches.length !== 1 || !episode.verify ||
                  counterparts.get(paragraph)?.textContent.trim() !== quote) {
                throw new Error('缺少唯一的双语正文段落')
              }
              const rect = paragraph.getBoundingClientRect()
              if (rect.top < episode.height() || rect.bottom > innerHeight) {
                paragraph.scrollIntoView({block:'center', behavior:'instant'})
              }
              const link = counterparts.get(paragraph).previousElementSibling.querySelector('.quote-link')
              if(!visible(link)) throw new Error('缺少段落原话入口')
              link.click()
              for(let i=0;i<60 && !visible(document.querySelector('.episode-player-jump'));i++)
                await new Promise(resolve=>setTimeout(resolve,40))
              if(!visible(document.querySelector('.episode-player-jump'))) throw new Error('缺少原话音轨定位')

              document.querySelector('.episode-player-jump').click()
              for(let i=0;i<60 && document.querySelector('.episode-player-elapsed').textContent!=='19:12';i++)
                await new Promise(resolve=>setTimeout(resolve,40))
              if(document.querySelector('.episode-player-elapsed').textContent!=='19:12')
                throw new Error('定位按钮未更新到 19:12')
              const dialog = document.querySelector('#subtitle-viewer[open]')
              const emphasis = getComputedStyle(dialog.querySelector('.cue.current'))
              if(emphasis.borderRadius!=='0px' || emphasis.borderLeftWidth!=='2px' ||
                  emphasis.backgroundColor!=='rgba(0, 0, 0, 0)' || getComputedStyle(dialog).borderRadius!=='0px')
                throw new Error('原话应透明且仅有左侧色条')
              const cue = dialog?.querySelector('.cue.current time[datetime="PT1152S"]')
              if (!visible(dialog) || !visible(cue) ||
                  dialog.matches(':modal') === document.documentElement.classList.contains('episode-wide') ||
                  dialog.querySelector('#subtitle-title')?.textContent !== '查看原话' ||
                  cue.nextElementSibling?.textContent !== quote) {
                throw new Error('字幕层未定位到 19:12 的对应原话')
              }
             } else if (document.querySelector('#subtitle-viewer[open],.episode-player')) {
              throw new Error('截图前字幕层仍打开')
            }
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
            return true
            """, arguments: args, in: nil, contentWorld: .page)
    }

    private func save(_ window: NSWindow, size: NSSize, to file: URL, scale: Int = 1) async throws {
        guard window.isVisible, window.windowNumber > 0, let content = window.contentView else {
            throw Failure("验收窗口不可见")
        }
        content.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let own = try await SCShareableContent.currentProcess
        guard let target = own.windows.first(where:{ Int($0.windowID) == window.windowNumber }) else {
            throw Failure("未找到本进程验收窗口")
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let config = SCStreamConfiguration()
        config.width = Int(size.width) * scale
        config.height = Int(size.height) * scale
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image = try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
        guard image.width == config.width, image.height == config.height else {
            throw Failure("实窗截图尺寸错误：\(image.width)×\(image.height)")
        }
        guard let png = NSBitmapImageRep(cgImage:image).representation(using:.png, properties:[:]) else {
            throw Failure("无法编码窗口图像")
        }
        try png.write(to:file,options:.withoutOverwriting)
        print("native-window",file.lastPathComponent)
    }
}
#endif
