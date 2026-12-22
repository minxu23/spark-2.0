import AppKit
import SwiftUI
import Testing
@testable import SparkMac

/// Hosts a page and works through its laid-out controls. SwiftUI omits accessibility nodes inside
/// scroll documents in this harness, so the anchors from `publicSceneIdentifier` locate them.
@MainActor
final class PublicSceneWindow {
    let window: NSWindow
    private let host: NSView

    init(_ view: some View, size: CGSize? = nil) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.environment(ReaderPreferences(defaults: nil))
            .environment(\.publicSnapshotIdentifiers, true).frame(width: size?.width, height: size?.height))
        self.host = host
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size ?? host.fittingSize), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window.close() }

    /// The page, or the sheet in front of it.
    var content: NSView { (window.attachedSheet ?? window).contentView! }

    private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

    func anchor(_ marker: String) -> PublicSceneAnchorView? {
        content.layoutSubtreeIfNeeded()
        return views(content).compactMap { $0 as? PublicSceneAnchorView }.first { $0.identifier?.rawValue == marker }
    }

    func field(_ placeholder: String) -> NSTextField? {
        views(content).compactMap { $0 as? NSTextField }.first { $0.placeholderString == placeholder }
    }

    func wait(_ what: String, _ ready: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("等不到 \(what)")
        throw CancellationError()
    }

    func press(_ marker: String) async throws {
        try await wait(marker) { anchor(marker)?.isEnabled == true }
        let view = try #require(anchor(marker))
        view.scrollToVisible(view.bounds)
        try await Task.sleep(for: .milliseconds(150))
        let area = view.convert(view.bounds, to: nil), target = try #require(view.window)
        let point = CGPoint(x: min(area.midX, area.minX + 10), y: area.midY)
        try #require(content.bounds.contains(content.convert(point, from: nil)), "控件不在可见范围内")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            target.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
    }

    /// Presses again when nothing happened. Simulated clicks can get lost while the whole test run starts up.
    func press(_ marker: String, until done: () async -> Bool) async throws {
        for _ in 0..<5 {
            try await press(marker)
            for _ in 0..<40 {
                if await done() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        Issue.record("点击没有生效 \(marker)")
        throw CancellationError()
    }

    func type(_ text: String, into placeholder: String) async throws {
        try await wait(placeholder) { field(placeholder) != nil }
        let field = try #require(field(placeholder)), target = try #require(field.window)
        target.makeFirstResponder(field)
        try #require(field.currentEditor() as? NSTextView).insertText(text, replacementRange: NSRange(location: 0, length: 0))
        target.makeFirstResponder(nil)
    }

    func capture(_ file: URL, bottom: Bool = false) async throws {
        try await Task.sleep(for: .milliseconds(300))
        if bottom, let document = views(host).compactMap({ $0 as? NSScrollView }).first?.documentView {
            document.scroll(CGPoint(x: 0, y: document.isFlipped ? document.bounds.height : 0))
            try await Task.sleep(for: .milliseconds(200))
        }
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try #require(image.representation(using: .png, properties: [:])).write(to: file)
    }
}
