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
    /// Two names that one meeting came under: the one that is not shown, and the one it is shown under.
    var merged = [String: String]()
    private enum CodingKeys: String, CodingKey { case shows = "节目", meetings = "会议", merged = "合并" }

    init() {}
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        shows = ((try? values.decodeIfPresent([String: Introduction].self, forKey: .shows)) ?? nil) ?? [:]
        meetings = ((try? values.decodeIfPresent([String: Introduction].self, forKey: .meetings)) ?? nil) ?? [:]
        merged = ((try? values.decodeIfPresent([String: String].self, forKey: .merged)) ?? nil) ?? [:]
    }

    static func read(_ folder: URL) -> Introductions {
        (try? Data(contentsOf: folder.appending(path: file))).flatMap { try? JSONDecoder().decode(Introductions.self, from: $0) } ?? Introductions()
    }
}

extension Gathering {
    /// A date in the name, for a meeting of which only the month is known.
    private var namedYear: Int? { name.firstMatch(of: /(?:^|\D)(20\d\d)(?!\d)/).flatMap { Int($0.1) } }
    private var beganYear: Int? { Int(introduction.start.prefix(4)) ?? namedYear }

    /// When a meeting was held, never when its videos came. Empty where nobody knows. The year is said when it is not this one.
    public func held(now: Date = Date(), calendar: Calendar = .current) -> String {
        guard !introduction.held.isEmpty else { return "" }
        guard let year = beganYear, year != calendar.component(.year, from: now) else { return introduction.held }
        return "\(year)年" + introduction.held
    }

    /// Where a meeting stands among the others: the later the larger. Nothing where nobody knows when it was held.
    var heldOrder: Int {
        let parts = introduction.start.split(separator: "-").compactMap { Int($0) }
        if parts.count == 3 { return parts[0] * 10000 + parts[1] * 100 + parts[2] }
        guard let month = introduction.held.firstMatch(of: /^(\d{1,2})月/).flatMap({ Int($0.1) }), let year = beganYear else { return 0 }
        return year * 10000 + month * 100
    }

    /// The paragraph with all its sentences, then with fewer, for the card to take the first that stands in two lines.
    /// Those of the higher rank leave first, and the last to stay never does.
    private static func shorter(_ sentences: [(text: String, rank: Int)]) -> [String] {
        let said = sentences.filter { !$0.text.isEmpty }
        let ranks = Set(said.map(\.rank)).sorted(by: >)
        let all = [Int.max] + ranks.filter { $0 > 0 }.map { $0 - 1 }
        return all.map { most in said.filter { $0.rank <= most }.map(\.text).joined() }.filter { !$0.isEmpty }
    }

    /// Who makes it, what the latest issues speak of, and when the latest came. Short videos do not count.
    public func showWords(now: Date = Date(), calendar: Calendar = .current) -> [String] {
        var date = ""
        if let latest = talks.first {
            let value = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(latest.moment)))
            let year = value.year == calendar.component(.year, from: now) ? "" : "\(value.year ?? 0)年"
            date = "\(year)\(value.month ?? 0)月\(value.day ?? 0)日更新。"
        }
        return Self.shorter([(introduction.about, 1), (introduction.topics, 2), (date, 0)])
    }

    /// Who holds what and how many talks it has, what it was about, and when it was held. Not where.
    public func meetingWords(now: Date = Date(), calendar: Calendar = .current) -> [String] {
        let count = "收录\(talks.count)个议题。", when = held(now: now, calendar: calendar)
        let lead = introduction.about.isEmpty ? "" : "\(introduction.about)，\(count)"
        let focus = talks.count > 1 ? introduction.focus.isEmpty ? about : introduction.focus : about
        let date = when.isEmpty ? "" : "\(when)。"
        if lead.isEmpty {
            guard !focus.isEmpty else { return [count + date] }
            let short = PhoneBrief.cut(focus, to: 26)
            var seen = Set<String>()
            return [count + focus + date, count + short + date, short, count + date].filter { seen.insert($0).inserted }
        }
        // Without the words about it, how many and when still stand.
        return Self.shorter([(lead, 1), (focus, 2), (date, 0)]).dropLast() + [count + date]
    }
}
