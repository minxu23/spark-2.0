import Foundation
import SparkCore

/// What a page about a meeting is. A talk has none of these.
public enum MeetingRole: String, Sendable, CaseIterable {
    /// 「大会总结」.
    case overview
    /// The list of all talks.
    case index
    /// What several talks say about one theme.
    case theme
}

/// One talk of a meeting or one episode of a programme, as the pages 「会议」 and 「播客」 show it.
public struct Talk: Sendable, Identifiable {
    public var item: ShelfItem
    /// Without the name of the meeting at the end.
    public let title: String
    /// Who presents it, where the title says so.
    public let by: String
    public let track: String?
    public let number: Int?
    public let role: MeetingRole?
    /// 0 where nobody says.
    public let seconds: Int
    /// When it was published, or came.
    public let moment: Int
    public let updated: Int
    public let isShort: Bool
    public var singleEpisode = false
    public var singlePlaylist = false
    public var id: ShelfItem.Key { item.key }
}

/// All talks of one meeting, or all episodes of one programme.
public struct Gathering: Sendable, Identifiable {
    /// Empty for what names no meeting.
    public let name: String
    /// A meeting by the number in its list, then by date. A programme the newest first.
    public let talks: [Talk]
    /// Short audio or video episodes kept as transcripts without an episode summary.
    public let shorts: [Talk]
    /// The summary of a meeting or a programme, which is none of its talks.
    public let overview: Talk?
    /// The first sentence of what a meeting was about, from its summary.
    public let about: String
    /// What was written about it by hand.
    public var introduction = Introduction()
    /// Other pages about it.
    public let pages: [Talk]
    /// What several episodes of a programme say about one theme, which is no episode of it.
    public var roundups = [Talk]()
    public var id: String { name }
    public var title: String { name.isEmpty ? "未归类" : name }
    public var all: [Talk] { talks + shorts + roundups + pages + (overview.map { [$0] } ?? []) }
    public var first: Int { (talks.isEmpty ? all : talks).map(\.moment).min() ?? 0 }
    public var last: Int { (talks.isEmpty ? all : talks).map(\.moment).max() ?? 0 }
    public var updated: Int { all.map(\.updated).max() ?? 0 }

    /// The tracks, the ones with the most talks first.
    public var tracks: [(name: String, talks: [Talk])] {
        Dictionary(grouping: talks.filter { $0.track != nil }, by: { $0.track! }).map { (name: $0.key, talks: $0.value) }
            .sorted { ($1.talks.count, $0.name) < ($0.talks.count, $1.name) }
    }

    /// What a search in a meeting finds.
    public func found(_ words: String) -> [Talk] {
        let words = words.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? [] : talks.filter { [$0.title, $0.by, $0.track ?? ""].contains { $0.localizedCaseInsensitiveContains(words) } }
    }

    /// Preserve access to older summaries without presenting them as topics.
    public var previousOverviews: [Talk] {
        guard overview != nil else { return [] }
        return pages.filter { $0.role == .overview && $0.track == nil && $0.id != overview?.id }
    }

    /// Pages about the whole meeting, among them those of a track that no talk has.
    public var general: [Talk] {
        let tracks = Set(talks.compactMap(\.track))
        return pages.filter { page in
            if overview != nil, page.role == .overview, page.track == nil { return false }
            return page.track.map { !tracks.contains($0) } ?? true
        }
    }

    /// The episode that the card shows.
    public var latest: Talk? { talks.first }
}

public enum Gatherings {
    /// What one article brings.
    struct Piece: Sendable {
        var item: ShelfItem
        var link: String?
        var seconds = 0, published: Int?, updated = 0
        var track: String?, number: Int?, role: String?
        var about = ""
        /// The summary of a meeting or a programme, although nothing else says so.
        var isSummary = false
        var singleEpisode = false
        var singlePlaylist = false
    }

    fileprivate static func legacyOverview(_ title: String, seconds: Int?, number: Int?, track: String?) -> Bool {
        guard number == nil, (seconds ?? 0) <= 0, (track ?? "").isEmpty else { return false }
        let label = "大会总结"
        guard title.hasPrefix(label) else { return false }
        let suffix = title.dropFirst(label.count).drop(while: { $0.isWhitespace })
        return suffix.first.map { "·:：—–-|｜".contains($0) } ?? true
    }

    /// Old service lists can lack both the body and the role. Never promote a
    /// numbered or timed talk to an overview on the strength of its title.
    static func remoteSummary(title: String, source: String, category: String, seconds: Int?,
                              number: Int?, track: String?, link: String?) -> Bool {
        guard (seconds ?? 0) <= 0, number == nil else { return false }
        if category == "会议", legacyOverview(title, seconds: seconds, number: number, track: track) { return true }
        let name = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, title.trimmingCharacters(in: .whitespacesAndNewlines) == name {
            return (link ?? "").isEmpty && (track ?? "").isEmpty
        }
        return summaryTitle(title, source: source, category: category)
    }

    static func summaryTitle(_ title: String, source: String, category: String) -> Bool {
        guard title.contains("总结") else { return false }
        func key(_ value: String) -> String { value.filter { $0.isLetter || $0.isNumber }.lowercased() }
        let name = key(source), heading = key(title)
        let labels = category == "播客" ? ["节目总结"] : ["大会总结", "会议总结"]
        return labels.contains { heading == $0 || heading == name + $0 || heading == $0 + name }
            || (!name.isEmpty && heading == name + "总结")
    }

    /// The part that a page a service wrote has in its group. One of a theme is not that of the whole programme or meeting.
    static func written(_ item: ShelfItem) -> MeetingRole? {
        guard item.overview == true else { return nil }
        return item.title != item.source && !item.title.hasPrefix("大会总结") ? .theme : .overview
    }

    public static func remoteSummary(_ item: ShelfItem) -> Bool {
        if item.overview == true { return true }
        guard let category = item.category, category == "播客" || category == "会议" else { return false }
        return remoteSummary(title: item.title, source: item.source ?? "", category: category,
                             seconds: item.seconds, number: item.number, track: item.track, link: item.link)
    }

    static func make(_ pieces: [Piece], category: String) -> [Gathering] {
        let meetings = category == "会议"
        return Dictionary(grouping: pieces) { $0.item.source ?? "" }.map { name, pieces -> Gathering in
            var talks = [Talk](), shorts = [Talk](), pages = [Talk](), roundups = [Talk](), overviews = [(talk: Talk, about: String)]()
            for piece in pieces {
                // A programme has no lists, only its summary and what Spark 1.0 wrote about one theme of several episodes.
                let role = meetings ? piece.role.flatMap(MeetingRole.init(rawValue:)) ?? (piece.isSummary || legacyOverview(piece.item.title, seconds: piece.seconds, number: piece.number, track: piece.track) ? .overview : nil)
                    : piece.isSummary ? .overview : piece.role == MeetingRole.theme.rawValue ? .theme : nil
                let (title, by) = meetings && role == nil ? said(piece.item.title) : (piece.item.title, "")
                let talk = Talk(item: piece.item, title: title, by: by, track: piece.track.flatMap { $0.isEmpty ? nil : $0 }, number: piece.number, role: role,
                                seconds: max(0, piece.seconds), moment: piece.published ?? piece.updated, updated: piece.updated,
                                isShort: role == nil && isBrief(category: category, seconds: piece.seconds),
                                singleEpisode: piece.singleEpisode, singlePlaylist: piece.singlePlaylist)
                if role == .overview, talk.track == nil { overviews.append((talk, piece.about)) }
                else if role == .theme, !meetings { roundups.append(talk) }
                else if role != nil { pages.append(talk) }
                else if talk.isShort { shorts.append(talk) }
                else { talks.append(talk) }
            }
            func newest(_ one: Talk, _ other: Talk) -> Bool { (one.moment, other.item.id) > (other.moment, one.item.id) }
            func listed(_ one: Talk, _ other: Talk) -> Bool {
                let (a, b) = (one.number ?? .max, other.number ?? .max)
                return a != b ? a < b : (one.moment, one.title, one.item.id) < (other.moment, other.title, other.item.id)
            }
            talks.sort(by: meetings ? listed : newest)
            overviews.sort { newest($0.talk, $1.talk) }
            // A second overview is one more page about the meeting.
            pages += overviews.dropFirst().map(\.talk)
            return Gathering(name: name, talks: talks, shorts: shorts.sorted(by: newest), overview: overviews.first?.talk,
                             about: overviews.first?.about ?? "", pages: pages.sorted(by: listed), roundups: roundups.sorted(by: newest))
        }
        // What names none stands at the end.
        .sorted { ($0.name.isEmpty ? 1 : 0, -$0.last, $0.name) < ($1.name.isEmpty ? 1 : 0, -$1.last, $1.name) }
    }

    /// The same duration rule drives both the 简讯 tab and episode processing.
    /// Zero means unknown. Neither a URL nor the absence of a summary proves the duration.
    static func isBrief(category: String, seconds: Int) -> Bool {
        category == "播客" && (1..<180).contains(seconds)
    }

    /// The title without the name of the event at its end, and apart from it who presents it.
    static func said(_ title: String) -> (title: String, by: String) {
        var result = title.replacing(/(?i)\s*[|｜]\s*[^|｜]*\b(Summit|Symposium|Davos|School|Ascent)\b[^|｜]*$/, with: "")
        if result.trimmingCharacters(in: .whitespaces).isEmpty { result = title }
        // Spark 1.0 cut long titles. One that lost the name of its event is whole.
        if result == title, title.count >= 100, let end = title.last, !".?!。？！)）".contains(end) { result += "…" }
        var by = ""
        if let found = result.firstMatch(of: /(?i)^(.*?)\s+(presented by .+)$/) { (result, by) = (String(found.1), String(found.2)) }
        return (result, by)
    }

    /// The first sentence under 「大会概览」 or 「主题综述」. Nothing where neither heading is there.
    static func focus(_ body: String) -> String {
        let lines = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        for section in ["大会概览", "主题综述", "会议概览", "大会简介", "会议介绍", "大会介绍", "会议简介", "overview", "conference overview", "大会总结"] {
            guard let start = lines.firstIndex(where: { heading($0)?.lowercased() == section }) else { continue }
            for line in lines.dropFirst(start + 1) {
                if line.hasPrefix("#") { break }
                guard !line.hasPrefix("<!--"), !line.hasPrefix(">"), !line.hasPrefix("- ") else { continue }
                let words = opening(line, limit: 1)
                guard !words.isEmpty else { continue }
                let end = words.firstMatch(of: /[。！？]|[.!?](?=\s|$)/)?.range.upperBound ?? words.endIndex
                return String(words[..<end])
            }
        }
        return ""
    }

    static func heading(_ line: some StringProtocol) -> String? {
        line.hasPrefix("#") ? line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) : nil
    }

    /// The first paragraphs of a text, without headings, pictures and marks of the writing.
    static func opening(_ body: String, limit: Int = 600) -> String {
        var result = [String](), count = 0
        for line in body.split(whereSeparator: \.isNewline) {
            var words = line.trimmingCharacters(in: .whitespaces)
            if words.hasPrefix("#") || words.hasPrefix("!") || words.hasPrefix("|") || words.hasPrefix("原网页：") || words.hasPrefix("---") || words.hasPrefix("*由 ") { continue }
            words = words.replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.1) }.replacing(/\*\*|__|`|^>\s*|^[-*]\s+/, with: "")
            guard !words.isEmpty else { continue }
            result.append(words)
            count += words.count
            if count >= limit { break }
        }
        return result.joined(separator: "\n")
    }

    // MARK: Words

    /// 「2026 年 10 月 12 日至 15 日」.
    public static func span(_ first: Int, _ last: Int, calendar: Calendar = .current) -> String {
        func parts(_ moment: Int) -> (year: Int, month: Int, day: Int) {
            let value = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(moment)))
            return (value.year ?? 0, value.month ?? 0, value.day ?? 0)
        }
        let (a, b) = (parts(first), parts(last))
        let start = "\(a.year)年\(a.month)月\(a.day)日"
        if a == b { return start }
        if a.year != b.year { return start + "至\(b.year)年\(b.month)月\(b.day)日" }
        return start + "至" + (a.month == b.month ? "\(b.day)日" : "\(b.month)月\(b.day)日")
    }

    public static func day(_ moment: Int, calendar: Calendar = .current) -> String {
        let value = calendar.dateComponents([.month, .day], from: Date(timeIntervalSince1970: Double(moment)))
        return "\(value.month ?? 0)月\(value.day ?? 0)日"
    }

    public static func month(_ moment: Int, calendar: Calendar = .current) -> String {
        let value = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: Double(moment)))
        return "\(value.year ?? 0)年\(value.month ?? 0)月"
    }

    public static func year(_ moment: Int, calendar: Calendar = .current) -> Int { calendar.component(.year, from: Date(timeIntervalSince1970: Double(moment))) }

    /// Nothing where nobody says how long it is.
    public static func length(_ seconds: Int) -> String {
        if seconds <= 0 { return "" }
        if seconds < 60 { return "\(seconds)秒" }
        if seconds < 180, seconds % 60 != 0 { return "\(seconds / 60)分\(seconds % 60)秒" }
        return "\(Int((Double(seconds) / 60).rounded()))分钟"
    }

    /// Which of the twelve patterns a meeting or a programme has, by what it is about: first by its name, then by the titles
    /// under it, where the same kind is in three at least and in 12 of 100. Else one that the name alone decides.
    /// The order of the kinds and their words are those of the prototype.
    public static func pattern(_ name: String, titles: [String], of count: Int) -> Int {
        func named(_ words: String, _ text: String) -> Bool { text.range(of: words, options: [.regularExpression, .caseInsensitive]) != nil }
        if let found = kinds.first(where: { named($0.words, name) }) { return found.pattern }
        var best = (matches: 2, pattern: -1)
        for kind in kinds {
            let matches = titles.count { named(kind.words, $0) }
            if matches > best.matches, matches * 100 >= titles.count * 12 { best = (matches, kind.pattern) }
        }
        if best.pattern >= 0 { return best.pattern }
        return Int(name.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value } % UInt32(count))
    }

    private static let kinds: [(pattern: Int, words: String)] = [
        (9, "芯片|算力|硬件|半导体|晶圆|服务器|机柜|加速器|chip|silicon|hardware|semiconductor|gpu|accelerator|server|rack|OCP|open compute"),
        (11, "液冷|散热|冷却|cooling|thermal|liquid"),
        (2, "电网|能源|电力|供电|储能|核能|power|energy|grid|electric|nuclear"),
        // A Chinese letter beside 「AI」 does not make it a part of another word.
        (10, "人工智能|大模型|模型|智能体|网络|互联|neur|machine learning|(?<![A-Za-z0-9_])AI(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])LLM|agent|model|network|interconnect|optic"),
        (6, "数据|存储|内存|记忆体|data|storage|memory|database"),
        (1, "投资|商业|经济|市场|创业|金融|财经|invest|business|market|econom|startup|capital|finance|venture|all-in"),
        (7, "设计|产品|体验|design|product"),
        (4, "城市|建筑|历史|人文|艺术|city|urban|history|culture"),
        (5, "开源|社区|生态|open source|community|developer"),
        (0, "访谈|对话|聊|interview|conversation|talk show|podcast"),
        (8, "周记|周报|新闻|阅读|写作|读书|news|weekly|daily|digest|book"),
        (3, "电台|广播|之声|radio|FM(?![A-Za-z0-9_])"),
    ]
}

extension LocalLibrary {
    /// A page about a meeting or a programme, which is no issue of it: its summary, and of a meeting also its list and theme pages.
    /// Spark 1.0 wrote the summary of a programme as `节目名/节目名.md`, with the heading 「节目总结」 in it.
    func isAbout(_ entry: Entry, away: Bool) -> Bool {
        guard !entry.source.isEmpty, ["会议", "播客"].contains(entry.category) else { return false }
        if entry.role == MeetingRole.overview.rawValue { return true }
        if entry.category == "会议", entry.role != nil { return true }
        if away {
            return Gatherings.remoteSummary(title: entry.title, source: entry.source, category: entry.category,
                                            seconds: entry.seconds, number: entry.number, track: entry.track, link: entry.link)
        }
        let explicit = Gatherings.summaryTitle(entry.title, source: entry.source, category: entry.category)
        let named = entry.title == entry.source
        // A folder cannot bear every sign of a name, so only letters and numbers are compared.
        func letters(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }
        // 「节目名」 or 「节目名 节目总结」, and no more: an episode may begin with the name of its programme and have such a part too.
        let rest = letters(entry.title).replacingOccurrences(of: letters(entry.source), with: "")
        let summarizes = named || ["", "节目总结", "总结"].contains(rest)
        func says(_ words: String) -> Bool {
            return (try? text(entry))?.split(whereSeparator: \.isNewline).contains { Gatherings.heading($0) == words } == true
        }
        guard entry.number == nil, (entry.seconds ?? 0) <= 0 else { return false }
        if entry.category == "会议" {
            return Gatherings.legacyOverview(entry.title, seconds: entry.seconds, number: entry.number, track: entry.track)
                || (named || explicit) && (says("大会总结") || says("会议总结"))
        }
        return (summarizes || explicit) && says("节目总结")
    }

    /// Summaries and roundups are no news: they stand in no list of what is new or unread, and are not counted as unread.
    func isNoNews(_ entry: Entry, away: Bool) -> Bool {
        isAbout(entry, away: away) || entry.category == "播客" && entry.role == MeetingRole.theme.rawValue
    }

    /// Classify just the page returned by the local shelf, before it is folded
    /// or counted. A meeting index or thematic page is not a meeting overview.
    func excludingMediaOverviews(_ items: [ShelfItem]) -> [ShelfItem] {
        items.filter { row in
            guard row.kind == .doc, row.category == "播客" || row.category == "会议" else { return true }
            guard row.away == nil, let entry = entries[row.id] else { return !Gatherings.remoteSummary(row) }
            if entry.role == MeetingRole.overview.rawValue { return false }
            if entry.category == "播客", entry.role == MeetingRole.theme.rawValue { return false }
            if entry.role == MeetingRole.theme.rawValue || (entry.category == "会议" && entry.role != nil) { return true }
            return !isAbout(entry, away: false)
        }
    }

    /// The meetings or the programmes of one category, with those of a service.
    func gathered(_ category: String, _ own: [String: State], _ there: Guests.Snapshot?) throws -> [Gathering] {
        try load()
        let (lists, states) = lists(own, there)
        let pieces = lists.present(by: .newest).compactMap { entry -> Gatherings.Piece? in
            guard entry.category == category, let item = item(entry, lists, states) else { return nil }
            var piece = Gatherings.Piece(item: item, link: entry.link ?? entry.video, seconds: entry.seconds ?? 0, published: entry.published, updated: entry.updated,
                                         track: entry.track, number: entry.number, role: entry.role)
            piece.isSummary = isAbout(entry, away: lists.isAway(entry.id)) && (piece.role == nil || category == "播客")
            if category == "播客" {
                let playlist = entry.learningPlaylist == true || entry.track == "零星学习" || entry.source == "零星学习"
                piece.singlePlaylist = playlist
                piece.singleEpisode = playlist || entry.singleEpisode == true || ["单集收录", "零星收录"].contains(entry.source)
            }
            if category == "会议", piece.role == MeetingRole.overview.rawValue || piece.role == nil && piece.isSummary,
               !lists.isAway(entry.id), let body = try? text(entry) {
                piece.about = Gatherings.focus(body)
            }
            return piece
        }
        let written = Introductions.read(root), meetings = category == "会议"
        var result = Gatherings.make(pieces, category: category)
        for index in result.indices {
            result[index].introduction = (meetings ? written.meetings : written.shows)[result[index].name] ?? Introduction()
        }
        // Meetings go by when they were held, not by when their videos came.
        if meetings {
            // Those of which nobody knows when they were held come after all others, the latest to arrive first.
            result.sort { ($0.name.isEmpty ? 1 : 0, -$0.heldOrder, $0.heldOrder == 0 ? -$0.last : 0, $0.name) < ($1.name.isEmpty ? 1 : 0, -$1.heldOrder, $1.heldOrder == 0 ? -$1.last : 0, $1.name) }
        }
        return result
    }
}

extension Connection {
    /// Nil where only a service has the list, which cannot say all of it at once.
    public func gathered(_ category: String) async throws -> [Gathering]? {
        guard isLocal, let library = session?.library else { return nil }
        return try await library.gathered(category, store.states, guests?.snapshot)
    }
}
