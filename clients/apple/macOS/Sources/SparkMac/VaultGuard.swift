import AppKit
import SwiftUI

/// Locks the vault of a window wherever the reader is in it: after ten minutes without use, when the Mac sleeps or its
/// screen is locked, when another user takes over, and when the library or the window goes.
struct VaultGuard: ViewModifier {
    let session: VaultSession?

    func body(content: Content) -> some View {
        content
            .task(id: session.map(ObjectIdentifier.init)) {
                guard let session else { return }
                defer { session.lock() }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    session.lockIfIdle()
                }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in session?.lock() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in session?.lock() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in session?.lock() }
            .onReceive(DistributedNotificationCenter.default().publisher(for: .init("com.apple.screenIsLocked"))) { _ in session?.lock() }
    }
}
