import Foundation

/// Any JSON, for the answers of a model.
indirect enum JSONPart: Codable, Sendable, Equatable {
    case null, flag(Bool), number(Double), text(String), list([JSONPart]), object([String: JSONPart])

    init(from decoder: Decoder) throws {
        let one = try decoder.singleValueContainer()
        if one.decodeNil() { self = .null } else if let flag = try? one.decode(Bool.self) { self = .flag(flag) } else if let number = try? one.decode(Double.self) { self = .number(number) } else if let text = try? one.decode(String.self) { self = .text(text) } else if let list = try? one.decode([JSONPart].self) { self = .list(list) } else { self = .object(try one.decode([String: JSONPart].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var one = encoder.singleValueContainer()
        switch self {
        case .null: try one.encodeNil()
        case .flag(let flag): try one.encode(flag)
        case .number(let number): if let whole = Int(exactly: number) { try one.encode(whole) } else { try one.encode(number) }
        case .text(let text): try one.encode(text)
        case .list(let list): try one.encode(list)
        case .object(let object): try one.encode(object)
        }
    }

    init?(_ text: String) {
        guard let value = try? JSONDecoder().decode(JSONPart.self, from: Data(text.utf8)) else { return nil }
        self = value
    }

    var string: String? { if case .text(let text) = self { text } else { nil } }
    var items: [JSONPart]? { if case .list(let list) = self { list } else { nil } }
    var fields: [String: JSONPart]? { if case .object(let object) = self { object } else { nil } }
    var isOn: Bool? { if case .flag(let flag) = self { flag } else { nil } }
    /// Also of a number that a model wrote as a word, such as 「#3」.
    var whole: Int? {
        switch self {
        case .number(let number): Int(exactly: number)
        case .text(let text): Int(text.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
        default: nil
        }
    }
    /// Models fill in fields that they do not need.
    var isNothing: Bool { self == .null || self == .text("") || self == .list([]) }
    var line: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

/// Which articles are meant. All that is set has to be true. The same rules as on Android (`Organize.kt`) and in Spark 1.0.
struct Where: Codable, Sendable, Hashable {
    var categories = [String](), domains = [String](), source = "", title = "", tag = "", without = "", from = "", to = ""
    /// These and no others, by their identifiers.
    var articles: [String]?

    /// What the conditions look at.
    struct Subject: Sendable {
        let id, title, category, source, host: String
        let tags: [String]
        /// yyyy-MM-dd.
        let day: String
        let foldedTitle, foldedSource: String

        init(id: String, title: String, category: String, source: String, link: String?, tags: [String] = [], day: String = "") {
            (self.id, self.title, self.category, self.source, self.tags, self.day) = (id, title, category, source, tags, day)
            let host = link.flatMap { URL(string: $0)?.host()?.lowercased() } ?? ""
            self.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            (foldedTitle, foldedSource) = (Where.folded(title), Where.folded(source))
        }
    }

    /// Neither case nor width counts.
    static func folded(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping.lowercased() }

    /// The words are folded once for all articles.
    func matcher() -> @Sendable (Subject) -> Bool {
        let source = Self.folded(source), title = Self.folded(title), one = self, articles = articles.map(Set.init)
        return { subject in
            (one.categories.isEmpty || one.categories.contains(subject.category))
                && (one.domains.isEmpty || one.domains.contains { subject.host == $0 || subject.host.hasSuffix("." + $0) })
                && (source.isEmpty || subject.foldedSource.contains(source)) && (title.isEmpty || subject.foldedTitle.contains(title))
                && (one.tag.isEmpty || subject.tags.contains(one.tag)) && (one.without.isEmpty || !subject.tags.contains(one.without))
                && (one.from.isEmpty || subject.day >= one.from) && (one.to.isEmpty || !subject.day.isEmpty && subject.day <= one.to)
                && (articles?.contains(subject.id) ?? true)
        }
    }

    /// 「来源名里有「a16z」、标题里有「Investing in」的16篇信息」.
    func words(_ count: Int) -> String {
        var parts = [String]()
        if !domains.isEmpty { parts.append("来自\(domains.joined(separator: "或"))") }
        if !source.isEmpty { parts.append("来源名里有「\(source)」") }
        if !title.isEmpty { parts.append("标题里有「\(title)」") }
        if !tag.isEmpty { parts.append("带标签「\(tag)」") }
        if !without.isEmpty { parts.append("没有标签「\(without)」") }
        if !from.isEmpty, !to.isEmpty { parts.append("\(from)到\(to)之间") } else if !from.isEmpty { parts.append("\(from)以后") } else if !to.isEmpty { parts.append("\(to)以前") }
        if articles != nil { parts.append("选出来") }
        let kinds = categories.isEmpty ? "文章" : categories.joined(separator: "、")
        return parts.isEmpty ? "全部\(count)篇\(kinds)" : parts.joined(separator: "、") + "的\(count)篇\(kinds)"
    }
}

/// Articles that stand in the lists as one row. New ones that fit join them.
public struct FoldRule: Codable, Sendable, Hashable, Identifiable {
    public let id, name: String
    let place: Where

    /// As a filter of the shelf names it, which has no room for more than words.
    public var filter: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    public init?(filter: String) {
        guard let rule = try? JSONDecoder().decode(FoldRule.self, from: Data(filter.utf8)) else { return nil }
        self = rule
    }
    init(id: String, name: String, place: Where) { (self.id, self.name, self.place) = (id, name, place) }
}

/// What a model proposes. What cannot be taken back with a tap never happens before the person says so.
enum AgentPlan: Sendable, Equatable {
    enum Field: String, CaseIterable, Codable, Sendable {
        case title, author, source, published
        var name: String {
            switch self {
            case .title: "标题"
            case .author: "作者"
            case .source: "来源"
            case .published: "发布日期"
            }
        }
    }
    enum Mark: String, CaseIterable, Codable, Sendable {
        case starred, later, read
        var flag: ReadingFlag {
            switch self {
            case .starred: .starred
            case .later: .later
            case .read: .read
            }
        }
        func words(_ on: Bool) -> String {
            switch self {
            case .starred: on ? "加星标" : "去掉星标"
            case .later: on ? "放进稍后再读" : "移出稍后再读"
            case .read: on ? "标成已读" : "标成未读"
            }
        }
    }

    case fold(name: String, Where), unfold(rule: String)
    case tag(String, isAdded: Bool, Where), merge(gone: [String], into: String), mark(Mark, Bool, Where)
    case query(Where), rename(source: String, name: String), edit(Field, String, Where), replace(old: String, new: String, isExact: Bool, Where), note(article: String, String)
    case collect(String), subscribe(String, title: String, kind: String, group: String), summarize(Where), review(Review.Kind, days: Int, months: Int, topic: String, Where?)

    /// The words are shown to the person.
    struct Wrong: LocalizedError, Equatable {
        let errorDescription: String?
        init(_ words: String) { errorDescription = words }
        var words: String { errorDescription ?? "" }
    }

    static let most = 8, mostEdits = 50, mostHits = 500
    /// More of them at once wait for a tap, although each can be taken back.
    static let mostDirect = 50
    /// So many summaries at once, because each costs money.
    static let mostSummaries = 30
    private static let longestName = 40, longestText = 200, longestReply = 1000

    /// The same table as `contracts/schemas/agent/actions.json`, which a test compares.
    static let actions: [String: Set<String>] = [
        "fold": ["name", "where"], "delete_rule": ["rule"], "add_tag": ["tag", "where"], "remove_tag": ["tag", "where"], "merge": ["src", "dst"],
        "mark": ["flag", "on", "where"], "query": ["where"], "rename_source": ["source", "name"], "edit": ["key", "value", "where"],
        "replace_text": ["find", "replace", "case_sensitive", "where"], "write_note": ["article", "note"],
        "collect": ["address"], "subscribe": ["address", "name", "kind", "group"], "summarize": ["where"], "review": ["kind", "days", "months", "topic", "where"]
    ]
    static let conditions: Set = ["categories", "domains", "source_contains", "title_contains", "has_tag", "lacks_tag", "date_from", "date_to", "articles"]
    /// These are done at once, up to `mostDirect` articles. All others wait on a card.
    static let direct: Set = ["fold", "delete_rule", "add_tag", "remove_tag", "merge", "mark"]

    /// Whether it may be done without a tap, for so many articles.
    func isDirect(_ count: Int) -> Bool {
        switch self {
        // Only how the lists look.
        case .fold, .unfold: true
        case .tag, .merge: count <= Self.mostDirect
        case .mark(let mark, _, _): mark != .read && count <= Self.mostDirect
        default: false
        }
    }

    // MARK: Reading an answer

    struct Reply {
        var words = ""
        var plans = [JSONPart](), tools = [JSONPart]()
        var dropped = 0
        /// The person asked something about what the articles say.
        var isQuestion = false
        /// Says that something will be done, and hands in nothing to do.
        var isPromise: Bool {
            guard plans.isEmpty, tools.isEmpty, !isQuestion, !Organizer.refuses(words) else { return false }
            // Whoever wants to look first can do so at once, also when a question follows.
            return words.contains(/先找|先查|先看|找到.{0,12}再/) || !words.contains(/[？?]/) && words.contains(/我会|我来|我先|我打算|我准备|我将/)
        }
    }

    private static let unclear = Wrong("没有听懂，换个说法再试一次。")

    /// The answer has to be one object. Small models say a word before it or put marks around it, which is let through as long as the object is all that follows.
    /// A model that says a word and asks for data wants the data.
    static func read(_ answer: String) throws -> Reply {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fenced = text.wholeMatch(of: /```(?:json)?[ \t]*\n([\s\S]*)\n[ \t]*```/) { text = String(fenced.1).trimmingCharacters(in: .whitespacesAndNewlines) }
        if !text.hasPrefix("{"), let start = text.firstIndex(of: "{") { text = text[start...].trimmingCharacters(in: CharacterSet(charactersIn: "`").union(.whitespacesAndNewlines)) }
        guard let whole = JSONPart(text)?.fields else { throw unclear }
        var reply = Reply()
        switch whole["plans"] {
        case nil, .null?: break
        case .list(let all)?: (reply.plans, reply.dropped) = (Array(all.prefix(most)), max(0, all.count - most))
        default: throw unclear
        }
        if reply.plans.isEmpty { reply.tools = whole["tools"]?.items ?? [] }
        // Some hand in a plan as if it were a question about the data. It is checked like any other.
        let meant = reply.tools.compactMap { tool -> JSONPart? in
            guard let name = tool.fields?["name"]?.string, actions[name] != nil else { return nil }
            return .object((tool.fields?["args"]?.fields ?? [:]).merging(["action": .text(name)]) { $1 })
        }
        if !meant.isEmpty, meant.count == reply.tools.count { (reply.plans, reply.dropped, reply.tools) = (Array(meant.prefix(most)), max(0, meant.count - most), []) }
        reply.isQuestion = reply.plans.isEmpty && reply.tools.isEmpty && whole["ask"]?.isOn == true
        reply.words = (whole["reply"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).short(longestReply)
        if reply.words.isEmpty, !reply.plans.isEmpty { reply.words = "我是这样理解的：" }
        guard !reply.words.isEmpty || !reply.plans.isEmpty || !reply.tools.isEmpty || reply.isQuestion else { throw unclear }
        return reply
    }

    private static func need(_ all: [String: JSONPart], _ name: String, _ title: String, most: Int = longestText) throws -> String {
        let text = (all[name]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= most, !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw Wrong("\(title)要是一段不超过\(most)字的文字。") }
        return text
    }

    private static func tag(_ value: JSONPart?) throws -> String {
        guard let tag = value?.string.flatMap(ArticleTags.cleaned) else { throw Wrong("没有写是哪个标签。") }
        return tag
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }()

    /// The first moment of the day here. Nil for a day that does not exist.
    static func moment(_ day: String) -> Int? {
        guard let parts = day.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/), let year = Int(parts.1), let month = Int(parts.2), let number = Int(parts.3), year > 0 else { return nil }
        let wanted = DateComponents(year: year, month: month, day: number)
        guard let date = calendar.date(from: wanted), calendar.dateComponents([.year, .month, .day], from: date) == wanted else { return nil }
        return Int(date.timeIntervalSince1970)
    }

    static func date(_ value: JSONPart?) throws -> String {
        let day = (value?.string ?? "").trimmingCharacters(in: .whitespaces)
        guard moment(day) != nil else { throw Wrong("日期要写成YYYY-MM-DD。") }
        return day
    }

    /// `article` knows the numbers that the model was given.
    static func place(_ value: JSONPart?, mayBeEmpty: Bool, article: (JSONPart) throws -> String) throws -> Where {
        let all: [String: JSONPart]
        switch value {
        case nil, .null?: all = [:]
        case .object(let fields)?: all = fields
        default: throw Wrong("条件的写法不对。")
        }
        if let other = all.keys.sorted().first(where: { !conditions.contains($0) }) { throw Wrong("没有「\(other.short(longestName))」这个条件。") }
        func list(_ name: String) throws -> [JSONPart]? {
            guard let value = all[name] else { return nil }
            guard let list = value.items, !list.isEmpty else { throw Wrong("条件\(name)要是不空的列表。") }
            return list
        }
        func words(_ name: String) throws -> [String] {
            try (list(name) ?? []).map { guard let text = $0.string else { throw Wrong("条件\(name)的写法不对。") }; return text }
        }
        func text(_ name: String) throws -> String { all[name] == nil ? "" : try need(all, name, "条件\(name)") }
        func unique(_ all: [String]) -> [String] { var known = Set<String>(); return all.filter { known.insert($0).inserted } }
        var new = Where()
        new.categories = unique(try words("categories"))
        for name in new.categories where !LocalLibrary.categories.contains(name) { throw Wrong("没有「\(name.short(longestName))」这个分类。") }
        new.domains = unique(try words("domains").map { name in
            var host = name.trimmingCharacters(in: .whitespaces).lowercased()
            for start in ["*.", "www."] where host.hasPrefix(start) { host.removeFirst(start.count) }
            host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard host.count <= 253, host.wholeMatch(of: /(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.){1,20}[a-z0-9-]{2,63}/) != nil else { throw Wrong("域名「\(name.short(longestName))」的写法不对。") }
            return host
        })
        (new.source, new.title) = (try text("source_contains"), try text("title_contains"))
        if let value = all["has_tag"] { new.tag = try tag(value) }
        if let value = all["lacks_tag"] { new.without = try tag(value) }
        if let value = all["date_from"] { new.from = try date(value) }
        if let value = all["date_to"] { new.to = try date(value) }
        new.articles = try list("articles").map { unique(try $0.map(article)) }
        guard new.from.isEmpty || new.to.isEmpty || new.from <= new.to else { throw Wrong("开始日期比结束日期晚。") }
        guard mayBeEmpty || new != Where() else { throw Wrong("没有写条件，会改到整个资料库，所以没有采用。") }
        return new
    }

    init(_ value: JSONPart, article: (JSONPart) throws -> String) throws {
        typealias My = AgentPlan
        guard let all = value.fields else { throw Wrong("指令的写法不对。") }
        let action = all["action"]?.string ?? ""
        guard let known = My.actions[action] else { throw Wrong("这件事在这里做不了。") }
        if let other = all.keys.sorted().first(where: { $0 != "action" && !known.contains($0) && all[$0]?.isNothing != true }) { throw Wrong("\(action)不带「\(other.short(My.longestName))」。") }
        func place(mayBeEmpty: Bool = false) throws -> Where { try My.place(all["where"], mayBeEmpty: mayBeEmpty, article: article) }
        func optional(_ name: String, _ title: String, most: Int = My.longestText) throws -> String { all[name]?.isNothing != false ? "" : try My.need(all, name, title, most: most) }
        switch action {
        case "fold":
            let place = try place()
            var plain = Where()
            (plain.categories, plain.domains, plain.source, plain.title) = (place.categories, place.domains, place.source, place.title)
            guard place == plain else { throw Wrong("折叠只能按分类、域名、来源名和标题。") }
            self = .fold(name: try My.need(all, "name", "组名", most: My.longestName).split(whereSeparator: \.isWhitespace).joined(separator: " "), place)
        case "delete_rule": self = .unfold(rule: try My.need(all, "rule", "规则编号"))
        case "add_tag", "remove_tag": self = .tag(try My.tag(all["tag"]), isAdded: action == "add_tag", try place())
        case "merge":
            let into = try My.tag(all["dst"])
            var known = Set([into])
            let gone = try (all["src"]?.items ?? []).map(My.tag).filter { known.insert($0).inserted }
            guard !gone.isEmpty else { throw Wrong("没有写要合并哪些标签。") }
            self = .merge(gone: gone, into: into)
        case "mark":
            guard let mark = all["flag"]?.string.flatMap(Mark.init) else { throw Wrong("只能改星标、稍后再读和已读。") }
            guard let isOn = all["on"]?.isOn else { throw Wrong("没有写是加上还是去掉。") }
            self = .mark(mark, isOn, try place())
        case "query": self = .query(try place(mayBeEmpty: true))
        case "rename_source": self = .rename(source: try My.need(all, "source", "来源名"), name: try My.need(all, "name", "新名字", most: 60))
        case "edit":
            guard let field = all["key"]?.string.flatMap(Field.init) else { throw Wrong("只能改标题、作者、来源和发布日期。") }
            self = .edit(field, field == .published ? try My.date(all["value"]) : try My.need(all, "value", field.name, most: field == .title ? 300 : My.longestText), try place())
        case "replace_text":
            let old = all["find"]?.string ?? ""
            guard let new = all["replace"]?.string else { throw Wrong("没有写换成什么。") }
            func breaks(_ text: String) -> Bool { text.contains(where: \.isNewline) }
            guard !old.allSatisfy(\.isWhitespace), old.count <= My.longestText, !breaks(old) else { throw Wrong("要替换的原文不能是空的，不能换行，最多\(My.longestText)字。") }
            guard new.count <= My.longestText * 5, !breaks(new) else { throw Wrong("新文字不能换行，最多\(My.longestText * 5)字。") }
            guard old != new else { throw Wrong("新旧文字一样，没有要改的。") }
            self = .replace(old: old, new: new, isExact: all["case_sensitive"]?.isOn != false, try place())
        case "write_note":
            guard let note = all["note"]?.string else { throw Wrong("没有写读后感的内容。") }
            guard let number = all["article"] else { throw Wrong("没有写是哪一篇。") }
            let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.unicodeScalars.count <= ReaderPage.reflectionLimit else { throw Wrong("读后感最多\(ReaderPage.reflectionLimit)字。") }
            self = .note(article: try article(number), text)
        case "collect": self = .collect(try My.need(all, "address", "网址", most: 2000))
        case "subscribe":
            let kind = try optional("kind", "类型")
            guard kind.isEmpty || Feed.kinds.contains(kind) else { throw Wrong("订阅的类型只有\(Feed.kinds.joined(separator: "、"))。") }
            self = .subscribe(try My.need(all, "address", "网址", most: 2000), title: try optional("name", "名称"), kind: kind, group: try optional("group", "分组", most: My.longestName))
        case "summarize": self = .summarize(try place())
        default:
            guard let kind = all["kind"]?.string.flatMap(Review.Kind.init) else { throw Wrong("没有这一种复盘。") }
            func count(_ name: String, _ usual: Int, _ range: ClosedRange<Int>, _ title: String) throws -> Int {
                guard let value = all[name], !value.isNothing else { return usual }
                guard let count = value.whole, range.contains(count) else { throw Wrong("\(title)要在\(range.lowerBound)到\(range.upperBound)之间。") }
                return count
            }
            let days = try count("days", kind == .clips ? 30 : 7, 1...365, "复盘的天数"), months = try count("months", 6, 1...60, "观点检验的月数")
            let topic = kind == .tag ? try My.tag(all["topic"]) : kind == .topic ? try My.need(all, "topic", "主题") : try optional("topic", "主题")
            self = .review(kind, days: days, months: months, topic: topic, kind == .picked ? try place() : nil)
        }
    }

    /// The address as the person wrote it. A model may not think of one, and neither may the text of an article.
    static func address(_ wanted: String, in words: [String]) -> String? {
        var bare = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = bare.prefixMatch(of: /https?:\/\//.ignoresCase()) { bare = String(bare[scheme.range.upperBound...]) }
        while bare.hasSuffix("/") { bare.removeLast() }
        guard bare.contains("."), !bare.contains(where: \.isWhitespace),
              let found = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9._@/:=&?#%-])(?:https?://)?" + NSRegularExpression.escapedPattern(for: bare) + "/?(?![A-Za-z0-9_%=&?#/-]|\\.[A-Za-z0-9])", options: .caseInsensitive) else { return nil }
        for text in words.reversed() {
            guard let match = found.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range, in: text) else { continue }
            let address = String(text[range])
            return address.lowercased().hasPrefix("http") && address.contains("://") ? address : "https://" + address
        }
        return nil
    }
}

/// Finds plain words in a text and leaves its links, pictures and code alone.
enum PlainWords {
    /// Every alternative ends at a mark that it cannot pass, so hostile text costs no time.
    private static let kept = try! NSRegularExpression(pattern: #"!\[\[[^\[\]\n]*+\]\]|!\[[^\[\]\n]*+\]|\[\^[^\[\]\n]*+\]|\]\([^()\n]*+\)|`[^`\n]*+`|https?://[^\s<>）)]*+|\$[^$\n]*+\$|<[^<>\n]*+>"#)

    static func find(_ text: String, _ words: String, isExact: Bool, most: Int) -> [NSRange] {
        let whole = text as NSString, options: NSString.CompareOptions = isExact ? .literal : [.literal, .caseInsensitive]
        var found = [NSRange](), fence = "", place = 0
        while place < whole.length, found.count < most {
            var end = whole.range(of: "\n", options: .literal, range: NSRange(location: place, length: whole.length - place)).location
            if end == NSNotFound { end = whole.length }
            let line = NSRange(location: place, length: end - place)
            place = end + 1
            let start = whole.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            let mark = ["```", "~~~", "$$"].first(where: start.hasPrefix) ?? ""
            if !fence.isEmpty {
                if mark == fence { fence = "" }
                continue
            }
            if !mark.isEmpty {
                if !(mark == "$$" && start.count > 3 && start.hasSuffix("$$")) { fence = mark }
                continue
            }
            var at = whole.range(of: words, options: options, range: line)
            guard at.location != NSNotFound else { continue }
            let kept = kept.matches(in: text, range: line).map(\.range)
            var next = 0
            while at.location != NSNotFound, found.count < most {
                while next < kept.count, kept[next].upperBound <= at.location { next += 1 }
                let isKept = next < kept.count && kept[next].location < at.upperBound
                if !isKept { found.append(at) }
                let from = isKept ? max(at.location + 1, kept[next].upperBound) : at.upperBound
                guard from < line.upperBound else { break }
                at = whole.range(of: words, options: options, range: NSRange(location: from, length: line.upperBound - from))
            }
        }
        return found
    }

    static func replace(_ text: String, _ places: [NSRange], with new: String) -> String {
        let whole = text as NSString
        var result = "", from = 0
        for place in places {
            result += whole.substring(with: NSRange(location: from, length: place.location - from)) + new
            from = place.upperBound
        }
        return result + whole.substring(from: from)
    }

    /// The words with a little of what stands around them.
    static func around(_ text: String, _ place: NSRange) -> (before: String, old: String, after: String) {
        guard let range = Range(place, in: text) else { return ("", (text as NSString).substring(with: place), "") }
        func flat(_ part: Substring) -> String { String(part).replacing("\n", with: " ") }
        return (flat(text[..<range.lowerBound].suffix(24)), String(text[range]), flat(text[range.upperBound...].prefix(24)))
    }
}
