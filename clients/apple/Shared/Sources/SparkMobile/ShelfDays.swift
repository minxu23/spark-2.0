import Foundation
import SparkCore

/// The rows of one day, or of one month when it is longer ago.
public struct ShelfDays: Identifiable {
    /// The same for the same day, also after a list was read again.
    public let id: String
    public let title: String
    public internal(set) var items: [ShelfItem]

    /// The rows keep their order. Days of the last week stand alone and earlier ones by month.
    public static func of(_ items: [ShelfItem], now: Date = .now, calendar: Calendar = .current, moment: (ShelfItem) -> Int) -> [ShelfDays] {
        let today = calendar.startOfDay(for: now), week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        var days = [ShelfDays](), known = [String: Int](), last: (from: Date, to: Date, place: Int)?
        for item in items {
            let date = Date(timeIntervalSince1970: Double(moment(item)))
            // Neighbours are mostly of the same day, and a calendar is slow.
            if let last, date >= last.from, date < last.to { days[last.place].items.append(item); continue }
            let isRecent = date >= week, part = calendar.dateInterval(of: isRecent ? .day : .month, for: date)!
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            let id = isRecent ? "\(parts.year!)-\(parts.month!)-\(parts.day!)" : "\(parts.year!)-\(parts.month!)"
            let place = known[id] ?? days.count
            if place == days.count {
                known[id] = place
                days.append(ShelfDays(id: id, title: isRecent ? title(of: date, today, calendar) : "\(parts.year!) 年 \(parts.month!) 月", items: []))
            }
            days[place].items.append(item)
            // The month in which the week begins ends there.
            last = (part.start, isRecent ? part.end : min(part.end, week), place)
        }
        return days
    }

    private static func title(of date: Date, _ today: Date, _ calendar: Calendar) -> String {
        let day = calendar.dateComponents([.month, .day, .weekday], from: date)
        let name = "\(day.month!) 月 \(day.day!) 日 周" + ["日", "一", "二", "三", "四", "五", "六"][day.weekday! - 1]
        switch calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: date)).day {
        case 0: return "今天，" + name
        case -1: return "昨天，" + name
        default: return name
        }
    }
}
