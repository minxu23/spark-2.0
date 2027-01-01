import Foundation
import SparkMobile
import SwiftUI
@preconcurrency import UserNotifications

/// The daily or weekly reminder to look at 「今天」, with the same choices and the same quiet hours as on the phone.
/// Each device reminds by itself, so the choices stay on this Mac. It starts no check and calls no model.
@MainActor @Observable final class TrackingReminder {
    private(set) var settings = MorningPreferences()
    private(set) var message = ""
    private(set) var requesting = false
    private let key: String
    private let defaults: UserDefaults
    /// Nil in checks and tests, which must not reach the notification center. It also ends a program without a bundle.
    private let center: UNUserNotificationCenter?
    private let identifier = "spark.tracking.reminder"
    private var pending: Task<Void, Never>?
    private static let denied = "未获得通知权限。请在系统设置中允许 Spark 发送通知，再开启提醒。"

    init(space: String, defaults: UserDefaults, notifies: Bool) {
        (key, self.defaults) = ("Spark.Tracking.Reminder." + space, defaults)
        center = notifies && Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
        if let bytes = defaults.data(forKey: key), let known = try? JSONDecoder().decode(MorningPreferences.self, from: bytes) { settings = known }
        // There is one reminder for the app. It follows the library that was opened last.
        schedule()
    }

    func change(_ work: (inout MorningPreferences) -> Void) {
        var new = settings
        work(&new)
        guard new != settings, let bytes = try? JSONEncoder().encode(new) else { return }
        defaults.set(bytes, forKey: key)
        settings = new
        message = ""
        schedule()
    }

    func turn(on: Bool) {
        guard on else { change { $0.reminder = false }; return }
        guard let center, !requesting else { return }
        requesting = true
        Task {
            defer { requesting = false }
            do {
                if try await center.requestAuthorization(options: [.alert, .sound]) { change { $0.reminder = true } } else { message = Self.denied }
            } catch { message = Self.denied }
        }
    }

    private func schedule() {
        guard let center else { return }
        let before = pending, identifier = identifier, time = settings.reminderTime
        before?.cancel()
        pending = Task {
            // One that is still being added would come back after it was removed.
            await before?.value
            guard !Task.isCancelled else { return }
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            guard let time else { return }
            let content = UNMutableNotificationContent()
            content.title = "Spark"
            content.body = "到检查时间了，打开 Spark 看看吧。"
            content.sound = .default
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: true)))
            } catch { if !Task.isCancelled { message = "无法安排本机提醒，请重新开启。" } }
        }
    }
}

struct TrackingReminderForm: View {
    let reminder: TrackingReminder

    private func bound<Value>(_ path: WritableKeyPath<MorningPreferences, Value>) -> Binding<Value> {
        Binding { reminder.settings[keyPath: path] } set: { value in reminder.change { $0[keyPath: path] = value } }
    }

    var body: some View {
        DisclosureGroup("跟踪提醒") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("检查频率", selection: bound(\.frequency)) { ForEach(["手动", "每日", "每周"], id: \.self) { Text($0) } }.pickerStyle(.segmented).fixedSize()
                if reminder.settings.frequency != "手动" { DatePicker("检查时刻", selection: bound(\.time), displayedComponents: .hourAndMinute).fixedSize() }
                Toggle("系统提醒", isOn: Binding { reminder.settings.reminder } set: { reminder.turn(on: $0) }).disabled(reminder.requesting)
                    .accessibilityIdentifier("tracking.reminder")
                if reminder.settings.reminder {
                    DatePicker("免打扰开始", selection: bound(\.startQuiet), displayedComponents: .hourAndMinute).fixedSize()
                    DatePicker("免打扰结束", selection: bound(\.endQuiet), displayedComponents: .hourAndMinute).fixedSize()
                    Text(reminder.settings.reminderWords).font(.caption).foregroundStyle(.secondary)
                }
                Text("每周固定在周一。Spark 打开时会自动核对新资料，提醒只是请您来看。").font(.caption).foregroundStyle(.secondary)
                if !reminder.message.isEmpty { Text(reminder.message).foregroundStyle(.secondary) }
            }.padding(.vertical, 8)
        }
    }
}
