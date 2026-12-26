import Foundation

extension Date {
    /// When something was synced last, in as few words as a row has room for: 今天 20:45, 昨天 20:45, 12 月 3 日.
    public var syncWords: String { syncWords(now: Date()) }

    func syncWords(now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: self), time = String(format: "%d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(self, inSameDayAs: now) { return "今天 " + time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(self, inSameDayAs: yesterday) { return "昨天 " + time }
        let day = "\(parts.month ?? 0) 月 \(parts.day ?? 0) 日"
        return parts.year == calendar.component(.year, from: now) ? day : "\(parts.year ?? 0) 年 " + day
    }
}
