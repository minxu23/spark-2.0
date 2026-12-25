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

    /// Whether this phone wrote the line about the article, and not the author in it.
    static func isFact(_ line: String) -> Bool { ["原网页：", "发表于：", "时长：", "作者："].contains(where: line.hasPrefix) }

    static func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
    }

    /// Reads the beginning of a text of this phone, of the Mac or with a header.
    init(in body: String) {
        for line in body.split(maxSplits: 20, whereSeparator: \.isNewline).prefix(20) {
            // A line of facts is short, and a page may bring one without end.
            guard line.utf8.count <= 1000 else { continue }
            for part in line.replacing(" · ", with: "\n").split(separator: "\n") {
                guard let found = part.prefixMatch(of: /(?:- )?(作者|author|发表于|发表时间|发布时间|播出时间|published|时长)[:：]/.ignoresCase()) else { continue }
                let value = part[found.range.upperBound...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                switch found.1.lowercased() {
                case "作者", "author": if author == nil { author = Self.name(value) }
                case "时长": if seconds == nil { seconds = FeedReader.seconds(value).nonzero }
                default: if published == nil { published = Self.moment(value) }
                }
            }
        }
    }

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
    /// What stands below the title: where it comes from, who wrote it, when it came out and how long it lasts.
    nonisolated static func facts(of document: ReaderDocument, _ item: ShelfItem) -> [String] {
        let written = ArticleFacts(in: document.body), author = document.author ?? written.author
        let source = item.source ?? "", kind = item.category.flatMap { $0.isEmpty ? nil : $0 } ?? (item.kind == .job ? "节目" : "文章")
        func day(_ moment: Int) -> String { Date(timeIntervalSince1970: Double(moment)).formatted(date: .long, time: .omitted) }
        return [source.isEmpty ? kind : source, author == source ? "" : author ?? "",
                (document.published ?? written.published).map(day) ?? "更新于 " + day(document.updated),
                (document.seconds ?? written.seconds).map(ArticleFacts.duration) ?? ""].filter { !$0.isEmpty }
    }
}
