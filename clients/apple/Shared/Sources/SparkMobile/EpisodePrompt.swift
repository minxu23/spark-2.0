import Foundation
import SparkCore

/// What a model is asked for the summary of an episode or an article, and how its answer is read.
/// After Spark 1.0 (`FeedRunner.swift`, 547c105). The prompts are taken over word by word.
enum EpisodePrompt {
    struct Summary: Sendable, Equatable {
        var tldr = "", body = ""
        var guests = [String](), topics = [String]()

        /// The tags of an article stand beside it and not in its summary.
        var withoutTopics: Self {
            var new = self
            new.topics = []
            return new
        }
    }

    /// The most characters of a text that are sent.
    static let most = 120_000

    // MARK: Episodes

    static let roleContext = "你是播客/视频节目内容编辑。下面是该节目其中一期内容（访谈/对谈/独白等）的自动语音转写文字记录，可能包含少量识别错误，请结合上下文合理理解。"
    static let tiers: [(String, String)] = [
        ("3-5 条，每条一句话", "2-4"),
        ("6-9 条，每条 1-2 句话，写出具体的论据、数据或例子", "3-6"),
        ("10-15 条，每条 2-3 句话展开：具体说了什么、依据是什么（数据/案例/人名/产品名保留原文）、为什么重要；要覆盖全期所有主要话题，不要只写前半段", "4-8"),
    ]


    static func clock(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds % 3600 / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func chineseShare(_ text: String) -> Double {
        var chinese = 0, all = 0
        for scalar in text.unicodeScalars {
            if (0x4e00...0x9fff).contains(scalar.value) { chinese += 1; all += 1 }
            else if (0x41...0x5a).contains(scalar.value) || (0x61...0x7a).contains(scalar.value) { all += 1 }
        }
        return all == 0 ? 0 : Double(chinese) / Double(all)
    }

    /// Longer episodes get more points.
    static func tier(seconds: Int, text: String) -> Int {
        var minutes = Double(seconds) / 60
        if minutes == 0, !text.isEmpty {
            let latin = text.prefix(5000).filter(\.isASCII).count
            minutes = Double(text.count) / (latin > 2500 ? 900 : 250)
        }
        return minutes <= 35 ? 0 : minutes <= 75 ? 1 : 2
    }

    static func episode(title: String, seconds: Int, paragraphs: [(Double, String)]) -> String {
        let plain = paragraphs.map(\.1).joined(separator: "\n"), zh = chineseShare(String(plain.prefix(5000))) > 0.5
        let hasTimes = paragraphs.contains { $0.0 > 0 }
        let text = hasTimes ? paragraphs.map { "[\(clock(Int($0.0)))] \($0.1)" }.joined(separator: "\n") : plain
        let (points, segments) = tiers[tier(seconds: seconds, text: plain)]
        let cap = most + (hasTimes ? 10 * paragraphs.count : 0)
        let prompt = "{role_context}\n\n单集标题：{title}\n时长：{duration}\n\n请用中文输出，严格按下面的格式（不要开场白和解释；各节标题照抄）：{zh_rule}\n写法：直接陈述内容和观点本身；需要交代是谁说的，就写说话人的名字（如「Huberman 认为」「索金解释」）。不要用「节目指出」「节目开篇提到」「节目用某研究说明」「本期强调」「演讲提到」「视频介绍」这类以节目、本期、演讲、视频为主语的转述口吻，也不要写「本文未核实」之类的编者按。\n\nTLDR: <一句话核心结论，不超过40字，不要markdown>\n嘉宾: <出场的主持人和嘉宾，逗号分隔，名字保留原文，看得出身份就在括号里注明；看不出来写\"无\">\n话题: <3-6 个关键话题，逗号分隔，每个 2-8 个字，可以直接当标签用>\n\n### 本期要点\n<{points}>\n\n### 分段\n<按内容自然分成 {segments} 段。每段一个四级标题 \"#### {segment_heading}\"，下面 2-4 条要点。>\n\n### 观点与分歧\n<多人对谈：谁持什么立场、分歧在哪里，每人一条；单人独白或访谈没有明显分歧，就写主讲人或嘉宾（写名字）的核心主张 2-3 条>\n\n### 值得记下的话\n<2-4 句原话，{quote_rule}，句末注明说话人{quote_time}；没有值得引用的就省略这一节（连标题一起）>\n\n### 预测与判断\n<对未来的具体预测或可以日后验证的判断，每条注明是谁说的；没有就省略这一节（连标题一起），不要写\"没有明确预测\">\n\n文字记录{transcript_note}：\n\"\"\"\n{transcript}\n\"\"\"\n"
        let values = [
            "role_context": roleContext, "title": title, "duration": clock(seconds), "points": points, "segments": segments,
            "segment_heading": hasTimes ? "[这一段开始的时间，照抄文字记录里的时间戳] 段落标题" : "段落标题",
            "quote_time": hasTimes ? "和时间 [m:ss]" : "",
            "zh_rule": zh ? "\n（这是中文节目：除了人名、公司名、产品名和业内通用的术语，不要夹英文词句。）" : "",
            "quote_rule": zh ? "用中文写，嘉宾说的是英文就只写中文译文" : "保留原文，非中文的在后面括号里给出中文翻译",
            "transcript_note": hasTimes ? "（每段开头方括号里是时间戳）" : "",
            "transcript": String(text.prefix(cap))
        ]
        // In one pass, so that a title or a text that holds such a name stays as it is.
        return SpeechScript.fill(prompt, values)
    }

    static func parse(_ raw: String) -> Summary {
        var head = ["TLDR": "", "嘉宾": "", "话题": ""], body: [String] = [], inHead = true
        for line in raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n") {
            let clean = String(line.trimmingCharacters(in: .whitespaces).drop { "-*#> ".contains($0) })
                .replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            if inHead, let c = clean.firstIndex(where: { $0 == ":" || $0 == "：" }) {
                let key = clean[..<c].trimmingCharacters(in: .whitespaces).uppercased()
                if head[key] != nil {
                    head[key] = clean[clean.index(after: c)...].trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { inHead = false }
            body.append(line)
        }
        func split(_ v: String) -> [String] {
            var out: [String] = [], buf = "", depth = 0
            for ch in v {
                if "(（[【".contains(ch) { depth += 1 }
                if ")）]】".contains(ch), depth > 0 { depth -= 1 }
                if ",，、".contains(ch), depth == 0 { out.append(buf); buf = "" } else { buf.append(ch) }
            }
            out.append(buf)
            return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "无" }
        }
        let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let first = body.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .map { String($0.drop { "#-* ".contains($0) }).trimmingCharacters(in: .whitespaces) } ?? ""
        return Summary(tldr: head["TLDR"]!.isEmpty ? String(first.prefix(60)) : head["TLDR"]!,
                       body: text.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : text,
                       guests: split(head["嘉宾"]!), topics: split(head["话题"]!))
    }

    /// The times in the summary lead to that place of the video.
    static func linked(_ text: String, video: String?) -> String {
        guard let video else { return text }
        return text.replacing(/\[(\d{1,2}(?::\d{2}){1,2})\](?!\()/) { match in
            "[\(match.1)](https://www.youtube.com/watch?v=\(video)&t=\(FeedReader.seconds(String(match.1)))s)"
        }
    }

    /// What a model wrote stays inside its own part of the article. A comment or a block that it opens would hide everything after it.
    /// Lines, blocks and comments are read as `ArticleBlock` reads them.
    static func contained(_ text: String) -> String {
        var fence: String?, formula: String?
        var lines = SparkText.normalizeLineEndings(text).components(separatedBy: "\n").map { raw in
            // Inside of a block it is a part of what is shown there. The line that opens one is still read for comments.
            let raw = fence == nil && formula == nil ? raw.replacing("<!--", with: "< !--") : raw
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let end = fence {
                if line.hasPrefix(end) { fence = nil }
                return raw
            }
            if let end = formula {
                if raw.contains(end) { formula = nil }
                return raw
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") { fence = String(line.prefix(3)) } else if line.hasPrefix("$$"), !line.dropFirst(2).contains("$$") { formula = "$$" } else if line == "\\[" { formula = "\\]" }
            return raw
        }
        if let end = fence ?? formula { lines.append(end) }
        return lines.joined(separator: "\n")
    }

    // MARK: Articles

    static let tagLine = "TAGS: <2 到 4 个主题标签，用中文逗号分隔，每个 2 到 8 个字，用具体的领域、技术或公司名（比如 具身智能、AI芯片、OpenAI），不要用「科技」「行业动态」这类泛词>"

    /// `used` were given before. Without them every article would get words of its own.
    static func existing(_ used: [String]) -> String {
        used.isEmpty ? "" : "\n已经用过的标签（合适就沿用同一个写法，不合适再起新的）：" + used.prefix(40).joined(separator: "、") + "\n"
    }

    static let lengthInstruction = """
    - <要点1：背景/问题>
    - <要点2：核心方法或观点>
    - <要点3：关键数据、案例或产品名（如有，保留英文原名）>
    - <要点4，如有必要>
    - <要点5，如有必要>
    写 3-5 条要点，每条一句话即可，不用展开。
    """

    static func article(source: String, title: String, text: String, used: [String] = []) -> String {
        """
        你是资讯编辑。下面是一篇资讯/博客文章或一期节目的正文（来自网页抓取或语音转写，可能夹杂少量噪音）。只根据正文归纳，不要补充正文里没有的信息。

        来源：\(source)
        标题：\(title)

        请用中文输出，严格按以下格式（不要输出多余的开场白或解释）：

        TLDR: <一句话核心结论，不超过40字，不要markdown>
        \(tagLine)
        \(lengthInstruction)
        \(existing(used))
        正文：
        \"\"\"
        \(String(text.prefix(most)))
        \"\"\"

        """
    }

    /// The guide of a paper, word for word as in Spark 1.0.
    static func paper(source: String, title: String, text: String, used: [String] = []) -> String {
        """
        你是资讯编辑。下面是我收藏的一篇论文的正文（网页或 PDF 取字，可能夹杂少量噪音，参考文献已去掉）。只根据正文写导读和分节摘要，不要补充正文里没有的信息。

        来源：\(source)
        标题：\(title)

        请用中文输出，严格按以下格式（不要输出多余的开场白或解释）：

        TLDR: <一句话核心结论，不超过40字，不要markdown>
        \(tagLine)
        <一段话：依次说清这篇论文要解决什么问题、用了什么方法、主要结果是什么、有什么局限或适用范围；正文没提局限就写「正文没有提到局限。」>
        ### <论文第一个章节的名字>
        <2 到 4 句话：这一节讲了什么、得出了什么>
        ### <论文第二个章节的名字>
        <2 到 4 句话>
        （按论文自己的章节顺序，每节一个小标题加一段话，一直写到最后一节。）
        开头这一段直接写内容，前面不加小标题，也不要写「导读：」这样的字样。分节摘要的小标题用论文自己的章节名（可以译成中文，专有名词保留英文原名），写成「### 」开头，不要用「#」「##」，不要加粗。不要写「摘要」「正文」这两个小标题，也不要另加别的标题。参考文献、致谢不用写。全部加起来不超过 1500 字。
        \(existing(used))
        正文：
        \"\"\"
        \(text)
        \"\"\"

        """
    }

    /// A heading of the model must not end the section of the summary.
    static func parsePaper(_ raw: String) -> Summary {
        let found = parseArticle(raw)
        return Summary(tldr: found.tldr, body: found.body.components(separatedBy: "\n").compactMap { line -> String? in
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.wholeMatch(of: /-{3,}|\*{3,}|_{3,}/) != nil { return nil }
            if let words = line.wholeMatch(of: /#+\s*(正文|摘要)/) { return "**\(words.1)**" }
            return line.replacing(/^#{1,2}\s+/, with: "### ")
        }.joined(separator: "\n"), topics: found.topics)
    }

    static func parseArticle(_ raw: String) -> Summary {
        var tldr = "", tags: [String]?, lines: [String] = []
        for line in raw.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("TLDR:"), let colon = line.firstIndex(of: ":") {
                tldr = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            } else if tags == nil, let found = line.wholeMatch(of: /[\s\-*#>]*TAGS\**\s*[:：]\**(.*)/.ignoresCase()) {
                tags = SparkTags.read(found.1)
            } else {
                lines.append(line)
            }
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if tldr.isEmpty, let first = lines.first {
            let lead = String(String.UnicodeScalarView(first.unicodeScalars.drop { $0 == "-" || $0 == " " })).trimmingCharacters(in: .whitespaces)
            tldr = String(String.UnicodeScalarView(lead.unicodeScalars.prefix(60)))
        }
        return Summary(tldr: tldr, body: body.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : body, topics: tags ?? [])
    }
}
