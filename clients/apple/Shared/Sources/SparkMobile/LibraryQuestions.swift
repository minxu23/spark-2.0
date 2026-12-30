import Foundation

/// Finds what a question to the whole library needs, after Spark 1.0 (`DiscussRunner.swift`, d894c42).
/// 按检索词「任一词命中」给每个段落块打分（命中几个不同的词，再看出现几次），每篇留得分最高的 2 块、最多 12 篇。
enum LibraryQuestions {
    /// 日期筛选：起止都是 yyyy-MM-dd
    struct Span: Sendable { let start, end: String }

    struct Found: Sendable {
        let material: DiscussPrompt.Material
        let source: DiscussPrompt.Source
        /// The address without what does not matter, so that an article that was collected twice counts once.
        let key: String

        fileprivate init(_ text: LibraryText, _ snippets: [String]) {
            let from = text.source.isEmpty ? text.kind : text.source
            material = .init(type: text.kind, source: DiscussPrompt.sourceLabel(.init(n: 0, title: text.title, path: "", kind: "", date: text.day, source: from)), tldr: text.tldr, snippets: snippets)
            source = .init(n: 0, title: text.title, path: text.id, kind: text.kind, date: text.day, source: from)
            key = DiscussPrompt.linkKey(text.link ?? "")
        }
    }

    private static func isIn(_ day: String, _ span: Span?) -> Bool { span.map { $0.start <= day && day <= $0.end } ?? true }

    /// 按段落攒块：攒到 300 字以上就收一块，一段超过 800 字照样单独一块
    static func chunks(_ body: String) -> [String] {
        var out: [String] = [], cur = ""
        for para in body.components(separatedBy: "\n\n") {
            let p = para.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.isEmpty { continue }
            cur += (cur.isEmpty ? "" : "\n\n") + p
            if cur.count >= 300 { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    @concurrent static func search(_ texts: [LibraryText], _ states: [String: LocalLibrary.State], _ terms: [String], _ span: Span?, originalsOnly:Bool = false) async throws -> [Found] {
        let low = terms.map { $0.lowercased() }
        guard !low.isEmpty else { return [] }
        var ranked: [(score: (Int, Int, Int, String), found: Found)] = []
        for text in texts where isIn(text.day, span) {
            try Task.checkCancellation()
            guard var body = try originalsOnly ? text.parts()?.text : text.whole(), !body.isEmpty else { continue }
            // What the person wrote about it can be asked for too.
            if !originalsOnly, let notes = states[text.id]?.promptLines, !notes.isEmpty { body = notes + "\n\n" + body }
            let titleLow = text.title.lowercased(), titleHits = low.count { titleLow.contains($0) }, whole = body.lowercased()
            guard titleHits > 0 || low.contains(where: whole.contains) else { continue }
            var best: [(Int, Int, String)] = []
            for chunk in chunks(body) {
                let l = chunk.lowercased(), counts = low.map { l.components(separatedBy: $0).count - 1 }, distinct = counts.count { $0 > 0 }
                if distinct > 0 { best.append((distinct, counts.reduce(0, +), chunk)) }
            }
            best.sort { ($0.0, $0.1) > ($1.0, $1.1) }
            let top = best.prefix(DiscussPrompt.maxPerDoc)
            if originalsOnly && top.isEmpty { continue }
            ranked.append(((top.first?.0 ?? 0, titleHits, top.reduce(0) { $0 + $1.1 }, text.day), Found(text, top.map { DiscussPrompt.cut($0.2, DiscussPrompt.snippetChars) })))
        }
        var links = Set<String>()
        // 去重在取前几篇之前做，重复的不占名额
        return Array(ranked.sorted { $0.score > $1.score }.map(\.found).filter { $0.key.isEmpty || links.insert($0.key).inserted }.prefix(DiscussPrompt.maxDocs))
    }

    /// 列全：任一检索词出现在标题、来源、标签或一句话里的文章（不看正文），新的在前
    static func list(_ texts: [LibraryText], _ states: [String: LocalLibrary.State], _ terms: [String], _ span: Span?) -> (found: [Found], total: Int) {
        let low = terms.map { $0.lowercased() }
        var links = Set<String>()
        let all = texts.filter { text in
            let hay = ([text.title, text.source, text.tldr] + (states[text.id]?.tags ?? [])).joined(separator: "\n").lowercased()
            return isIn(text.day, span) && low.contains { hay.contains($0) }
        }.sorted { ($0.day, $1.id) > ($1.day, $0.id) }.map { Found($0, []) }.filter { $0.key.isEmpty || links.insert($0.key).inserted }
        return (Array(all.prefix(DiscussPrompt.listMax)), all.count)
    }

    /// 主题范围内命中太少时，用这个主题最近几篇的一句话补
    static func filled(_ found: [Found], from texts: [LibraryText], _ span: Span?) -> [Found] {
        var all = found, links = Set(found.map(\.key).filter { !$0.isEmpty })
        let known = Set(found.map(\.source.path))
        for text in texts.prefix(ReviewPrompt.maxTagItems) where all.count < DiscussPrompt.tagFillDocs && !known.contains(text.id) && !text.tldr.isEmpty && isIn(text.day, span) {
            let new = Found(text, [])
            if new.key.isEmpty || links.insert(new.key).inserted { all.append(new) }
        }
        return all
    }

    /// 回答里写到的 [n] → 出处
    static func cited(_ text: String, _ found: [Found]) -> [DiscussPrompt.Source] {
        DiscussPrompt.cited(text, count: found.count).map { n in
            let s = found[n - 1].source
            return .init(n: n, title: s.title, path: s.path, kind: s.kind, date: s.date, source: s.source)
        }
    }
}
