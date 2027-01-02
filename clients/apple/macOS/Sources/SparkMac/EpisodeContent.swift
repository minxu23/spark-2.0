import Foundation
import SparkCore
import SparkMobile

/// What a file of an episode really holds. An excerpt is a line in the head like a summary, so that line says nothing.
enum EpisodeContent: Int, Comparable {
    /// What the feed said about it, and nothing of the episode itself.
    case intro
    /// Long, and nothing says of what. It counts neither as done nor as open.
    case unclear
    case words
    case summary

    static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }

    /// A description of a video has up to about this many characters; what was said in an episode has far more.
    static let longest = 6000

    static let headings: Set<String> = ["整理稿", "字幕", "字幕稿", "转录", "文字稿", "全文", "原文", "正文"]

    init(_ text: String) {
        let held = Held(text)
        self = held.summary ? .summary : held.words ? .words : held.body.count < Self.longest ? .intro : .unclear
    }

    /// Both are asked of on their own, because a file can have one of them without the other.
    struct Held {
        var summary = false, words = false
        /// The text without its head.
        let body: String

        init(_ text: String) {
            var head: [Substring] = [], rest = text[...]
            if text.hasPrefix("---\n"), let end = text.range(of: "\n---\n") {
                head = text[..<end.lowerBound].split(separator: "\n")
                rest = text[end.upperBound...]
            }
            body = String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
            let lines = body.components(separatedBy: .newlines)
            summary = head.contains("spark_summary: complete") || MediaQuickRead.summarySection(in: body) != nil
                || ArticleSummaryInput.summarySection(lines) != nil
            words = head.contains(where: { $0.hasPrefix("spark_subtitles:") || $0.hasPrefix("spark_transcript") || $0.hasPrefix("spark_edition:") })
                || lines.indices.contains { index in
                    Article.localHeading(lines[index]).map { EpisodeContent.headings.contains($0.title.trimmingCharacters(in: .whitespaces)) } == true
                        && lines.dropFirst(index + 1).contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                }
        }

        /// Whether nothing that is in `other` would be missed here.
        func covers(_ other: Held) -> Bool {
            let isMore = other.summary || other.words || other.body.count >= EpisodeContent.longest
            return !isMore || (!other.summary || summary) && (!other.words || words) && body.count >= other.body.count
        }
    }
}

/// Which episode of the library one is that a phone or tablet brings, which collected it from a subscription of its own.
/// The same title alone never says so.
enum ArrivingEpisode {
    static func video(of article: Article) -> Set<String> {
        var values = [article.meta.episodeURL?.absoluteString, article.meta.feedID].compactMap { $0 }
        for line in head(article) {
            if line.hasPrefix("url: ") { values.append(field(line)) }
        }
        var found = Set(values.compactMap(EpisodeIndex.video))
        for line in head(article) where line.hasPrefix("spark_video: ") { found.insert(field(line)) }
        return found
    }

    /// The marks of the addresses that the sound of this one came from.
    private static func sounds(of article: Article) -> Set<String> {
        var found = [String]()
        for line in head(article) where line.hasPrefix("audio_url: ") { found.append(field(line)) }
        // A list of sounds keeps the address in the text.
        for text in article.originals.values {
            for link in text.matches(of: /\[媒体\]\(<([^>\n]+)>\)/) { found.append(String(link.1)) }
        }
        return Set(found.compactMap(BatchTask.Item.mark(ofSound:)))
    }

    private static func head(_ article: Article) -> [Substring] {
        guard let text = article.originals.values.first, text.hasPrefix("---\n") else { return [] }
        return Array(text.split(separator: "\n").dropFirst().prefix(while: { $0 != "---" }))
    }

    private static func field(_ line: Substring) -> String {
        let value = line.drop { $0 != " " }.dropFirst()
        return (try? JSONDecoder().decode(String.self, from: Data(value.utf8))) ?? String(value)
    }

    private static func pages(of article: Article) -> Set<String> {
        let values = [article.meta.episodeURL?.absoluteString].compactMap { $0 } + head(article).filter { $0.hasPrefix("url: ") }.map(field)
        return Set(values.compactMap(EpisodeIndex.address))
    }

    /// Nil when there is none or it is not certain which one.
    static func find(_ change: MacShare.Change, in library: LocalLibrary) -> Article? {
        let video = change.video ?? change.link.flatMap(EpisodeIndex.video)
        guard ["播客", "会议"].contains(change.category) || video != nil else { return nil }
        let episodes = library.articles.filter { ["播客", "会议"].contains($0.kind) && !$0.isShowSummary && $0.documents.count == 1 }
        /// The one with this sign. Several of them say nothing.
        func only(_ test: (Article) -> Bool) -> (found: Article?, several: Bool) {
            let all = episodes.filter(test)
            return (all.count == 1 ? all[0] : nil, all.count > 1)
        }
        func differs(_ article: Article) -> Bool {
            let own = self.video(of: article)
            return video.map { !own.isEmpty && !own.contains($0) } ?? false
        }
        if let video {
            let one = only { self.video(of: $0).contains(video) }
            if one.found != nil || one.several { return one.found }
        }
        if let audio = change.audio.flatMap(BatchTask.Item.mark(ofSound:)) {
            let one = only { article in !differs(article) && sounds(of: article).contains(audio) }
            if one.found != nil || one.several { return one.found }
        }
        // Some shows give every episode the address of the show, also two of one day. So the title has to agree as
        // well, and an episode that is known to have another sound is not it.
        guard let page = change.link.flatMap(EpisodeIndex.address), URLComponents(string: page).map({ $0.path.count > 1 }) == true,
              let found = only({ pages(of: $0).contains(page) }).found, !differs(found),
              change.title == MacShare.title(found.title) else { return nil }
        let heard = sounds(of: found)
        if !heard.isEmpty, change.audio.flatMap(BatchTask.Item.mark(ofSound:)).map(heard.contains) != true { return nil }
        if let there = change.published, let own = found.meta.published {
            guard Calendar.current.isDate(own, inSameDayAs: Date(timeIntervalSince1970: Double(there))) else { return nil }
        }
        return found
    }

    /// The letters and digits alone, to see whether one text is taken from another.
    static func bare(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// The sections of the text of a phone, without what it says about the article before them.
    static func sections(_ body: String) -> String? {
        let lines = body.components(separatedBy: "\n")
        guard let first = lines.firstIndex(where: { Article.localHeading($0) != nil }) else { return nil }
        return lines[first...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
