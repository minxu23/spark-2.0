import Foundation
import Testing
@testable import SparkMac

@MainActor struct TrackingReminderTests {
    @Test func choicesStayWithTheLibrary() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("Reminder-\(UUID())")))
        let reminder = TrackingReminder(space: "one", defaults: defaults, notifies: false)
        #expect(!reminder.settings.reminder)
        reminder.change { $0.frequency = "每周" }
        // Without the system there is no permission, so it stays off.
        reminder.turn(on: true)
        #expect(!reminder.settings.reminder && !reminder.requesting)
        #expect(TrackingReminder(space: "one", defaults: defaults, notifies: false).settings.frequency == "每周")
        #expect(TrackingReminder(space: "two", defaults: defaults, notifies: false).settings.frequency == "每日")
    }
}
