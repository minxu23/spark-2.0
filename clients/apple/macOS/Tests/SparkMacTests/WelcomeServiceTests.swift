import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor
struct WelcomeServiceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_WELCOME_UI"] == "1"))
    func welcomeOpensEachConnectionMethodWithoutALocalLibrary() async throws {
        _ = NSApplication.shared
        let session = LibrarySession(defaults: nil)
        let host = WelcomeView(session: session)
            .environment(ReaderPreferences(defaults: nil))
            .transformEnvironment(\.accessibilityEnabled) { $0 = true }
            .frame(width: 1000, height: 700)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: host)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        let routes = [("welcome.service.team", "设备配对码"), ("welcome.service.cloud", "访问令牌")]
        for (route, method) in routes {
            let entry = try await waitFor(route) { self.element(route, in: window) }
            try #require(entry.accessibilityPerformPress?() == true)
            let sheet = try await waitFor("资料与服务") { window.attachedSheet }
            _ = try await waitFor("HTTPS 服务地址") { self.element("HTTPS 服务地址", in: sheet) }
            _ = try await waitFor(method) { self.element(method, role: .textField, in: sheet) }
            #expect(session.workspace.local == nil)
            #expect(session.workspace.services.isEmpty)

            let close = try await waitFor("关闭") { self.element("关闭", role: .button, in: sheet) }
            try #require(close.accessibilityPerformPress?() == true)
            _ = try await waitFor("返回欢迎页") { window.attachedSheet == nil ? true : nil }
            #expect(session.phase == nil)
            #expect(session.workspace.services.isEmpty)
        }
    }

    private func waitFor<Value>(_ description: String, _ lookup: () -> Value?) async throws -> Value {
        for _ in 0..<50 {
            if let result = lookup() { return result }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(lookup(), Comment(rawValue: description))
    }

    private func element(_ name: String, role: NSAccessibility.Role? = nil, in window: NSWindow) -> AnyObject? {
        window.contentView?.layoutSubtreeIfNeeded()
        var visited = Set<ObjectIdentifier>()
        func find(_ node: AnyObject) -> AnyObject? {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            if role == nil || node.accessibilityRole?() == role {
                for property in ["accessibilityIdentifier", "accessibilityLabel", "accessibilityTitle", "accessibilityPlaceholderValue"] {
                    let selector = NSSelectorFromString(property)
                    guard let object = node as? NSObject, object.responds(to: selector),
                          let value = object.perform(selector)?.takeUnretainedValue() else { continue }
                    let title = (value as? NSAttributedString)?.string ?? (value as? String)
                    if title == name { return node }
                }
            }
            var children = (node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
            if let view = node as? NSView { children += view.subviews }
            if node.accessibilityRole?() == .scrollArea,
               let object = node as? NSObject {
                for property in ["accessibilityContents", "accessibilityVisibleChildren"] {
                    let selector = NSSelectorFromString(property)
                    if object.responds(to: selector),
                       let contents = object.perform(selector)?.takeUnretainedValue() as? [AnyObject] {
                        children += contents
                    }
                }
            }
            for child in children {
                if let match = find(child) { return match }
            }
            return nil
        }
        return find(window) ?? window.contentView.flatMap { find($0) }
    }
}
