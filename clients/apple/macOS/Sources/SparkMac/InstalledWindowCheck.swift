#if DEBUG
import AppKit
import SwiftUI
import ScreenCaptureKit

/// Exercise the installed MacLibraryWindow in a disposable home. No external windows or input events.
@MainActor
enum InstalledWindowCheck {
    private enum Failure: Error { case isolation, timeout, capture, route }
    static var requested: Bool { CommandLine.arguments.contains("--verify-installed-windows") }

    private static func waitForControl(_ id: String, in sheet: NSWindow, press: Bool = false) async throws {
        func ready(_ view: NSView) -> Bool {
            guard !view.isHiddenOrHasHiddenAncestor else { return false }
            if !view.visibleRect.isEmpty {
                if let button = view as? NSButton, button.accessibilityIdentifier() == id, button.isEnabled {
                    return !press || button.accessibilityPerformPress()
                }
                if !press && view.identifier?.rawValue == id { return true }
            }
            for child in view.subviews where ready(child) { return true }
            return false
        }
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            if let view = sheet.contentView, ready(view) { return }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        print("Missing review control", id)
        throw Failure.route
    }

    static func run(_ session: LibrarySession, prefs: ReaderPreferences) async {
        do {
            let env = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser
            guard let raw = env["HOME"], raw == env["CFFIXED_USER_HOME"],
                  raw == "/private/tmp/" + home.lastPathComponent,
                  home.path == raw || home.path == "/tmp/" + home.lastPathComponent,
                  home.path == NSHomeDirectory(),
                  home.lastPathComponent.hasPrefix("spark-ui-check-"), env["SPARK_NO_BROWSER"] == "1",
                  home.resolvingSymlinksInPath().path == home.path else { throw Failure.isolation }
            let folder = home.appendingPathComponent("Spark", isDirectory: true)
            let output = home.appendingPathComponent("screens", isDirectory: true)
            guard folder.resolvingSymlinksInPath().path == folder.path,
                  !FileManager.default.fileExists(atPath: output.path) else { throw Failure.isolation }
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            try await Task.sleep(for: .milliseconds(700))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
                else { throw Failure.capture }
            window.setContentSize(.init(width:1260,height:820))
            func capture(_ label: String) async throws {
                try await Task.sleep(for: .milliseconds(560))
                let current = window
                let windows = try await SCShareableContent.currentProcess.windows
                guard let target = windows.first(where: { Int($0.windowID) == current.windowNumber }),
                      let size = current.contentView?.bounds.size else { throw Failure.capture }
                let config = SCStreamConfiguration()
                config.width = Int(size.width)
                config.height = Int(size.height)
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow:target), configuration:config)
                guard let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
                    else { throw Failure.capture }
                try data.write(to:output.appendingPathComponent(label + ".png"), options:.withoutOverwriting)
            }
            try await capture("start")
            session.inspect(folder)
            for _ in 0..<400 {
                if case .confirm = session.phase { session.confirm() }
                if case .failure = session.phase { throw Failure.route }
                if !session.busy && session.workspace.isLocal { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            let model = session.workspace
            guard model.local?.location == (try LibraryLocation(folder)) else { throw Failure.timeout }
            model.go(.profile)
            for palette in AppPalette.allCases {
                prefs.palette = palette
                for width in [1260,680] {
                    window.setContentSize(.init(width:width,height:820))
                    try await capture("mine-\(palette.rawValue)-\(width)")
                }
            }
            prefs.palette = .cloud
            window.setContentSize(.init(width:1260,height:820))
            model.go(.today)
            try await capture("today")
            model.go(.library)
            for kind in Article.shelfTabs + Article.sidebarShelves {
                model.libraryScope = kind
                try await capture("shelf-" + kind)
            }
            if let item = model.local?.articles.first(where: { $0.kind == "播客" && $0.title.contains("Two Things") })
                ?? model.local?.articles.first(where: { $0.kind == "播客" }) {
                model.open(item)
                try await Task.sleep(for:.seconds(1))
                try await capture("reader")
            }
            model.go(.review)
            try await capture("review")
            func button(_ view:NSView, _ id:String) -> NSButton? {
                guard !view.isHiddenOrHasHiddenAncestor else { return nil }
                if let b = view as? NSButton, b.accessibilityIdentifier() == id { return b }
                for child in view.subviews {
                    if let b = button(child,id) { return b }
                }
                return nil
            }
            for id in ["jobs","sync","chapterBackfill","recent","local","contentUpdates","gettingStarted","publicSubscriptions","export","appearance","models","team.connect","localTasks"] {
                model.go(.today)
                try await Task.sleep(for:.milliseconds(220))
                model.go(.profile)
                model.profileTab = switch id {
                case "jobs","chapterBackfill","recent": .tasks
                case "contentUpdates","publicSubscriptions","localTasks": .subscriptions
                case "appearance","models": .preferences
                case "gettingStarted": .account
                default: .library
                }
                try await Task.sleep(for:.milliseconds(420))
                guard let content = window.contentView,
                      let row = button(content,"profile." + id), row.accessibilityPerformPress()
                    else { print("Missing route",id); throw Failure.route }
                try await capture(id)
                if let sheet = window.attachedSheet {
                    sheet.cancelOperation(nil)
                    try await Task.sleep(for:.milliseconds(400))
                    if window.attachedSheet != nil { print("Sheet still active",id); throw Failure.route }
                }
            }
            // Deliberately offline service identities. No requests leave this process.
            for role in ["member","owner"] {
                model.go(.today)
                let api = try ServiceConnection(address: "https://fixture.invalid",
                    token: String(repeating:"fixture_",count:4)) { _ in throw URLError(.notConnectedToInternet) }
                model.services = ["team","cloud"].map { kind in
                    ServiceLink(api:api, info:.init(version:1,workspace:kind,service:kind,
                        member:"验收成员", role:role, paired:false,episode:false,remaining:0))
                }
                try await Task.sleep(for:.milliseconds(240))
                for id in ["service.team", "service.cloud", "account.cloud"] {
                    model.go(.profile)
                    model.profileTab = id == "account.cloud" ? .account : .library
                    try await Task.sleep(for:.milliseconds(480))
                    if id == "service.team" { try await capture("mine-connected-" + role) }
                    guard let content = window.contentView,
                          let row = button(content,"profile." + id), row.accessibilityPerformPress()
                        else { print("Missing route",id); throw Failure.route }
                    try await capture(id + "-" + role)
                    model.go(.today)
                    try await Task.sleep(for:.milliseconds(240))
                }
            }
            if env["SPARK_LOCAL_PUBLIC_FIXTURE"] == "1" {
                struct Fixture: Decodable { let port: UInt16; let token: String; let reviewRef: String? }
                guard let line = readLine() else { throw Failure.isolation }
                let fixture = try JSONDecoder().decode(Fixture.self,from:Data(line.utf8))
                let api = try ServiceConnection(address:"http://127.0.0.1:\(fixture.port)",token:fixture.token)
                let info = try await api.capabilities()
                let page = try await api.publicationHistory()
                guard info.canPublish, page.items.count == 2, page.items.last?.withdrawn != 0 else { throw Failure.route }
                model.services = [ServiceLink(api:api,info:info)]
                if let ref = fixture.reviewRef {
                    guard let link = model.services.first, window.attachedSheet == nil else { throw Failure.route }
                    try await Task.sleep(for:.milliseconds(400))
                    let sheet = NSWindow(contentViewController: NSHostingController(
                        rootView: RemoteReview(link:link, origin:nil, initialRef:ref)))
                    window.beginSheet(sheet, completionHandler: { _ in })
                    try await waitForControl("review.locate.0", in: sheet, press: false)
                    try await capture("remote-review")
                    try await waitForControl("review.locate.0", in: sheet, press: true)
                    try await waitForControl("review.source.close", in: sheet)
                    try await waitForControl("review.focusedParagraph", in: sheet)
                    try await capture("remote-source")
                    window.endSheet(sheet)
                    try await Task.sleep(for:.milliseconds(500))
                }
                model.go(.profile)
                model.profileTab = .tasks
                try await Task.sleep(for:.milliseconds(600))
                guard let content = window.contentView, button(content,"profile.recent")?.accessibilityPerformPress() == true
                    else { throw Failure.route }
                try await Task.sleep(for:.milliseconds(550))
                guard button(content,"profile.public.history")?.accessibilityPerformPress() == true else {throw Failure.route}
                try await Task.sleep(for:.milliseconds(800))
                guard window.attachedSheet != nil else { throw Failure.capture }
                try await capture("published")

            }
            exit(0)
        } catch {
            print("Window verification stopped", error)
            exit(1)
        }
    }
}
#endif
