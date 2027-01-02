import Foundation

/// After YouTube asks for a sign-in or limits this device, every episode that needs captions from it waits together,
/// each time longer. Nothing else waits: words that are there already are worked on as ever.
public struct YouTubePause: Codable, Sendable, Equatable {
    /// So many tries in a row were refused.
    var times: Int
    /// When the next try is due.
    public internal(set) var until: Date
    /// The person wants no further try without being asked.
    public internal(set) var isStopped = false
    var isLimited: Bool
    /// A change of network already brought one try within this pause.
    var usedEarly = false

    static let waits: [TimeInterval] = [120, 300, 900, 1800, 3600, 7200, 14400]

    /// What follows a refusal. One that comes long after the last begins anew.
    static func after(_ earlier: YouTubePause?, isLimited: Bool, now: Date = .now) -> YouTubePause {
        let times = earlier.map { now.timeIntervalSince($0.until) > 43_200 ? 1 : $0.times + 1 } ?? 1
        return YouTubePause(times: times, until: now + waits[min(times, waits.count) - 1], isLimited: isLimited)
    }

    func holds(at now: Date = .now) -> Bool { isStopped || now < until }

    public var words: String {
        let cause = isLimited ? "YouTube 暂时限流" : "YouTube 暂时要求登录验证"
        if isStopped { return cause + "，取字幕已停下，点「现在重试」才再试" }
        guard holds() else { return cause + "，取字幕马上再试" }
        return cause + "，取字幕已暂停，" + (Calendar.current.isDateInToday(until) ? "" : "明天") + Self.clock(until) + " 再试"
    }

    private static func clock(_ date: Date) -> String {
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }
}
