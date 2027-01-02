import Foundation
import Testing
@testable import SparkMobile

struct MorningReminderTests {
    @Test func previewIsNeverConsent() throws {
        var settings = MorningPreferences()
        settings.subjects = ["保留原设置"]
        #expect(!settings.reminder)
        #expect(settings.reminderTime == nil)
        let data = try JSONEncoder().encode(settings)
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["reminder"] = true
        let restored = try JSONDecoder().decode(MorningPreferences.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(restored == settings)
        #expect(restored.reminderTime == nil)
        settings.reminder = true
        let saved = try JSONDecoder().decode(MorningPreferences.self, from: JSONEncoder().encode(settings))
        #expect(saved.reminder)
        #expect(saved.reminderTime == DateComponents(hour: 7, minute: 30))
    }

    @Test func frequencyAndCancellation() {
        var settings = MorningPreferences()
        settings.reminder = true
        settings.frequency = "每周"
        #expect(settings.reminderTime == DateComponents(hour: 7, minute: 30, weekday: 2))
        settings.frequency = "手动"
        #expect(settings.reminderTime == nil)
        settings.frequency = "未知"
        #expect(settings.reminderTime == nil)
        settings.frequency = "每日"
        #expect(settings.reminderTime?.weekday == nil)
        settings.reminder = false
        #expect(settings.reminderTime == nil)
    }

    @Test func quietBoundaries() throws {
        var settings = MorningPreferences()
        settings.reminder = true
        let start = settings.startQuiet
        let end = settings.endQuiet
        settings.time = start
        #expect(settings.reminderTime == nil)
        settings.time = try #require(Calendar.current.date(bySettingHour: 1, minute: 0, second: 0, of: start))
        #expect(settings.reminderTime == nil)
        settings.time = end
        #expect(settings.reminderTime == DateComponents(hour: 7, minute: 0))
        settings.startQuiet = end
        settings.endQuiet = start
        #expect(settings.reminderTime == nil)
        settings.time = start
        #expect(settings.reminderTime != nil)
        settings.endQuiet = end
        #expect(settings.reminderTime != nil)
    }

    @Test func saysWhenItReminds() {
        var settings = MorningPreferences()
        #expect(settings.reminderWords == "每日07:30提醒。")
        settings.frequency = "每周"
        #expect(settings.reminderWords == "每周一07:30提醒。")
        settings.endQuiet = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: .now)!
        #expect(settings.reminderWords.contains("免打扰"))
        settings.frequency = "手动"
        #expect(settings.reminderWords.contains("手动"))
        #expect(!settings.reminder)
    }
}

@Test func aSpanWrittenEitherWayIsRead() {
    #expect(ReviewLead.zhSpan("2026-06-05到2026-10-27") == "2026年6月5日至2026年10月27日")
    #expect(ReviewLead.zhSpan("2026-06-05 到 2026-10-27") == "2026年6月5日至2026年10月27日")
}
