import Foundation

/// Times in the same few words everywhere, whatever region and clock the device is set to:
/// 24 hours, and no blanks between numbers and Chinese words.
extension Date {
    /// 20:45
    public var clock: String { clock(in: .current) }

    /// 12月3日 20:45, with the year when that is another one.
    public var momentWords: String { day(from: Date(), in: .current) + " " + clock }

    /// When something was synced last: 今天 20:45, 昨天 20:45, 12月3日.
    public var syncWords: String { syncWords(now: Date()) }

    package func syncWords(now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(self, inSameDayAs: now) { return "今天 " + clock(in: calendar) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(self, inSameDayAs: yesterday) { return "昨天 " + clock(in: calendar) }
        return day(from: now, in: calendar)
    }

    private func clock(in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: self)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private func day(from now: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: self), day = "\(parts.month ?? 0)月\(parts.day ?? 0)日"
        return parts.year == calendar.component(.year, from: now) ? day : "\(parts.year ?? 0)年" + day
    }
}
