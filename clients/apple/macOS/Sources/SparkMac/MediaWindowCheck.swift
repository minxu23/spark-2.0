import AppKit
import ScreenCaptureKit

/// Opt-in Beta check. Only a disposable home, its copied library and this process's own window.
@MainActor enum MediaWindowCheck {
    static let requested = CommandLine.arguments.contains("--verify-media-shelves")
    private enum Failure: Error { case isolation, library, window, capture }
    static func run(_ session: LibrarySession, prefs: ReaderPreferences) async {
        do {
            let env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser
            guard let path = env["HOME"], path == env["CFFIXED_USER_HOME"], home.path == NSHomeDirectory(),
                  path == "/private/tmp/" + home.lastPathComponent,
                  home.path == path || home.path == "/tmp/" + home.lastPathComponent,
                  home.lastPathComponent.hasPrefix("spark-media-check-"),
                  env["SPARK_NO_BROWSER"] == "1", home.resolvingSymlinksInPath().path == home.path else { throw Failure.isolation }
            let folder = home.appendingPathComponent("Spark", isDirectory:true)
            let out = home.appendingPathComponent("screens", isDirectory:true)
            guard folder.resolvingSymlinksInPath().path == folder.path,
                  !FileManager.default.fileExists(atPath:out.path) else { throw Failure.isolation }
            if CommandLine.arguments.contains("--check-library-startup") {
                guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { throw Failure.window }
                session.searchRoot = home
                let location = try LibraryLocation(folder)
                let start = ContinuousClock.now
                session.inspect(folder, expected: location)
                var first: Duration?, ready: Duration?
                while start.duration(to: .now) < .seconds(120) {
                    try await Task.sleep(for: .milliseconds(4))
                    if case .failure = session.phase { throw Failure.library }
                    if first == nil, session.opening?.isEmpty == false {
                        guard session.workspace.local == nil else { throw Failure.library }
                        window.displayIfNeeded()
                        first = start.duration(to: .now)
                    }
                    if let library = session.workspace.local {
                        if ready == nil {
                            window.displayIfNeeded()
                            ready = start.duration(to: .now)
                        }
                        if let index = library.index, let ready {
                            guard library.location == location, !library.articles.isEmpty else { throw Failure.library }
                            print("Startup check passed", "first", first ?? ready, "ready", ready,
                                  "indexed", start.duration(to: .now), "articles", library.articles.count,
                                  "pageReuse", library.reused, "indexReuse", index.reused)
                            exit(0)
                        }
                    }
                }
                throw Failure.library
            }
            try FileManager.default.createDirectory(at:out,withIntermediateDirectories:false)
            try await Task.sleep(for:.milliseconds(700))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { throw Failure.window }
            session.inspect(folder)
            for _ in 0..<400 {
                if case .confirm = session.phase { session.confirm() }
                if case .failure = session.phase { throw Failure.library }
                if !session.busy && session.workspace.isLocal { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            let ws = session.workspace
            guard ws.local?.location == (try LibraryLocation(folder)),
                  let podcast = ws.articles.first(where: { $0.kind == "播客" && $0.showName.lowercased().contains("a16z") }),
                  let meeting = ws.articles.first(where: { $0.kind == "会议" && !$0.isMeetingSummary })
                  else { throw Failure.library }
            func capture(_ name:String, sheet:Bool = false) async throws {
                try await Task.sleep(for:.milliseconds(750))
                guard let surface = sheet ? window.attachedSheet : window else { throw Failure.window }
                guard let view = surface.contentView else { throw Failure.window }
                let size = window.contentView?.bounds.size ?? view.bounds.size
                var png: Data?
                for _ in 0..<3 {
                    let windows = try await SCShareableContent.currentProcess.windows
                    if let target = windows.first(where: { Int($0.windowID) == surface.windowNumber }) {
                        let config = SCStreamConfiguration()
                        config.width = Int(size.width)
                        config.height = Int(size.height)
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true
                        if let image = try? await SCScreenshotManager.captureImage(
                            contentFilter: SCContentFilter(desktopIndependentWindow:target), configuration:config) {
                            png = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
                            break
                        }
                    }
                    try await Task.sleep(for:.milliseconds(400))
                }
                if png == nil, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    print("AppKit window content",name)
                    view.cacheDisplay(in:view.bounds,to:rep)
                    png = rep.representation(using:.png,properties:[:])
                }
                guard let data = png else { throw Failure.capture }
                try data.write(to:out.appendingPathComponent(name + ".png"), options:.withoutOverwriting)
            }
            ws.go(.library)
            ws.libraryScope = "会议"
            ws.catalog.reset()
            ws.catalog.view.mode = "首页"
            try await capture("会议-无续读")
            // Exercise real resume paths in the disposable library, without inventing media files.
            for article in [podcast,meeting] {
                ws.libraryScope = article.kind
                ws.open(article)
                ws.recordSpot(article, .init(part:0,block:1,percent:12))
                ws.back()
                guard ws.selected == nil, ws.savedSpots[article.id]?.canResume == true else { throw Failure.library }
            }
            for (palette,width) in [(AppPalette.cloud,1440),(.cloud,900),(.pine,1260),(.forest,1260),(.ocean,1260)] {
                prefs.palette = palette
                window.setContentSize(.init(width:CGFloat(width),height:width == 1440 ? 940:820))
                window.center()
                for kind in ["播客","会议"] {
                    ws.libraryScope = kind
                    ws.catalog.reset()
                    let prefix = "\(palette.rawValue)-\(width)-\(kind)-"
                    let modes = kind == "播客" ? ["首页","单集","节目"] : ["首页","封面","年表","目录","演讲"]
                    for mode in modes {
                        ws.catalog.view.mode = mode
                        try await capture(prefix+mode)
                    }
                    ws.catalog.drill(kind == "播客" ? podcast.showName : meeting.edition,workspace:ws)
                    try await capture(prefix+"详情")
                    let first = kind == "播客" ? podcast : meeting
                    let group = ws.categoryItems.filter {
                        kind == "播客" ? $0.showName == podcast.showName : $0.edition == meeting.edition
                    }
                    ws.catalog.preview(first, in: [first] + group.filter { $0.id != first.id })
                    try await capture(prefix+"速读",sheet:true)
                    ws.catalog.quickReadID = nil
                    try await Task.sleep(for:.milliseconds(450))
                    ws.catalog.back(ws)
                    guard ws.catalog.view.mode == modes.last else { throw Failure.library }
                    if kind == "播客" {
                        ws.catalog.directory = true
                        try await capture(prefix+"管理")
                        ws.catalog.directory = false
                        try await Task.sleep(for:.milliseconds(450))
                    }
                }
            }
            print("Media window check passed")
            exit(0)
        } catch { print("Media window check failed",error); exit(1) }
    }
}
