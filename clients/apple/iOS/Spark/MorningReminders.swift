import Observation
import SparkMobile
import UserNotifications

/// A single device schedule, shared by Today and the research settings sheet.
@MainActor @Observable final class MorningReminders {
    static let shared = MorningReminders()
    private(set) var message: String?
    private(set) var requesting = false

    #if targetEnvironment(simulator)
    // The synthetic walkthrough must never contact the notification center.
    func refresh(_ session: MobileSession) {}
    func update(_ store: MorningStore) {}
    #else
    private let identifier = "spark.morning.local-check"
    private let center = UNUserNotificationCenter.current()
    private weak var session: MobileSession?
    private var owner: MorningStore?
    private var pending: Task<Void, Never>?
    private var permission: Task<Void, Never>?
    private let denied = "未获得通知权限。请在系统设置中允许 Spark 发送通知，再开启提醒。"

    private func currentStore() -> MorningStore? {
        guard let session, let connection = session.current, !session.restoring, !session.isExpired else { return nil }
        return MorningStore.open(in: session, for: connection)
    }

    func refresh(_ session: MobileSession) {
        if self.session !== session {
            self.session = session
            observeIdentity(session)
        }
        let store = currentStore()
        if owner !== store {
            permission?.cancel()
            requesting = false
            message = nil
            owner = store
        }
        reconcile()
    }

    // Keep watching when neither settings nor Today is on screen.
    private func observeIdentity(_ session: MobileSession) {
        withObservationTracking {
            _ = session.current
            _ = session.connection
            _ = session.restoring
            _ = session.isExpired
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.session === session else { return }
                self.observeIdentity(session)
                self.refresh(session)
            }
        }
    }

    func setEnabled(_ enabled: Bool, for store: MorningStore) {
        guard owner === store, currentStore() === store, store.loaded else { return }
        permission?.cancel()
        message = nil
        requesting = enabled
        guard enabled else {
            store.value.reminder = false
            cancel()
            return
        }
        permission = Task {
            defer { if !Task.isCancelled { requesting = false } }
            guard !Task.isCancelled, currentStore() === store else { return }
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound])
                guard !Task.isCancelled, owner === store, currentStore() === store else { return }
                guard granted else { message = denied; return }
                store.value.reminder = true
                reconcile()
            } catch {
                if !Task.isCancelled { message = "无法请求通知权限，请稍后重试。" }
            }
        }
    }

    func update(_ store: MorningStore) {
        guard owner === store else { return }
        message = nil
        reconcile()
    }

    private func cancel() {
        pending?.cancel()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    private func reconcile() {
        cancel()
        let previous = pending
        // An in-flight add can finish after removal. Drain it before replacing the same ID.
        guard let store = owner, store.loaded, store.value.reminder else { return }
        pending = Task {
            await previous?.value
            guard !Task.isCancelled, currentStore() === store else { return }
            let settings = await center.notificationSettings()
            guard !Task.isCancelled, currentStore() === store else { return }
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                store.value.reminder = false
                message = denied
                return
            }
            guard let time = store.value.reminderTime else { return }
            let content = UNMutableNotificationContent()
            content.title = "Spark"
            content.body = "到检查时间了，打开 Spark 看看吧。"
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
                if Task.isCancelled || currentStore() !== store {
                    center.removePendingNotificationRequests(withIdentifiers: [identifier])
                } else { message = nil }
            } catch {
                guard !Task.isCancelled, currentStore() === store else { return }
                store.value.reminder = false
                message = "无法安排本机提醒，请重新开启。"
            }
        }
    }
    #endif
}
