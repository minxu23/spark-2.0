import Foundation
import SparkCore
import NaturalLanguage

/// An article about the same thing, and the words that say so.
public struct Kin: Identifiable, Equatable, Sendable {
    public let item: ShelfItem
    public let words: [String]
    public var id: ShelfItem.Key { item.key }
}

/// Finds articles about the same things by the words they share. No model reads them.
/// Based on `related` in `packages/foundation/library.py` and of Android's `Related.kt`. Their tests use the same titles.
enum Related {
    struct Text: Sendable { let id, title, opening: String }

    static let most = 3
    /// The newest ones that are looked at.
    static let compared = 1000

    static func find(_ focus: Text, _ others: [Text], most: Int = most) -> [(id: String, words: [String])] {
        let heading = cleaned(focus.title), own = heading + "\n" + cleaned(focus.opening)
        let ownLatin = latin(own), title = Set(terms(heading)), names = others.map(\.title).joined(separator: "\n").lowercased()
        let terms = terms(own).filter { (title.contains($0) || names.contains($0)) && !RX.sub(empty, "", $0).isEmpty }.prefix(300)
        let chinese = terms.filter(isChinese), known = Set(terms)
        var counts = [String: Int]()
        let compared = others.map { one in
            let text = cleaned(one.title) + "\n" + cleaned(one.opening), words = latin(text)
            let hits = chinese.filter { text.contains($0) } + words.filter(known.contains)
            for term in hits { counts[term, default: 0] += 1 }
            return (one: one, text: text, latin: words, hits: hits)
        }
        // What much of the library says is no sign of a common subject. A word of the title may be more frequent.
        var rare = [String: Double]()
        for (term, count) in counts where count <= max(8, others.count / (title.contains(term) ? 3 : 10)) {
            rare[term] = (title.contains(term) ? 2 : 1) * log(1 + Double(others.count) / Double(count))
        }
        let original = NLTokenizer(unit: .word), candidate = NLTokenizer(unit: .word)
        original.setLanguage(.simplifiedChinese)
        candidate.setLanguage(.simplifiedChinese)
        original.string = own
        let found = compared.compactMap { found -> (value: Double, id: String, words: [String])? in
            guard found.hits.contains(where: { rare[$0] != nil }) else { return nil }
            candidate.string = found.text
            let name = cleaned(found.one.title)
            var weight = [(word: String, value: Double)]()
            for word in shared(heading, found.text, found.latin) + shared(name, own, ownLatin) where !weight.contains(where: { $0.word == word }) && tells(word, heading, name) {
                // A common substring can start or end inside a word in either article.
                if isChinese(word) && (!bounded(word, in: own, original) || !bounded(word, in: found.text, candidate)) { continue }
                let value = rare.reduce(0) { $0 + ((isChinese(word) ? word.contains($1.key) : word == $1.key) ? $1.value : 0) }
                if value > 0 { weight.append((word, value)) }
            }
            // A piece of a longer shared word says nothing more.
            let words = weight.filter { one in !weight.contains { $0.word != one.word && $0.word.contains(one.word) } }
                .enumerated().sorted { ($1.element.value, $0.offset) < ($0.element.value, $1.offset) }.map(\.element)
            guard !words.isEmpty else { return nil }
            let reasons = words.prefix(2).map { hit -> String in
                let term = hit.word
                if !isChinese(term) {
                    for suffix in [" labs", " research", " technologies"] where own.contains(term + suffix) && found.text.contains(term + suffix) {
                        let phrase = term + suffix
                        for title in [focus.title, found.one.title] {
                            if let range = title.range(of: phrase, options: .caseInsensitive) { return String(title[range]) }
                        }
                    }
                }
                return term.count <= 24 ? term : term.prefix(24) + "…"
            }
            return (words.reduce(0) { $0 + $1.value }, found.one.id, reasons)
        }
        return found.enumerated().sorted { ($1.element.value, $0.offset) < ($0.element.value, $1.offset) }.prefix(most).map { ($0.element.id, $0.element.words) }
    }

    private static func isChinese(_ word: String) -> Bool { word.unicodeScalars.first.map { ("\u{3400}"..."\u{9fff}").contains($0) } == true }
    private static func words(_ text: String) -> [String] { RX.all(word, text).map { $0[0] } }
    private static func latin(_ text: String) -> Set<String> {
        Set(words(text).lazy.filter { !isChinese($0) }.map { RX.sub("[.-]+$", "", $0) }.filter { $0.count > 2 && !common.contains($0) })
    }
    /// The runs of Chinese characters are split into pairs, because Chinese has no spaces to split at.
    private static func terms(_ text: String) -> [String] {
        var seen = Set<String>()
        let pairs = words(text).filter(isChinese).flatMap { run in zip(run, run.dropFirst()).map { String([$0, $1]) } }
        return (latin(text).sorted() + pairs).filter { seen.insert($0).inserted }
    }

    /// The longest pieces of this text that the other one has too.
    private static func shared(_ text: String, _ other: String, _ otherLatin: Set<String>) -> [String] {
        var found = latin(text).intersection(otherLatin).sorted()
        for run in words(text).filter(isChinese).map(Array.init) {
            var start = 0
            while start < run.count - 1 {
                var end = start + 2
                while end <= run.count, other.contains(String(run[start..<end])) { end += 1 }
                let size = end - 1 - start
                if size > 1 { found.append(size > 2 ? RX.sub(edges, "", String(run[start..<(end - 1)])) : String(run[start..<(end - 1)])) }
                start = max(end - 1, start + 1)
            }
        }
        return found
    }

    private static func bounded(_ term: String, in text: String, _ tokenizer: NLTokenizer) -> Bool {
        var start = text.startIndex
        while let range = text.range(of: term, range: start..<text.endIndex) {
            if tokenizer.tokenRange(at: range.lowerBound).lowerBound == range.lowerBound,
               tokenizer.tokenRange(at: text.index(before: range.upperBound)).upperBound == range.upperBound { return true }
            start = range.upperBound
        }
        return false
    }

    // Both local matches and server suggestions are displayed as reasons.
    static func useful(_ word: String) -> Bool {
        let term = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty, !term.contains("://"), !term.contains("/"), !common.contains(term),
              !["lab", "labs", "inc", "ltd", "com", "www", "之父"].contains(term),
              !term.hasSuffix("之"), !term.hasSuffix("最") else { return false }
        if isChinese(term) && RX.sub(empty, "", term).isEmpty { return false }
        return term.wholeMatch(of: /(?:\d[\d.,]*\s*)?(?:[千万亿]\s*)*(?:美元|人民币|元|欧元|港元|英镑|日元|%|％)/) == nil
            && term.wholeMatch(of: /\d[\d.,]*(?:\s*(?:million|billion|trillion))?(?:\s*(?:usd|eur|cny|hkd|jpy|gbp|kw|mw|gw|kwh|mwh|gwh))?/) == nil
            && (!term.contains(".") || RX.groups("^" + bareAddress + "\\.?$", term) == nil)
    }

    private static func cleaned(_ text: String) -> String {
        let stripped = RX.sub(address, " ", text.lowercased())
        guard stripped.contains(".") else { return stripped }
        return RX.sub(bareAddress, " ", stripped)
    }

    /// Whether a word from one of the titles, which the other article has too, names a subject.
    private static func tells(_ word: String, _ heading: String, _ title: String) -> Bool {
        guard useful(word) else { return false }
        guard isChinese(word) else { return true }
        let left = RX.sub(empty, "", word).count
        // A short word is often chance, unless both are named after it.
        return left > 0 && (left > 1 && word.count > 2 || heading.contains(word) && title.contains(word))
    }

    // Words that say nothing about a subject.
    private static let common = Set("""
        a able about above across actually after again against ago all almost alone along already also although always am among
        an and another any anyone anything are around as ask at available away back based be became because become been before began behind being below
        best better between big both but by call called came can cannot case change come could day days did different do does doing done down during
        each early easy either else end enough especially even ever every everyone everything example far few find first five following for found four
        from full further gave general get getting give given go goes going good got great had half hard has have having he help her here high him his
        how however if important in include including inside instead into is it its itself just keep kind know known large last late later least less let
        like likely little long longer look looking lot low made main make makes making many may maybe me mean means might more most much multiple must my
        near need needs never new next no nor not nothing now number of off often old on once one only onto open or other others our out outside over own
        part people per perhaps place point possible put quite rather read real really recent right run said same say says second see seem seems seen
        set several she should show shows simple simply since six small so some someone something sometimes soon start still such take taken takes ten
        than that the their them themselves then there therefore these they thing things think this those though three through thus time times to today
        together too took top toward towards try trying turn two under until up upon us use used useful using usually various version very via want wants
        was way ways we week weeks well went were what whatever when where whether which while who whole whose why will with within without work works
        would year years yes yet you your yours don doesn didn isn aren wasn weren won wouldn couldn shouldn hasn haven hadn ain
        article episode podcast interview review newsletter conversation daily weekly
        million billion trillion usd eur cny hkd jpy gbp kw mw gw kwh mwh gwh
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let empty = """
        我们 你们 他们 它们 自己 大家 可以 一个 一些 一种 一样 一直 这个 这些 这种 这样 这里 那个 那些 那样
        什么 怎么 怎样 如何 为何 为什么 因为 所以 但是 不过 而且 或者 以及 如果 虽然 然后 还是 只是 就是 不是 没有 已经 正在 开始 通过 进行 需要 可能 应该 非常
        比较 更多 很多 其他 其中 之后 之前 时候 今天 昨天 今年 去年 目前 现在 最近 关于 对于 由于 问题 认为 表示 使用 提到 内容 文章 第一 第二 第三 是否
        公司 市场 增长 下降 公布 发布 超过 影响 预期 报告 持续 提高 提升 达到 继续 成为 出现 带来 包括 主要 重要 不同 相关 情况 方面 方式 工作 发展
        未来 时间 部分 其实 觉得 知道 看到 一次 两个 三个 每天 每年 几个 同时 之间 左右 以上 以下 以来 仍然 不会 不能 不要 只有 只要 还有 除了 为了 根据 作为 目的 了解 存在 建议 记录
        """.split(whereSeparator: \.isWhitespace).joined(separator: "|") + "|[的了是在也都就着吗呢吧这那]"
    private static let edges = "^[的了]+(?=..)|[的了吗呢吧]+$"
    private static let address = #"(?:https?://|www\.)[^\s<>()\x{3000}-\x{9fff}]+|data:[^\s<>()]+"#
    // A path or port can identify a URL with any suffix. For a bare dotted name,
    // limit the suffixes to keep technical terms such as Node.js.
    private static let bareAddress = #"(?<![a-z0-9.-])(?:[a-z0-9-]+\.)+(?:(?:com|cn|net|org|io|ai|co|app|dev|edu|gov|info|me|xyz)(?![a-z0-9-]|\.[a-z0-9-])|[a-z]{2,63}(?=:\d|[/\?#]))(?::\d+)?(?:[/\?#][^\s<>()\x{3000}-\x{9fff}]*)?"#
    /// Words of letters, and runs of Chinese characters. Japanese syllables are left out, because nothing separates words there.
    private static let word = #"[\p{L}&&[^\x{3040}-\x{30ff}\x{3400}-\x{9fff}]](?:[[\p{L}\p{N}]&&[^\x{3040}-\x{30ff}\x{3400}-\x{9fff}]]|[.+#-])+|[\x{3400}-\x{9fff}]{2,}"#
}
