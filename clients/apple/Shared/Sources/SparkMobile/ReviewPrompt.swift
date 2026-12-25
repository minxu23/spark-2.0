import Foundation

/// What a model is asked for a report about several articles, and how its title is read.
/// After Spark 1.0 (`ReviewRunner.swift`, d894c42). The prompts are taken over word by word.
enum ReviewPrompt {
    static let maxReadItems = 60
    static let maxTopicItems = 30
    static let maxOldItems = 25
    static let maxNewItems = 40
    static let maxClipItems = 60
    static let maxRelatedItems = 20
    static let maxPicked = 20
    static let pickedBudget = 60_000      // 所有文章加起来给模型多少字

    /// An article as a report sees it.
    struct Item: Codable, Sendable, Equatable {
        let id, title, show: String
        /// yyyyMMdd, empty when nobody knows.
        let date: String
        /// When the person collected it, as yyyy-MM-dd.
        let collected: String
        let tldr: String
        /// The summary, or the beginning of the text where there is none.
        let body: String
        /// The text itself, only for a report about chosen articles.
        var text = ""
        /// The thoughts, highlights and notes of the person.
        var notes = ""
        /// Read to the end, or without a summary that could have been enough.
        var isRead = false
        /// Nil in what an earlier version chose.
        var tags: [String]?
    }

    static let style = """
    写法要求：
    - 用平实的中文，像给自己写的读书笔记。不要开场白和收尾总结，不写「值得注意的是」「总的来说」「综上所述」「不难看出」这类套话，不用排比和感叹。
    - 每个判断后面括号注明出处：节目名和标题（材料里给的那个）。材料里没有的事实不要补，不确定的就说不确定。
    - 用 Markdown：二级标题分节，下面用短段落或列表。不要表格以外的花样格式，不要 emoji。
    """

    static func ymd(_ date: Date) -> ReviewLead.YMD {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func fmtDate(_ d: String) -> String {
        d.range(of: #"^\d{8}$"#, options: .regularExpression) != nil
            ? "\(d.prefix(4))-\(d.dropFirst(4).prefix(2))-\(d.suffix(2))" : "日期不详"
    }

    static func cut(_ text: String, _ n: Int) -> String {
        let t = RX.sub(#"\n{3,}"#, "\n\n", text).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count <= n ? t : String(t.prefix(n)).trimmingCharacters(in: .whitespaces) + "……"
    }

    static func source(_ it: Item) -> String { "《\(it.title)》（\(it.show.isEmpty ? "来源不详" : it.show)，\(fmtDate(it.date))）" }

    static let readingTitleRule = "第一行写：TITLE: <这段时间主要读的是什么，一个短语，不超过 16 字，挑分量最重的一两个话题，比如「AI 安全与芯片出口」；不写时间，不带书名号和句号>"
    static let clipsTitleRule = "第一行写：TITLE: <这段时间主要在关注什么，一个短语，不超过 16 字，挑存得最多、最上心的一两个话题，比如「机器人量产与具身智能」；不写时间，不带书名号和句号>"
    static func topicTitleRule(_ topic: String) -> String {
        "第一行写：TITLE: <一个短语点出「\(topic)」这条线是怎么走的，必须带上「\(topic)」，不超过 24 字，比如「\(topic) 从理论设想走到实验验证」；不带书名号和句号>"
    }
    static func reading(_ items: [Item], total: Int, period: String) -> String {
        let blocks = items.enumerated().map { i, it -> String in
            let deep = !it.notes.isEmpty || it.isRead
            var part = ["[\(i + 1)] \(source(it))　读了：\(it.isRead ? "全文" : "小结")" + (deep ? "（读得深）" : "（只看了小结）")]
            if !it.tldr.isEmpty { part.append("一句话：\(it.tldr)") }
            if !it.notes.isEmpty { part.append(it.notes) }
            if !it.body.isEmpty { part.append("小结摘录：\n" + cut(it.body, 900)) }
            return part.joined(separator: "\n")
        }
        return """
        你在帮我做一次阅读复盘，时间范围是\(period)。下面是这段时间我读过的内容（按最近一次读的先后排）。

        这份复盘回顾的是我读了什么，不是这段时间新出了什么：只根据「读过的」来写，不要写成新内容清单。标着「读得深」的（读了整理稿、文字记录、全文，或者划了线、写了读后感）是重点，「只看了小结」的一笔带过。

        \(readingTitleRule)
        从第二行开始写这几节：
        ## 这段时间读了什么
        按话题归成几组（不按节目），每组一两句话说清楚我在读什么、读到多深，列出对应的篇目。
        ## 主要收获
        挑出最有分量的 5 到 8 条认识或事实，每条一两句，注明出处。我写了读后感的以读后感为准，其次是我划的线、高亮和批注，再其次是读得深的。
        ## 反复出现的话题和分歧
        哪些话题在不同节目里反复被提到，各方说法一致还是有分歧。

        \(style)

        ===== 读过的（共 \(total) 篇，下面列了 \(items.count) 篇）=====
        \(blocks.isEmpty ? "（这段时间没有阅读记录）" : blocks.joined(separator: "\n"))

        """
    }

    // MARK: 主题来龙去脉

    static func topic(_ topic: String, _ items: [Item]) -> String {
        let sorted = items.sorted { ($0.date.isEmpty ? "99999999" : $0.date) < ($1.date.isEmpty ? "99999999" : $1.date) }
        let blocks = sorted.enumerated().map { i, it -> String in
            var part = ["[\(i + 1)] \(source(it))"]
            if !it.tldr.isEmpty { part.append("一句话：\(it.tldr)") }
            if !it.body.isEmpty { part.append(cut(it.body, 1000)) }
            return part.joined(separator: "\n")
        }
        return """
        下面是我笔记库里跟「\(topic)」相关的内容，按时间先后排列。请复盘这个主题的来龙去脉。

        \(topicTitleRule(topic))
        从第二行开始写这几节：
        ## 时间线
        按时间列出关键节点：谁在什么时候说了什么、发生了什么，一条一行，注明出处。
        ## 说法是怎么变的
        早期的主流看法是什么，后来哪里变了、因为什么变的。
        ## 分歧和转折点
        各方在哪些问题上意见不同；哪些事件或数据改变了讨论的方向。
        ## 现在的共识和悬而未决的问题
        到最近这批材料为止，哪些已经比较确定，哪些还在争。

        \(style)

        ===== 材料（共 \(items.count) 篇）=====
        \(blocks.map { "\n" + $0 }.joined(separator: "\n"))

        """
    }

    // MARK: 观点检验

    struct Claim: Codable, Sendable { let claim: String; let who: String; let horizon: String; let source: Item }

    static func extraction(_ old: [Item], _ topic: String, limit: Int = 30) -> String {
        let blocks = old.enumerated().map { i, it in "[\(i + 1)] \(source(it))\n\(cut(it.body.isEmpty ? it.tldr : it.body, 1500))" }
            .joined(separator: "\n\n")
        return """
        下面是我笔记库里较早的一批节目和文章的小结。请从中摘出嘉宾或作者对未来的判断和预测：
        有明确指向、过一段时间能检验的（比如「X 会在两年内发生」「Y 路线会胜出」「Z 公司会如何」），不要泛泛的观点和事实陈述。

        每条输出一行 JSON，字段：
        {"claim": "判断内容（一句话，保留原意）", "who": "谁说的", "source": 材料编号（数字）, "horizon": "说的时间范围，没说就写空串"}
        只输出 JSON 行，不要别的文字。最多 \(limit) 条，挑最具体、最有分量的。
        \(topic.isEmpty ? "" : "只摘跟「\(topic)」有关的。\n")
        ===== 材料 =====
        \(blocks)

        """
    }

    static func claims(in raw: String, of old: [Item], limit: Int = 30) -> [Claim] {
        var out: [Claim] = []
        for line in raw.split(separator: "\n") {
            let l = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t,"))
            guard l.hasPrefix("{"), let o = try? ForeignJSON.object(Data(l.utf8)) as? [String: Any] else { continue }
            let src = (o["source"] as? Int) ?? Int("\(o["source"] ?? "")") ?? 0
            guard src >= 1, src <= old.count, let claim = o["claim"].map({ "\($0)" }), !claim.isEmpty else { continue }
            out.append(Claim(claim: claim, who: o["who"].map { "\($0)" } ?? "", horizon: o["horizon"].map { "\($0)" } ?? "", source: old[src - 1]))
        }
        return Array(out.prefix(limit))
    }

    static func verdict(_ claims: [Claim], _ new: [Item], _ topic: String) -> String {
        let cl = claims.enumerated().map { i, c in
            "[C\(i + 1)] \(c.claim)（\(c.who.isEmpty ? "说话人不详" : c.who)，\(source(c.source))\(c.horizon.isEmpty ? "" : "，时间范围：" + c.horizon)）"
        }.joined(separator: "\n")
        let ev = new.enumerated().map { i, it in "[E\(i + 1)] \(source(it))\n\(it.tldr)\n\(cut(it.body, 700))" }.joined(separator: "\n\n")
        return """
        下面左边是较早时候嘉宾和作者做出的判断与预测，右边是之后进来的节目和文章的小结。\(topic.isEmpty ? "" : "主题是「\(topic)」。")
        请逐条检验这些判断。

        请写这几节：
        ## 检验结果
        一个 Markdown 表格，列：判断（含谁说的、出处）｜结论｜依据。结论只能是：应验、部分应验、被推翻、尚无定论。
        依据写清楚是后来哪篇材料（出处）说了什么；后来的材料里没提到的就写「尚无定论」，不要凭常识判断。
        ## 几点观察
        谁的判断更靠谱、哪类预测容易落空、有没有大家都没料到的变化。三到五条。

        \(style)

        ===== 较早的判断（共 \(claims.count) 条）=====
        \(cl)

        ===== 之后进来的材料（共 \(new.count) 篇）=====
        \(ev.isEmpty ? "（这段时间之后没有相关的新材料）" : ev)

        """
    }

    // MARK: 剪藏复盘

    static func clips(_ clips: [Item], period: String, earlier tags: [Topics.Topic], related: [Item]) -> String {
        let blocks = clips.enumerated().map { i, c in
            var part = ["[\(i + 1)] 《\(c.title)》（\(c.show.isEmpty ? "来源不详" : c.show)，\(c.collected) 存）"]
            if let tags = c.tags, !tags.isEmpty { part.append("标签：" + tags.joined(separator: "、")) }
            if !c.notes.isEmpty { part.append(c.notes) }
            if !c.body.isEmpty { part.append(cut(c.body, 600)) }
            return part.joined(separator: "\n")
        }.joined(separator: "\n\n")
        let earlier = tags.isEmpty ? "（这段时间以前没有剪藏，或者都没打标签）" : tags.prefix(30).map { "\($0.name)（\($0.count) 篇）" }.joined(separator: "、")
        let more = related.map { "- \(source($0))：\($0.tldr.isEmpty ? "（没有一句话总结）" : $0.tldr)" }.joined(separator: "\n")
        return """
        你在帮我做一次剪藏复盘，时间范围是\(period)。剪藏是我在手机上看到觉得值得留下、主动存下来的文章，最能说明我这段时间在关注什么。有些篇后面带着「我的读后感」「我的划线和批注」，那是我读完自己留下的，比摘要更能说明我看重什么。

        \(clipsTitleRule)
        从第二行开始写这几节：
        ## 这段时间在关注什么
        把这些剪藏按话题归成 3 到 6 组（不按来源），每组一两句话说清我在追的是什么问题，列出对应的篇目。
        ## 各个话题的要点
        每个话题挑最有分量的几条事实或观点，每条一两句，注明出处。先用我自己留下的：写了读后感的以读后感为准，其次是我划的线和批注，再其次是备注；这些都没有的才从摘要里挑。
        ## 关注点的变化
        跟这段时间以前的剪藏（下面给了以前各标签的篇数）比，哪些是新冒出来的关注点，哪些在持续，哪些淡了。以前没有剪藏就写「这是第一次剪藏复盘，还没有可比的」。
        ## 值得接着看的
        从「笔记库里相关的内容」里挑 3 到 6 篇跟这些话题最相关的，说明为什么值得看。列表为空就写「笔记库里暂时没有相关的新内容」。
        ## 可以继续追的问题
        3 到 5 个值得接着跟的问题，每个一句话，写成以后能用来检索或订阅的样子。

        \(style)

        ===== 这段时间的剪藏（共 \(clips.count) 篇）=====
        \(blocks)

        ===== 这段时间以前的剪藏，各标签的篇数 =====
        \(earlier)

        ===== 笔记库里相关的内容（这段时间进来的，按标签匹配，共 \(related.count) 篇）=====
        \(more.isEmpty ? "（无）" : more)

        """
    }

    // MARK: 主题综述

    static let maxTagItems = 40
    static func limitNote(_ total: Int) -> String { "这个主题共 \(total) 篇，这里只读了最近 \(maxTagItems) 篇" }

    /// From the newest to the oldest. `kinds` says what each of them is.
    static func tag(_ tag: String, _ items: [Item], kinds: [String], total: Int) -> String {
        let blocks = zip(items, kinds).enumerated().map { i, each -> String in
            let (item, kind) = each
            var part = ["[\(i + 1)] \(kind)　\(source(item))"]
            if !item.tldr.isEmpty { part.append("一句话：\(item.tldr)") }
            let body = cut(item.body, 1000)
            if !body.isEmpty { part.append(body) }
            return part.joined(separator: "\n")
        }
        let isCut = total > items.count
        let lead = isCut ? "第二行单独写一句：「\(limitNote(total))。」然后再写这几节：" : "从第二行开始写这几节："
        return """
        下面是我笔记库里带着「\(tag)」这个标签的内容，按日期从新到旧排列。请把它们放在一起，写一份主题综述。

        第一行写：TITLE: <一个短语点出「\(tag)」这批内容合起来讲的是什么，必须带上「\(tag)」，不超过 24 字，比如「\(tag) 的几条主线和分歧」；不带书名号和句号>
        \(lead)
        ## 这些内容合起来在讲什么
        两三段，说清这批内容围绕的是什么问题、各自从什么角度谈。
        ## 互相印证的观点
        几条，每条一两句，写明哪几篇都支持这个看法，注明出处。
        ## 互相矛盾或有分歧的地方
        各方在哪些问题上说法不同，各自的依据是什么，注明出处。材料里没有分歧就写「没有」，不要硬凑。
        ## 值得接着追问的问题
        两三个，每个一句话。

        \(style)

        ===== 材料（\(isCut ? limitNote(total) : "共 \(items.count) 篇")）=====
        \(blocks.map { "\n" + $0 }.joined(separator: "\n"))

        """
    }

    // MARK: 综合小结

    /// 几篇一起给时，每篇的正文最多多少字
    static func share(of count: Int) -> Int { max(1500, min(6000, pickedBudget / max(count, 1))) }

    static func picked(_ items: [Item]) -> String {
        let each = share(of: items.count)
        let blocks = items.enumerated().map { i, c in
            var part = ["[\(i + 1)] 《\(c.title)》（\(c.show.isEmpty ? "来源不详" : c.show)，\(c.collected.isEmpty ? "日期不详" : c.collected)）"]
            if !c.notes.isEmpty { part.append(c.notes) }
            if !c.tldr.isEmpty { part.append("摘要：\n\(cut(c.tldr + "\n" + c.body, 1200))") }
            if !c.text.isEmpty { part.append("正文：\n\(cut(c.text, each))") }
            return part.joined(separator: "\n")
        }.joined(separator: "\n\n")
        return """
        下面是我挑出来的 \(items.count) 篇内容，想放在一起看。请写一份综合小结。

        第一行写：TITLE: <这份小结的标题，不超过 20 字，说清这组内容的主题，不要用某一篇的原标题，不要带书名号>
        从第二行开始写这几节：
        ## 这几篇在讲什么
        两三句话说清这组文章共同围绕的问题。如果其实是几个不相干的话题，就直说，并分组说明。
        ## 各篇要点
        每篇一个小标题（用文章标题），下面两到四条要点。带着「我的读后感」「我的划线和批注」的，要点先从这些里出，再补正文里别的；我写了备注的，结合备注说。
        ## 共识和分歧
        几篇之间说法一致的地方、互相矛盾或角度不同的地方，各自的依据是什么，注明出处。
        ## 放在一起看出来的
        单看一篇看不出、合起来才明显的：互相印证的趋势、互补的信息、还缺哪一块。三到五条。
        ## 可以继续追的问题
        3 到 5 个值得接着跟的问题，每个一句话。

        \(style)

        ===== 内容（共 \(items.count) 篇，按时间先后排）=====
        \(blocks)

        """
    }

    /// 模型第一行写的 TITLE: 标题拆出来
    static func splitTitle(_ raw: String) -> (title: String, body: String) {
        let s = raw + "\n"
        guard let r = s.range(of: #"^\s*\**TITLE\**[ \t]*[:：][^\n]*\n"#, options: [.regularExpression, .caseInsensitive]) else { return ("", raw) }
        let line = String(s[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        let title = line.drop { $0 != ":" && $0 != "：" }.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: " *《》\"「」"))
        return (String(title.prefix(40)), String(s[r.upperBound...]))
    }

    static func pickedTitle(_ firstTitle: String, count: Int) -> String {
        let t = firstTitle.count > 24 ? String(firstTitle.prefix(24)) + "…" : firstTitle
        return "综合小结：《\(t)》等 \(count) 篇"
    }
}
