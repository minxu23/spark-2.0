import Foundation
import SparkCore

/// Who wrote an article, when it came out and how long it lasts, as one line in its text says.
/// The line goes to a service with the text, so other devices know it as well.
public struct ArticleFacts: Sendable, Equatable {
    public var author: String?
    /// In seconds since 1970.
    public var published: Int?
    public var seconds: Int?

    public init(author: String? = nil, published: Int? = nil, seconds: Int? = nil) {
        (self.author, self.published, self.seconds) = (author, published, seconds)
    }

    /// What this phone writes. Empty when nothing is known.
    var line: String {
        [published.map { "发表于：" + Date(timeIntervalSince1970: Double($0)).formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) },
         seconds.map { "时长：" + Self.duration($0) }, author.map { "作者：" + SitePages.words($0) }].compactMap { $0 }.joined(separator: " · ")
    }

    /// The same line for the Mac, when it makes articles for a phone.
    public var words: String { line }

    /// Whether this phone wrote the line about the article, and not the author in it.
    static func isFact(_ line: String) -> Bool { ["原网页：", "发表于：", "时长：", "作者："].contains(where: line.hasPrefix) }

    /// A text of this phone without the lines that say what is known apart from it. The Mac keeps that in the head of its file.
    public static func bare(_ body: String) -> String {
        var rest = body[...]
        while let line = rest.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isNewline).first, isFact(String(line)) { rest = rest[line.endIndex...] }
        return rest.trimmingCharacters(in: .newlines)
    }

    static func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
    }

    /// Reads the beginning of a text of this phone, of the Mac or with a header.
    public init(in body: String) {
        for line in body.split(maxSplits: 20, whereSeparator: \.isNewline).prefix(20) {
            // A line of facts is short, and a page may bring one without end.
            guard line.utf8.count <= 1000 else { continue }
            for part in line.replacing(" · ", with: "\n").split(separator: "\n") {
                guard let found = part.prefixMatch(of: Self.label) else { continue }
                let value = Self.value(part[found.range.upperBound...])
                switch found.1.lowercased() {
                case "作者", "author": if author == nil { author = Self.name(value) }
                case "时长": if seconds == nil { seconds = FeedReader.seconds(value).nonzero }
                default: if published == nil { published = Self.moment(value) }
                }
            }
        }
    }

    static var label: Regex<(Substring, Substring)> { /(?:- )?(作者|author|发表于|发表时间|发布时间|播出时间|published|时长)[:：]/.ignoresCase() }
    static func value(_ text: Substring) -> String { text.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }

    /// Nil for what is no name, such as an address or a list without end.
    static func name(_ text: String) -> String? {
        // The mark between two facts would end the name there, and what follows would pass for another fact.
        let words = text.split(whereSeparator: \.isWhitespace).filter { $0 != "·" }.joined(separator: " ")
        return words.isEmpty || words.count > 80 || words.contains("://") || words.contains("@") || words.hasPrefix("[") ? nil : words
    }

    static func moment(_ text: String) -> Int? {
        guard let day = text.prefixMatch(of: /(\d{4})[-\/年](\d{1,2})[-\/月](\d{1,2})/) else { return nil }
        if text.contains("T"), let date = FeedReader.date(text) { return Int(date.timeIntervalSince1970) }
        // A day without a time is the day of the person who reads it.
        var parts = DateComponents()
        (parts.year, parts.month, parts.day) = (Int(day.1), Int(day.2), Int(day.3))
        guard parts.month.map((1...12).contains) == true, parts.day.map((1...31).contains) == true else { return nil }
        return Calendar(identifier: .gregorian).date(from: parts).map { Int($0.timeIntervalSince1970) }
    }
}

private extension Int { var nonzero: Int? { self == 0 ? nil : self } }

extension ReaderPage {
    /// Who wrote it, when it came out and how long it lasts. The service may say it better than the text.
    nonisolated static func written(_ document: ReaderDocument) -> ArticleFacts {
        let written = ArticleFacts(in: document.body)
        return ArticleFacts(author: document.author ?? written.author, published: document.published ?? written.published, seconds: document.seconds ?? written.seconds)
    }

    /// The day in plain words, with its year when that is another one.
    public nonisolated static func day(_ moment: Int) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(moment)))
        return (day.year == Calendar.current.component(.year, from: Date()) ? "" : "\(day.year ?? 0) 年 ") + "\(day.month ?? 0) 月 \(day.day ?? 0) 日"
    }

    /// What stands above the title: what it is, where it comes from, who wrote it, when it came out and how long it lasts.
    nonisolated static func facts(of document: ReaderDocument, _ item: ShelfItem) -> [String] {
        let written = written(document), kind = item.category.flatMap { $0.isEmpty ? nil : $0 } ?? (item.kind == .job ? "节目" : "文章")
        var seen = Set<String>()
        return [kind, item.source ?? "", written.author ?? "", day(written.published ?? document.updated),
                written.seconds.map(ArticleFacts.duration) ?? ""].filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
