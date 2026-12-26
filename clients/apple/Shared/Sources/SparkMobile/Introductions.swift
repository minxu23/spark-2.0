import Foundation

/// What was written by hand about a meeting or a programme. It lies in the library, beside the articles.
public struct Introduction: Sendable, Equatable, Decodable {
    public var about = "", topics = ""
    /// When and where a meeting was held, in words. The day it began is `2026-10-12`, where somebody knows it.
    public var held = "", start = "", place = "", focus = ""

    private enum CodingKeys: String, CodingKey { case about = "介绍", topics = "近期话题", held = "会期", start = "开始", place = "地点", focus = "重点" }

    public init(about: String = "", topics: String = "", held: String = "", start: String = "", place: String = "", focus: String = "") {
        (self.about, self.topics, self.held, self.start, self.place, self.focus) = (about, topics, held, start, place, focus)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { ((try? values.decodeIfPresent(String.self, forKey: key)) ?? nil) ?? "" }
        self.init(about: text(.about), topics: text(.topics), held: text(.held), start: text(.start), place: text(.place), focus: text(.focus))
    }
}

struct Introductions: Decodable {
    static let file = "播客和会议介绍.json"
    var shows = [String: Introduction](), meetings = [String: Introduction]()
    private enum CodingKeys: String, CodingKey { case shows = "节目", meetings = "会议" }

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        shows = ((try? values.decodeIfPresent([String: Introduction].self, forKey: .shows)) ?? nil) ?? [:]
        meetings = ((try? values.decodeIfPresent([String: Introduction].self, forKey: .meetings)) ?? nil) ?? [:]
    }

    static func read(_ folder: URL) -> Introductions {
        (try? Data(contentsOf: folder.appending(path: file))).flatMap { try? JSONDecoder().decode(Introductions.self, from: $0) } ?? Introductions()
    }
}

extension Gathering {
    /// The paragraph of the card on its own page has so many characters at most.
    public static let most = 50

    /// A date in the name, for a meeting of which only the month is known.
    private var namedYear: Int? { name.firstMatch(of: /(?:^|\D)(20\d\d)(?!\d)/).flatMap { Int($0.1) } }
    private var beganYear: Int? { Int(introduction.start.prefix(4)) ?? namedYear }

    /// When a meeting was held, never when its videos came. Empty where nobody knows. The year is said when it is not this one.
    public func held(now: Date = Date(), calendar: Calendar = .current) -> String {
        guard !introduction.held.isEmpty else { return "" }
        guard let year = beganYear, year != calendar.component(.year, from: now) else { return introduction.held }
        return "\(year)年" + introduction.held
    }

    /// Where a meeting stands among the others: the later the larger.
    var heldOrder: Int {
        let parts = introduction.start.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3 { return parts[0] * 10000 + parts[1] * 100 + parts[2] }
        guard let month = introduction.held.firstMatch(of: /^(\d{1,2})月/).flatMap({ Int($0.1) }), let year = namedYear else {
            let value = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(last)))
            return (value.year ?? 0) * 10000 + (value.month ?? 0) * 100 + (value.day ?? 0)
        }
        return year * 10000 + month * 100
    }

    /// Whole sentences only, the first that are given up standing first. What must stay is never given up.
    private static func fitted(_ sentences: [(text: String, rank: Int)]) -> String {
        var kept = sentences.filter { !$0.text.isEmpty }
        while kept.reduce(0, { $0 + $1.text.count }) > most, let drop = kept.filter({ $0.rank > 0 }).max(by: { $0.rank < $1.rank }) {
            kept.removeAll { $0.rank == drop.rank }
        }
        return kept.map(\.text).joined()
    }

    /// Who makes it, what the latest issues speak of, and when the latest came. Short videos do not count.
    public func showWords(now: Date = Date(), calendar: Calendar = .current) -> String {
        var date = ""
        if let latest = talks.first {
            let value = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(latest.moment)))
            let year = value.year == calendar.component(.year, from: now) ? "" : "\(value.year ?? 0)年"
            date = "最新一期发布于\(year)\(value.month ?? 0)月\(value.day ?? 0)日。"
        }
        return Self.fitted([(introduction.about, 1), (introduction.topics, 2), (date, 0)])
    }

    /// What it is, when and where, how many talks, and what it was about.
    public func meetingWords(now: Date = Date(), calendar: Calendar = .current) -> String {
        let when = held(now: now, calendar: calendar) + introduction.place
        let lead = [introduction.about, when].filter { !$0.isEmpty }.joined(separator: "，")
        let count = "收录\(talks.count)个议题。"
        let focus = talks.count > 1 ? introduction.focus.isEmpty ? about : introduction.focus : ""
        let whole = lead.isEmpty ? count : "\(lead)，\(count)"
        if whole.count + focus.count <= Self.most { return whole + focus }
        if whole.count <= Self.most { return whole }
        // Without the words about it, when and how many still stand.
        return when.isEmpty ? count : "\(when)，\(count)"
    }
}
