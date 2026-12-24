import Foundation

/// Questions about one article, after Spark 1.0 (`PaperRead.swift`, d894c42). The prompt is taken over word by word.
/// Spark 1.0 asks only about papers, so other articles are called by their name.
enum FollowUp {
    typealias Turn = DiscussPrompt.Turn

    static let heading = "追问"
    static let nothing = "文中没有提到这一点。"
    static let maxHistoryTurns = 6
    static let historyAnswerChars = 800

    private static func turns(_ history: [Turn]) -> String {
        history.suffix(maxHistoryTurns).map { "问：\($0.q)\n答：\(DiscussPrompt.cut($0.a, historyAnswerChars))" }.joined(separator: "\n\n")
    }

    static func prompt(title: String, text: String, question: String, history: [Turn], isPaper: Bool) -> String {
        let past = history.isEmpty ? "" : "\n===== 之前的问答 =====\n\(turns(history))\n", kind = isPaper ? "论文" : "文章"
        return """
        下面是一篇\(kind)的正文（从网页或 PDF 取出的文字，可能夹杂少量噪音），以及我们之前关于这篇\(kind)的问答。请根据这篇\(kind)，回答我最后的问题。

        要求：
        - 先看\(kind)里怎么写。\(kind)里写了的，按\(kind)回答；能说出依据在\(kind)哪一部分（章节、图表编号）的，顺带写一句。
        - \(kind)里没写、但能用一般知识回答的，可以补充，单独成段，开头写明「\(kind)里没有写，下面是一般知识：」。拿不准就说拿不准，不要编数据、引文和实验结果。
        - 用中文回答。术语、方法名、模型名、数据集名可以保留英文。
        - 不加标题，用短段落或列表。先给结论，再说依据。代码、公式、命令放进代码块（用 ``` 包起来）。
        \(past)
        ===== \(kind)：\(title) =====
        \(text)

        ===== 我最后的问题 =====
        \(question)

        """
    }

    // MARK: Keeping the answers in the article

    /// Where the kept questions begin. Only a heading with a question right below it counts, because an article may have such a heading itself.
    private static func start(_ text: String) -> String.Index? {
        text.contains("## \(heading)") ? text.matches(of: #/^## 追问[ \t]*\n+### /#.anchorsMatchLineEndings()).last?.range.lowerBound : nil
    }

    static func before(_ text: String) -> String {
        start(text).map { String(text[..<$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? text
    }

    /// A block of code that the model left open would run over all that follows.
    static func closed(_ text: String) -> String {
        text.components(separatedBy: "\n").count { $0.drop { $0 == " " }.hasPrefix("```") } % 2 == 1 ? text + "\n```" : text
    }

    /// An answer must neither end the section nor open a block of code that runs over the rest of the article.
    private static func answer(_ text: String) -> String {
        var fences = 0
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").map { line -> String in
            if line.drop(while: { $0 == " " }).hasPrefix("```") { fences += 1 }
            guard fences % 2 == 0 else { return line }
            return line.replacing(#/^ {0,3}#{1,3}(?=\s|$)/#, with: "####").replacing(/^\[\^/, with: "\\[^")
        }
        return closed(lines.joined(separator: "\n"))
    }

    /// Answers that stand there already are not added again, such as after the app ended while it kept them.
    static func appending(_ text: String, _ turns: [Turn]) -> String {
        let text = text.trimmingCharacters(in: .newlines), known = start(text).map { text[$0...] + "\n\n### " }
        let blocks = turns.map { "### \(DiscussPrompt.flat($0.q))\n\n\(answer($0.a))" }.filter { known?.contains("\n\n" + $0 + "\n\n### ") != true }.joined(separator: "\n\n")
        guard !blocks.isEmpty else { return text + "\n" }
        return text + (known == nil ? "\n\n## \(heading)\n\n" : "\n\n") + blocks + "\n"
    }
}
