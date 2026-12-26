import Foundation

/// An article of the library as reports and questions read it. Reading happens away from the library, which goes on answering meanwhile.
struct LibraryText: Sendable {
    let id, title, category, source: String
    /// When it was published, or else collected, as yyyy-MM-dd.
    let day, collected: String
    let link: String?
    /// One sentence of the model that wrote the summary.
    let tldr: String
    let isSummarized: Bool
    let folder: URL
    let rev: Int
    /// The text of an article that is not in a phone library, as the Mac has it.
    private var held: String?

    static let most = 200_000

    static func day(_ date: Date) -> String {
        let (year, month, day) = ReviewPrompt.ymd(date)
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    init(_ entry: LocalLibrary.Entry, in folder: URL) {
        (id, title, category, source, link, rev, self.folder) = (entry.id, entry.title, entry.category, entry.source, entry.link, entry.rev, folder)
        // What came from another device was collected before it arrived here.
        let collected = min(entry.created, entry.updated)
        self.collected = Self.day(Date(timeIntervalSince1970: Double(collected)))
        day = Self.day(Date(timeIntervalSince1970: Double(entry.published ?? collected)))
        isSummarized = entry.writer != nil
        tldr = isSummarized ? entry.summary : ""
    }

    init(id: String, title: String, category: String, source: String, day: Date?, text: String) {
        (self.id, self.title, self.category, self.source, link, rev, folder) = (id, title, category, source, nil, 0, URL(filePath: "/"))
        self.day = day.map(Self.day) ?? ""
        collected = self.day
        (isSummarized, tldr, held) = (true, "", text)
    }

    var kind: String { category.isEmpty ? "文章" : category }
    var compact: String { day.replacing("-", with: "") }

    /// Nil when it was deleted meanwhile. On a locked phone nothing can be read, and a report must not be made of nothing.
    private func body() throws -> String? { try stored().map { $0.utf8.contains(13) ? $0.replacing("\r\n", with: "\n") : $0 } }

    private func stored() throws -> String? {
        if let held { return held }
        for _ in 0..<2 {
            do { return try String(contentsOf: folder.appending(path: LocalLibrary.body(rev)), encoding: .utf8) } catch CocoaError.fileReadNoSuchFile {} catch { throw LocalLibrary.Problem.closed }
            // It was changed since the list was made.
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), let name = names.first(where: { $0.hasPrefix("body-") }) else { return nil }
            if let text = try? String(contentsOf: folder.appending(path: name), encoding: .utf8) { return text }
        }
        return nil
    }

    /// Hostile text may begin thousands of pictures and end none, so nothing here looks past the next beginning.
    private static func withoutPictures(_ text: String) -> String { RX.sub(#"!\[(?:[^\[\]\n]|\[[^\[\]\n]*\])*+\]\((?:<[^<>\n]*>)?(?:[^()\n]|\([^()\n]*\))*+\)"#, "", text) }

    /// Everything that can be found in it, with its summary and its edited text. Questions that were answered before are no source.
    func whole(_ most: Int = most) throws -> String? {
        guard var text = try body().map(FollowUp.before) else { return nil }
        // Nothing was made of these words yet.
        if !isSummarized, let data = try? Data(contentsOf: folder.appending(path: "words.json")), let words = try? JSONDecoder().decode(Transcript.self, from: data) {
            text += "\n\n" + words.parts.map(\.text).joined(separator: "\n\n")
        }
        return String(Self.withoutPictures(text).prefix(most))
    }

    /// A file of Spark 1.0 begins with its title, and the search counts on that.
    func titled() throws -> String? { try whole().map { title + "\n\n" + $0 } }

    /// The summary and the text apart from each other.
    func parts() throws -> (summary: String, text: String)? {
        guard let body = try body() else { return nil }
        let (_, made, rest) = LocalLibrary.parts(of: body, in: folder)
        var summary = made
        if let script = summary.range(of: "\n## 整理稿\n") { summary = String(summary[..<script.lowerBound]) }
        // Its first sentence stands in `tldr`, and nobody learns anything from who wrote it.
        let lines = summary.components(separatedBy: "\n").filter { !["## 小结", "## 导读"].contains($0) && !$0.hasPrefix("*由 ") && $0 != "**\(tldr)**" }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                Self.withoutPictures(ArticleTranslation.original(FollowUp.before(rest))).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `withText` for a report that compares the texts themselves.
    func item(_ state: LocalLibrary.State?, withText: Bool = false) throws -> ReviewPrompt.Item? {
        guard let (summary, text) = try parts() else { return nil }
        return ReviewPrompt.Item(id: id, title: title, show: source.isEmpty ? category : source, date: compact, collected: collected, tldr: tldr,
                                 body: String((summary.isEmpty && !withText ? text : summary).prefix(6000)), text: withText ? String(text.prefix(8000)) : "",
                                 notes: state?.promptLines ?? "", isRead: state?.read == true || !isSummarized, tags: state?.tags)
    }
}

extension LocalLibrary.State {
    /// What the person kept of an article, in the words of Spark 1.0. Of many highlights only the first ones.
    var promptLines: String {
        var lines = [String]()
        if !reflection.isEmpty { lines.append("我的读后感：\(reflection)") }
        if !marks.isEmpty { lines.append("我的划线和批注：") }
        for mark in marks.prefix(12) {
            let quote = ArticleText.plain(mark.quote).replacing("\n", with: " ")
            if !quote.isEmpty { lines.append("- \(quote.count > 220 ? String(quote.prefix(220)) + "…" : quote)") }
            if !mark.note.isEmpty { lines.append("  批注：\(mark.note)") }
        }
        return lines.joined(separator: "\n")
    }
}

extension LocalLibrary {
    /// What reports and questions may use. Reports themselves are left out, or they would quote each other.
    func texts() throws -> [LibraryText] {
        try all().filter { !$0.archived && $0.page == nil && !["报告", "简报"].contains($0.category) }.map { LibraryText($0, in: folder($0.id)) }
    }

    /// An article and the newest others, each with the first words that the lists have of it.
    func openings(besides id: String) throws -> (focus: Related.Text, others: [Entry])? {
        guard let entry = try entry(id) else { return nil }
        return (Self.opening(entry), Array(present.filter { !["报告", "简报"].contains($0.category) }.prefix(Related.compared)).filter { $0.id != id })
    }
    static func opening(_ entry: Entry) -> Related.Text { Related.Text(id: entry.id, title: entry.title, opening: entry.page == nil ? entry.summary : "") }

    /// The accounts whose words a model saw: those of the articles, and those of the notes on them.
    func accounts(of articles: [String], _ states: [String: State]) throws -> Set<String> {
        Set(try articles.compactMap { try entry($0)?.origin } + articles.flatMap { states[$0]?.accounts ?? [] })
    }

    /// The accounts of services among these marks. What was copied from the person's own Mac, and their episodes, belong to none.
    static func services(_ accounts: Set<String>) -> Set<String> { accounts.subtracting([PhoneCopy.origin, LibrarySync.episodes]) }

    /// Words of one account must not reach another one. Those of two accounts stay on this phone.
    static func origin(_ accounts: Set<String>) -> String? { accounts.count > 1 ? "several" : accounts.first }

    /// Stores a finished report. The same one again changes nothing.
    func report(_ id: String, title: String, body: String, summary: String, writer: String, sources: [String], accounts: Set<String>,
                category: String = "报告", source: String = "复盘") throws -> (title: String, rev: Int) {
        if let known = try entry(id) { return (known.title, known.rev) }
        let now = Int(Date().timeIntervalSince1970)
        var new = Entry(id: id, title: String(title.prefix(300)), rev: 1, created: now, updated: now, category: category, source: source, summary: String(summary.prefix(160)))
        (new.writer, new.sources, new.origin) = (writer, sources, Self.origin(accounts))
        try create(new, body: body, files: [])
        return (new.title, 1)
    }

    /// The articles that a report was made of, as far as they are still there. Nil for everything else.
    func sources(of id: String) throws -> [(id: String, title: String)?]? {
        try entry(id)?.sources?.map { id in try entry(id).flatMap { $0.archived ? nil : (id, $0.title) } }
    }
}
