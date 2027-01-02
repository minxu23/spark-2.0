import Foundation

/// Finds the articles about a topic, after Spark 1.0 (`TopicSearch.swift`, d894c42). The prompts are taken over word by word.
///   1. 看主题词在库里怎么用，一次模型调用判断含义、扩成带权重的检索词
///   2. 本地全文打分（BM25 变体，中文子串计数，英文带词边界）
///   3. 打分靠前的 60 篇交给模型判相关度
/// 主题有几种含义时，按资料库里用得最多的一种接着检索，写明按哪种。
enum TopicSearch {
    static let defaultCandidates = 60
    static let bm25K1 = 1.4
    static let bm25B = 0.72
    static let contextSnippets = 14
    static let contextWidth = 160
    static let recentNoteDays = 90
    static let recentWeight = 3.0
    static let autoShare = 0.8
    static let screenBatch = 15

    static let expandPrompt = """
    你是检索助手。用户要在自己的中英文混排技术笔记库（科技播客整理稿、行业文章、论文、大会记录）里，找出与下面主题相关的笔记。

    主题：{topic}
    {contexts}{activity}
    ## 第一步：判断主题指什么
    - 主题是缩写或多义词时，列出它在这个库里实际出现的各种含义（依据上面的原文片段）；
      用户近期关注明显指向某个片段里没有的含义时，也把它列出来；这个词广为人知的其他含义
      （比如 RSI 在金融里是相对强弱指标）即使片段里没有，也列出来，片段编号写 -，方便用户改选。
      真没有歧义的（比如"推理成本"）就只列一个。
    - 最多 4 个含义，用 A、B、C、D 编号，每个一行：
      `含义|编号|简短名称（不超过 12 个字）|一句话说明|属于这个含义的片段编号，逗号分隔，没有就写 -`
    - 每个片段都归到某一个含义里。
    - 再写一行 `近期|编号`：用户近期的检索、报告、订阅明显指向哪个含义；看不出来就写 `近期|-`。
    - 示例（行首的「含义」「近期」不能省）：
      含义|A|混合专家模型|大模型里的 Mixture of Experts 架构|1,2,4
      含义|B|人名|片段里人名的一部分|3
      近期|A

    ## 第二步：给每个含义写检索词（用于全文关键词匹配）
    - 一行一个，格式严格为 `编号|权重|检索词`，权重只能是 3、2、1。
      3 = 这个含义的核心概念（命中基本就相关）；2 = 强相关术语、代表性公司/产品/技术名；1 = 弱相关线索词。
    - 中英文都要给：同一个概念的中文说法和英文说法**各占一行**，不要写在同一行里。
    - 给**具体**的词：公司名、产品名、芯片名、模型名、协议名、指标名。不要给"技术""趋势""发展""影响"这类泛词。
    - 不要给单个汉字，不要给长句：中文每个词不超过 12 个字，英文不超过 4 个单词。
    - 缩写要同时给出中英文全称和常见的其他写法。
    - 片段只用来判断含义：片段里顺带出现的人名、节目名、公司名不要当检索词，除非它本身就是这个含义公认的代表。
    - 每个含义 15-25 个词。

    只输出上面这些行，不要解释。

    """

    static let screenPrompt = """
    你是检索筛选助手。当前主题是：

    **{topic}**{meaning}

    下面是若干候选笔记的标题与全文命中片段。请逐条判断它与这个主题的相关度。

    相关度定义：
    5 = 核心材料，整篇都在讲这个主题
    4 = 高度相关，有大段直接讨论
    3 = 相关，有明确且可用的内容
    2 = 部分相关，只是顺带提到
    1 = 边缘，只有词面命中
    0 = 无关（命中的是同形词或完全不同的语境）

    输出格式严格为每行一条：`编号|相关度|不超过25字的理由`
    不要输出表头、解释或多余空行。编号必须与输入一致，每个候选都要有一行。

    {items}

    """

    struct Candidate: Codable, Sendable {
        let id, title, date, place, snippet: String
        var score = 0.0
        var relevance = -1
        /// What the model said about it, when it was judged.
        var reason: String? = nil
    }

    struct Sense: Sendable {
        var key: String
        var label: String
        var meaning: String
        var snippets: [Int]
        var estRecent = 0
        var estOlder = 0
        var terms: [(String, Int)] = []
    }

    /// The sense that is searched for, and its words with their weights.
    struct Sought: Codable, Sendable {
        struct Term: Codable, Sendable { let word: String; let weight: Int }
        let meaning: String
        let terms: [Term]
        /// Says so when the topic can mean several things.
        let remark: String
        /// The articles whose words the names of the meanings may repeat.
        let sampled: [String]
    }

    // MARK: 第一步：关键词扩展

    static func topicTokens(_ topic: String) -> [String] {
        RX.split(#"[\s,，、;；/]+"#, topic).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count > 1 }
    }

    static func isASCII(_ t: String) -> Bool { t.unicodeScalars.allSatisfy { $0.value < 128 } }

    private static func topicPatterns(_ topic: String) -> [NSRegularExpression] {
        let toks = topicTokens(topic)
        return (toks.isEmpty ? [topic.trimmingCharacters(in: .whitespaces)] : toks).compactMap { t in
            let e = NSRegularExpression.escapedPattern(for: t)
            return try? NSRegularExpression(pattern: isASCII(t) ? "(?<![A-Za-z0-9])\(e)(?![A-Za-z0-9])" : e, options: .caseInsensitive)
        }
    }

    struct Sample { var id: String; var text: String; var date: String; var folder: String; var recent: Bool }
    struct Contexts { var samples: [Sample]; var recentHits: Int; var olderHits: Int }

    /// 主题词原样出现的笔记，分近期 / 较早两层各抽一半片段（同 collect_contexts）
    static func collectContexts(_ topic: String, _ notes: [LibraryText], now: Date) throws -> Contexts {
        let pats = topicPatterns(topic)
        let cut = LibraryText.day(now.addingTimeInterval(-Double(recentNoteDays) * 86400))
        var recent: [(Sample, String)] = [], older: [(Sample, String)] = []
        for n in notes {
            try Task.checkCancellation()
            guard let text = try n.titled() else { continue }
            let ns = text as NSString
            var hit: NSRange?
            for p in pats {
                if let m = p.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) { hit = m.range; break }
            }
            guard let m = hit else { continue }
            let day = n.day
            // 偏移和长度按码点算（同 Python 的 text[start:start + width]），不会切在表情中间
            let at = text.unicodeScalars[..<String.Index(utf16Offset: m.location, in: text)].count
            let u = Array(text.unicodeScalars)
            let start = min(u.count, max(0, at - contextWidth / 2))
            let piece = String(String.UnicodeScalarView(u[start..<min(u.count, start + contextWidth)]))
            let s = Sample(id: n.id, text: RX.sub(#"\s+"#, " ", piece).trimmingCharacters(in: .whitespaces), date: day, folder: n.kind + "/" + n.source, recent: false)
            let key = RX.sub(#"\s+"#, "", n.title).lowercased()
            if !day.isEmpty && day >= cut { recent.append((s, key)) } else { older.append((s, key)) }
        }

        func sample(_ rows: [(Sample, String)], _ k: Int) -> [Sample] {
            var groups: [String: [(Sample, String)]] = [:], order: [String] = []
            for r in rows.sorted(by: { $0.0.date > $1.0.date }) {
                // 按来源分组
                let src = r.0.folder
                if groups[src] == nil { order.append(src) }
                groups[src, default: []].append(r)
            }
            var out: [Sample] = [], seen = Set<String>()
            while out.count < k, groups.values.contains(where: { !$0.isEmpty }) {
                for src in order {
                    while var g = groups[src], !g.isEmpty {
                        let r = g.removeFirst()
                        groups[src] = g
                        if !seen.contains(r.1) { seen.insert(r.1); out.append(r.0); break }
                    }
                    if out.count >= k { break }
                }
            }
            return out
        }

        let half = max(1, contextSnippets / 2)
        var rec = sample(recent, half)
        let old = sample(older, contextSnippets - rec.count)
        if old.count < contextSnippets - half { rec = sample(recent, contextSnippets - old.count) }
        let samples = rec.map { var s = $0; s.recent = true; return s } + old
        return Contexts(samples: samples, recentHits: recent.count, olderHits: older.count)
    }

    /// 认出含义行，返回去掉含义行之后的文本（同 _take_sense_lines）
    private static func takeSenseLines(_ raw: String, _ senses: inout [String: Sense], _ nSamples: Int) -> String {
        var rest: [String] = []
        // 同 Python 的 str.isdigit()：空串不算；汉字数字（一、二十）不算
        let isDigits: (String) -> Bool = { !$0.isEmpty && $0.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal || $0.properties.numericType == .digit } }
        for line in raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            var parts = RX.split(#"[|｜]"#, trimmed).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.first == "含义" { parts.removeFirst() }
            let isSense = parts.count >= 4 && parts[0].range(of: #"^[A-D]$"#, options: .regularExpression) != nil
                && (parts.last ?? "").range(of: #"^[\d,，、\s\-–—无]*$"#, options: .regularExpression) != nil
                && !trimmed.hasPrefix("近期")
            guard isSense else { rest.append(line); continue }
            let key = parts[0]
            var fields = Array(parts[1..<(parts.count - 1)])
            if fields.count >= 3, isDigits(fields[0]) { fields.removeFirst() }
            let label = fields.first ?? ""
            if label.isEmpty || isDigits(label) { rest.append(line); continue }
            if senses[key] != nil { continue }
            let ids = RX.all(#"\d+"#, parts.last ?? "").compactMap { Int($0[0]) }.filter { 1 <= $0 && $0 <= nSamples }
            senses[key] = Sense(key: key, label: String(label.prefix(30)), meaning: String(fields.dropFirst().joined(separator: "｜").prefix(200)), snippets: ids)
        }
        return rest.joined(separator: "\n")
    }

    private static func cleanTerms(_ pairs: [(String, Int)], _ topic: String) -> [(String, Int)] {
        var best: [String: Int] = [:]
        for (t, w) in pairs + topicTokens(topic).map({ ($0, 3) }) { best[t.lowercased()] = max(best[t.lowercased()] ?? 0, w) }
        return best.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(30).map { ($0.key, $0.value) }
    }

    /// 自动用哪个含义，还是要人选（同 _decide）。返回 (要不要问, 选的编号, 原因)
    private static func decide(_ senses: [Sense], _ recentPick: String) -> (ask: Bool, chosen: String, reason: String) {
        if senses.count == 1 { return (false, senses[0].key, "") }
        let by = Dictionary(uniqueKeysWithValues: senses.map { ($0.key, $0) })
        let score = by.mapValues { recentWeight * Double($0.estRecent) + Double($0.estOlder) }
        let total = score.values.reduce(0, +)
        let keys = senses.map(\.key)
        if total <= 0 {
            if let s = by[recentPick] { return (false, recentPick, "库里没有直接出现这个词，按你近期的关注理解为「\(s.label)」") }
            return (true, "", "库里没有直接出现这个词，它有几种常见含义")
        }
        let top = keys.max { score[$0]! < score[$1]! }!
        let recTop = keys.max { by[$0]!.estRecent < by[$1]!.estRecent }!
        let oldTop = keys.max { by[$0]!.estOlder < by[$1]!.estOlder }!
        if by[recentPick] != nil, recentPick != top {
            return (true, "", "库里多数按「\(by[top]!.label)」用，但你近期的检索/报告/订阅更像在关注「\(by[recentPick]!.label)」")
        }
        if recTop != oldTop, by[recTop]!.estRecent >= 2, by[oldTop]!.estOlder >= 2 {
            return (true, "", "最近 \(recentNoteDays) 天的笔记以「\(by[recTop]!.label)」为主，更早的以「\(by[oldTop]!.label)」为主")
        }
        return score[top]! / total >= autoShare ? (false, top, "") : (true, "", "库里几种含义都有不少")
    }

    static func analyze(_ topic: String, _ ctx: Contexts, ask: SpeechScript.Ask) async throws -> (senses: [Sense], ask: Bool, chosen: String, reason: String) {
        let samples = ctx.samples
        let ctxText = samples.isEmpty ? "\n库里没有找到这个词原样出现的地方，按常识判断含义。\n"
            : "\n库里出现这个词的原文片段（编号、日期）：\n" + samples.enumerated().map { i, r in
                "[\(i + 1)] (\(r.date.isEmpty ? "日期不详" : r.date)\(r.recent ? "，近期" : "")) \(r.text)" }.joined(separator: "\n") + "\n"
        var senses: [String: Sense] = [:]
        var terms: [String: [(String, Int)]] = [:]
        var recentPick = ""
        do {
            var raw = try await ask(SpeechScript.fill(expandPrompt, ["topic": topic, "contexts": ctxText, "activity": ""]), 2500, 180)
            raw = takeSenseLines(raw, &senses, samples.count)
            if let r = RX.first(#"(?m)^\s*近期\s*[|｜]\s*([A-D-])"#, raw), r != "-" { recentPick = r }
            for g in RX.all(#"(?m)^\s*(?:([A-D])\s*[|｜]\s*)?([321])\s*[|｜]\s*(.+?)\s*$"#, raw) {
                let key = g[1].isEmpty ? "A" : g[1], weight = Int(g[2]) ?? 1
                // 模型有时会把「英文|中文」塞在同一行，一律拆开
                for piece in RX.split(#"[|｜/、,，;；]+"#, g[3]) {
                    let term = piece.trimmingCharacters(in: CharacterSet(charactersIn: " `\"'（）()"))
                    if term.count > 1, term.count <= 40, !term.unicodeScalars.allSatisfy({ $0.properties.numericType == .decimal || $0.properties.numericType == .digit }) { terms[key, default: []].append((term, weight)) }
                }
            }
        } catch let error as ModelClient.Failure where error.isAboutText {
            senses = [:]; terms = [:]   // 模型不肯回答：退回主题本身的切词
        }
        for key in terms.keys where senses[key] == nil {
            senses[key] = Sense(key: key, label: String(topic.prefix(30)), meaning: "", snippets: [])
        }
        senses = senses.filter { terms[$0.key]?.isEmpty == false }
        if senses.isEmpty { senses = ["A": Sense(key: "A", label: String(topic.prefix(30)), meaning: "", snippets: [])] }

        let nRec = samples.filter(\.recent).count, nOld = samples.count - nRec
        var out: [Sense] = []
        for key in senses.keys.sorted() {
            var s = senses[key]!
            let rec = s.snippets.filter { samples[$0 - 1].recent }.count
            let old = s.snippets.count - rec
            s.estRecent = nRec > 0 ? Int((Double(ctx.recentHits * rec) / Double(nRec)).rounded()) : 0
            s.estOlder = nOld > 0 ? Int((Double(ctx.olderHits * old) / Double(nOld)).rounded()) : 0
            s.terms = cleanTerms(terms[key] ?? [], topic)
            out.append(s)
        }
        let d = decide(out, recentPick)
        return (out, d.ask, d.chosen, d.reason)
    }

    // MARK: 第二步：本地全文打分

    private static func asciiRegex(_ terms: [String]) -> NSRegularExpression? {
        guard !terms.isEmpty else { return nil }
        let parts = terms.map { t -> String in
            let pieces = RX.split(#"[\s\-]+"#, t.trimmingCharacters(in: .whitespaces)).filter { !$0.isEmpty }.map(NSRegularExpression.escapedPattern)
            let body = pieces.count > 1 ? pieces.joined(separator: #"[\s\-]?"#) : (pieces.first ?? NSRegularExpression.escapedPattern(for: t))
            return "(\(body)(?:e?s)?)"
        }
        return try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])(?:" + parts.joined(separator: "|") + ")(?![A-Za-z0-9])", options: .caseInsensitive)
    }

    private static func snippet(_ text: String, _ terms: [String], width: Int = 240) -> String {
        // 偏移和长度按码点算（同 Python 的 low.find 和 text[start:start + width]），不会切在表情中间
        let lowStr = text.lowercased()
        let low = lowStr as NSString
        var pos = NSNotFound
        for t in terms {
            let r = low.range(of: t.lowercased(), options: .literal)
            if r.location != NSNotFound, pos == NSNotFound || r.location < pos { pos = r.location }
        }
        let u = Array(text.unicodeScalars)
        let at = pos == NSNotFound ? 0 : lowStr.unicodeScalars[..<String.Index(utf16Offset: pos, in: lowStr)].count
        let start = pos == NSNotFound ? 0 : min(u.count, max(0, at - width / 3))
        let piece = String(String.UnicodeScalarView(u[start..<min(u.count, start + width)]))
        return RX.sub(#"\s+"#, " ", piece).trimmingCharacters(in: .whitespaces)
    }

    private static func count(_ needle: String, in hay: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var n = 0, range = hay.startIndex..<hay.endIndex
        // .literal：逐码比较，同 Python 的 str.count（不把 e+◌́ 和 é 当成同一个词）
        while let r = hay.range(of: needle, options: .literal, range: range) { n += 1; range = r.upperBound..<hay.endIndex }
        return n
    }

    static func scoreNotes(_ notes: [LibraryText], _ terms: [(String, Int)]) throws -> [Candidate] {
        guard !terms.isEmpty else { return [] }
        let words = terms.map(\.0)
        var weights: [String: Int] = [:]
        for (t, w) in terms { weights[t.lowercased()] = w }
        let asciiTerms = words.filter(isASCII), cjkTerms = words.filter { !isASCII($0) }
        let asciiRe = asciiRegex(asciiTerms)
        var rows: [(LibraryText, [String: Int], Int, String)] = []
        var df: [String: Int] = [:]
        var totalLen = 0
        for n in notes {
            try Task.checkCancellation()
            guard let text = try n.titled() else { continue }
            let low = text.lowercased(), titleLow = n.title.lowercased()
            var tf: [String: Int] = [:]
            for t in cjkTerms { let c = count(t.lowercased(), in: low); if c > 0 { tf[t.lowercased()] = c } }
            if let asciiRe {
                for m in asciiRe.matches(in: low, range: NSRange(location: 0, length: (low as NSString).length)) {
                    guard let gi = (1..<m.numberOfRanges).first(where: { m.range(at: $0).location != NSNotFound }) else { continue }
                    tf[asciiTerms[gi - 1].lowercased(), default: 0] += 1
                }
            }
            if tf.isEmpty { continue }
            // 标题命中是很强的信号，等价于正文里多出现 5 次
            for t in words { let tl = t.lowercased(); if titleLow.contains(tl), tf[tl] != nil { tf[tl]! += 5 } }
            let length = max(1, text.unicodeScalars.count)   // 篇幅按码点（同 Python 的 len）
            totalLen += length
            for k in tf.keys { df[k, default: 0] += 1 }
            rows.append((n, tf, length, snippet(text, words)))
        }
        guard !rows.isEmpty else { return [] }
        let nDocs = Double(max(notes.count, rows.count))
        let avgLen = Double(totalLen) / Double(rows.count)
        return rows.map { n, tf, length, snip in
            var score = 0.0
            for (term, freq) in tf {
                let d = Double(df[term]!)
                let idf = log(1 + (nDocs - d + 0.5) / (d + 0.5))
                let f = Double(freq)
                score += Double(weights[term] ?? 1) * idf * f * (bm25K1 + 1) / (f + bm25K1 * (1 - bm25B + bm25B * Double(length) / avgLen))
            }
            return Candidate(id: n.id, title: n.title, date: n.day, place: [n.kind, n.source].filter { !$0.isEmpty }.joined(separator: "/"), snippet: snip, score: (score * 1000).rounded() / 1000)
        }.sorted { $0.score > $1.score }
    }

    // MARK: 第三步：相关度筛选

    static func screen(_ topic: String, _ all: [Candidate], meaning: String, ask: @escaping SpeechScript.Ask) async throws -> [Candidate] {
        let batches = stride(from: 0, to: all.count, by: screenBatch).map { $0..<min($0 + screenBatch, all.count) }
        // 几批同时问，手机上等得短一些
        let results = try await SpeechScript.mapParallel(batches) { r -> (Range<Int>, String?) in
            let items = all[r].enumerated().map { i, c in
                "[\(i + 1)] 标题：\(c.title)\n    日期：\(c.date.isEmpty ? "未注明" : c.date)｜位置：\(c.place.isEmpty ? "." : c.place)\n    片段：\(c.snippet.prefix(240))"
            }.joined(separator: "\n\n")
            let prompt = SpeechScript.fill(screenPrompt, ["topic": topic, "meaning": meaning.isEmpty ? "" : "（指：\(meaning)）", "items": items])
            // 模型不肯判断的一批保持未判定，别的错误都停下
            do { return (r, try await ask(prompt, 2000, 300)) } catch let error as ModelClient.Failure where error.isAboutText { return (r, nil) }
        }
        var all = all
        for (r, raw) in results {
            for g in RX.all(#"(?m)^\s*\[?(\d+)\]?\s*[|｜]\s*([0-5])\s*[|｜]\s*(.*?)\s*$"#, raw ?? "") {
                guard let i = Int(g[1]), i >= 1, i <= r.count else { continue }
                all[r.lowerBound + i - 1].relevance = Int(g[2]) ?? -1
                all[r.lowerBound + i - 1].reason = g[3].isEmpty ? nil : String(g[3].prefix(60))
            }
        }
        for i in all.indices where all[i].relevance < 0 { all[i].relevance = 2 }
        return all.sorted { ($0.relevance, $0.score) > ($1.relevance, $1.score) }
    }

    // MARK: 编排

    @concurrent static func seek(_ topic: String, in notes: [LibraryText], now: Date, ask: SpeechScript.Ask) async throws -> Sought {
        let contexts = try collectContexts(topic, notes, now: now), a = try await analyze(topic, contexts, ask: ask)
        // Nobody is asked here, so the one that the library uses most is taken. Spark 1.0 takes the first one on a phone.
        let most = a.senses.dropFirst().reduce(a.senses[0]) { recentWeight * Double($1.estRecent) + Double($1.estOlder) > recentWeight * Double($0.estRecent) + Double($0.estOlder) ? $1 : $0 }
        let chosen = a.senses.first { $0.key == a.chosen } ?? most
        return Sought(meaning: chosen.meaning, terms: chosen.terms.map { .init(word: $0.0, weight: $0.1) },
                      remark: a.senses.count > 1 ? "「\(topic)」有几种含义（\(a.senses.map(\.label).joined(separator: "、"))），按「\(chosen.label)」检索" : "", sampled: a.senses.count > 1 ? contexts.samples.map(\.id) : [])
    }

    /// The best ones by their words. An article that was collected twice counts once.
    static func candidates(_ sought: Sought, in notes: [LibraryText]) throws -> [Candidate] {
        best(try scoreNotes(notes, sought.terms.map { ($0.word, $0.weight) }))
    }

    static func best(_ scored: [Candidate]) -> [Candidate] {
        var seen = Set<String>()
        return Array(scored.filter { seen.insert(RX.sub(#"\s+"#, "", $0.title).lowercased() + "|" + $0.date).inserted }.prefix(defaultCandidates))
    }
}
