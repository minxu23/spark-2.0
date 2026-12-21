import Foundation

/// One in-memory snapshot per workspace window. A rescan changes the generation.
actor ContentRelationIndex {
    private var cached: (generation: UUID, graph: ContentRelations)?

    func graph(for library: LocalLibrary) throws -> ContentRelations {
        try Task.checkCancellation()
        if let cached, cached.generation == library.generation { return cached.graph }
        let graph = try ContentRelations(library.articles)
        try Task.checkCancellation()
        cached = (library.generation, graph)
        return graph
    }
}

/// Read-only graph of the assembled library. Edges always point to existing articles.
struct ContentRelations: Sendable {
    struct Match: Identifiable, Sendable {
        let item: Article
        let reason: String
        fileprivate let priority: Int
        var isExplicit: Bool { priority == 0 }
        var id: String { item.id }
    }

    private var byArticle: [String: [Match]] = [:]

    init(_ articles: [Article]) throws {
        let routes = Dictionary(grouping: articles, by: \.id)
        // A conference can have several Markdown identities behind one reader route.
        // Count owners before applying visibility filters so hiding a duplicate never resolves it.
        var stable = [String: [Article]]()
        for item in articles {
            try Task.checkCancellation()
            var ids = item.originals.values.compactMap { MarkdownIdentity($0).id }
            if let raw = item.sparkID {
                let id = Self.normalizedID(raw)
                if !ids.contains(id) { ids.append(id) }
            }
            for id in ids { stable[id, default: []].append(item) }
        }
        let paths = Dictionary(grouping: articles.flatMap { item in
            Set(item.documents.map(\.path)).map { (path: $0, item: item) }
        }, by: \.path)
        func usable(_ item: Article) -> Bool {
            routes[item.id]?.count == 1
        }

        var edges: [String: [String: Match]] = [:]
        func add(_ source: Article, _ target: Article, _ reason: String, priority: Int, reverse: String? = nil) {
            guard source.id != target.id, usable(source), usable(target) else { return }
            func insert(_ from: Article, _ to: Article, _ reason: String) {
                if let old = edges[from.id]?[to.id], old.priority <= priority { return }
                edges[from.id, default: [:]][to.id] = Match(item: to, reason: reason, priority: priority)
            }
            insert(source, target, reason)
            insert(target, source, reverse ?? reason)
        }

        var papers: [String: [Article]] = [:]
        var arxivFamilies: [String: [(item: Article, keys: Set<String>)]] = [:]
        var meetingIDs: [String: Set<String>] = [:]
        var skipTitleMatch = Set<String>()
        for article in articles {
            try Task.checkCancellation()
            var references = Set<String>()
            var identifiers = Set<String>()
            for path in article.originals.keys.sorted() {
                guard let original = article.originals[path] else { continue }
                let header = Self.frontmatter(original)
                if header.contains(where: { $0.hasPrefix("related:") }) { skipTitleMatch.insert(article.id) }
                references.formUnion(Self.relatedIDs(header))
                if ["会议", "论文"].contains(article.kind) { identifiers.formUnion(Self.paperIDs(header)) }
            }
            for id in references.sorted() {
                guard let targets = stable[id], targets.count == 1, let target = targets.first else { continue }
                add(article, target, "显式关联 · 本篇 related 引用 \(id)", priority: 0,
                    reverse: "显式关联 · 对方 related 引用 \(id)")
            }
            if article.kind == "会议" { meetingIDs[article.id] = identifiers }
            if article.kind == "论文" {
                for key in identifiers { papers[key, default: []].append(article) }
                let arxivKeys = Dictionary(grouping: identifiers.compactMap { key in
                    Self.arxivBase(key).map { (base: $0, key: key) }
                }, by: \.base)
                for (base, keys) in arxivKeys {
                    arxivFamilies[base, default: []].append((article, Set(keys.map(\.key))))
                }
            }
        }

        func uniquePaper(_ candidates: [Article]?) -> Article? {
            guard let candidates, candidates.count == 1 else { return nil }
            return candidates.first
        }

        func paper(matching key: String) -> Article? {
            guard let base = Self.arxivBase(key) else { return uniquePaper(papers[key]) }
            if key != base, let exact = papers[key] { return uniquePaper(exact) }
            // An explicit version may fall back to a single entry with an unversioned ID.
            guard let candidates = arxivFamilies[base], candidates.count == 1,
                  let candidate = candidates.first, key == base || candidate.keys == [base] else { return nil }
            return candidate.item
        }

        for item in articles where usable(item) {
            try Task.checkCancellation()
            for key in (meetingIDs[item.id] ?? []).sorted() {
                if let paper = paper(matching: key) {
                    add(item, paper, "本机建议 · 会议与论文标注相同的 \(key)", priority: 2)
                }
            }
            for document in item.documents {
                let raw = document.markdown
                guard raw.localizedCaseInsensitiveContains(".md") || (item.kind == "会议" &&
                    (raw.localizedCaseInsensitiveContains("arxiv.org") || raw.localizedCaseInsensitiveContains("doi.org")))
                else { continue }
                let markdown = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .full))
                let links = Set(markdown?.runs.compactMap { $0.link?.relativeString } ?? [])
                for link in links.sorted() {
                    if let path = LibraryAsset.resolve(link, from: document.path),
                       let targets = paths[path], targets.count == 1, let target = targets.first?.item {
                        add(item, target, "本机建议 · 本篇正文链接指向该资料", priority: 1,
                            reverse: "本机建议 · 对方正文链接指向本篇")
                    }
                    if item.kind == "会议", let key = Self.paperID(link) {
                        skipTitleMatch.insert(item.id)
                        if let paper = paper(matching: key) {
                            add(item, paper, "本机建议 · 会议正文引用 \(key)", priority: 2)
                        }
                    }
                }
            }
        }

        // Legacy entries need a unique pair with the full title, venue and year.
        var editions = [Edition: [Article]]()
        for item in articles {
            if let edition = Edition(item) { editions[edition, default: []].append(item) }
        }
        for (edition, entries) in editions where entries.count == 2 {
            guard Self.isMeetingPaper(entries[0], entries[1]),
                  entries.allSatisfy({ !skipTitleMatch.contains($0.id) }) else { continue }
            let meeting = entries[0].kind == "会议" ? entries[0] : entries[1]
            let paper = entries[0].kind == "论文" ? entries[0] : entries[1]
            guard meetingIDs[meeting.id]?.isEmpty == true,
                  edges[meeting.id]?.values.contains(where: { $0.item.kind == "论文" }) != true else { continue }
            add(meeting, paper, "本机建议 · 完整标题与会议届次一致（\(edition.venue) \(edition.year)）", priority: 3)
        }

        byArticle = edges.mapValues { matches in
            matches.values.sorted {
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                if $0.item.title != $1.item.title { return $0.item.title < $1.item.title }
                return $0.id < $1.id
            }
        }
    }

    func related(to id: String) -> [Match] { byArticle[id] ?? [] }

    /// Never follow suggestions recursively. A paper cited by several talks gets one slot.
    func suggestions(for seeds: [Article], excluding hidden: Set<String>) -> [PeriodicReview.Related] {
        var seen = hidden.union(seeds.map(\.id))
        var result = [PeriodicReview.Related]()
        let candidates = seeds.flatMap { source in
            related(to: source.id).map { (source, $0) }
        }.sorted { $0.1.priority < $1.1.priority }
        for (source, match) in candidates {
            guard seen.insert(match.id).inserted, Self.isReadable(match.item),
                  ReviewPermission.forArticle(match.item, localLibrary: true) != .readOnly else { continue }
            let reason = "来自《\(source.title.prefix(48))》· " + match.reason
            result.append(.init(item: match.item, reason: reason))
        }
        return result
    }

    static func isMeetingPaper(_ a: Article, _ b: Article) -> Bool {
        (a.kind == "会议" && b.kind == "论文") || (a.kind == "论文" && b.kind == "会议")
    }

    private struct Edition: Hashable {
        let title: String
        let venue: String
        let year: String

        init?(_ item: Article) {
            guard item.kind == "会议" || item.kind == "论文" else { return nil }
            func normalized(_ value: String) -> String {
                value.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            }
            title = normalized(item.title)
            year = item.kind == "会议" ? item.eventYear : item.meta.year
            let name = item.kind == "会议" && item.meta.venue.isEmpty ? item.seriesName : item.meta.venue
            venue = normalized(name)
            guard title.count >= 8, venue.count >= 3, !["arxiv", "本机资料"].contains(venue),
                  year.wholeMatch(of: #/20[0-9]{2}/#) != nil else { return nil }
        }
    }

    static func isReadable(_ article: Article) -> Bool {
        article.documents.contains {
            $0.pdf != nil || $0.video != nil || $0.markdown.contains { !$0.isWhitespace }
        }
    }

    private static func frontmatter(_ text: String) -> [Substring] {
        var rest = text[...]
        if rest.first == "\u{FEFF}" { rest = rest.dropFirst() }
        guard rest.hasPrefix("---"), rest.dropFirst(3).first?.isNewline == true else { return [] }
        rest = rest.dropFirst(4)
        var lines = [Substring]()
        while !rest.isEmpty {
            let line = rest.prefix { !$0.isNewline }
            if line == "---" { return lines }
            lines.append(line)
            rest = rest[line.endIndex...].dropFirst()
        }
        return []
    }

    private static func field(_ key: String, in header: [Substring]) -> Int? {
        let prefix = key + ":"
        let matches = header.indices.filter { header[$0].hasPrefix(prefix) }
        return matches.count == 1 ? matches.first : nil
    }

    private static func scalar(_ raw: Substring) -> String {
        let value = raw[..<(raw.range(of: " #")?.lowerBound ?? raw.endIndex)].trimmingCharacters(in: .whitespaces)
        if let first = value.first, first == "\"" || first == "'", value.count >= 2, value.last == first {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    // Deliberately handles string IDs only, with scalar, flow-list and block-list syntax.
    private static func relatedIDs(_ header: [Substring]) -> [String] {
        guard let index = field("related", in: header) else { return [] }
        let line = header[index].dropFirst("related:".count)
        let raw = line[..<(line.range(of: " #")?.lowerBound ?? line.endIndex)].trimmingCharacters(in: .whitespaces)
        let values: [String]
        if raw.isEmpty {
            var list: [String] = []
            for line in header.dropFirst(index + 1) {
                let entry = line.drop(while: { $0 == " " })
                if entry.isEmpty || entry.hasPrefix("#") { continue }
                if entry.hasPrefix("- ") { list.append(scalar(entry.dropFirst(2))) }
                else if entry.count == line.count { break }
                else { return [] }
            }
            values = list
        } else if raw.hasPrefix("["), raw.hasSuffix("]") {
            values = raw.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false).map(scalar)
        } else {
            values = [scalar(raw[...])]
        }
        guard values.allSatisfy({ $0.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._:-]{0,127}/#) != nil }) else { return [] }
        return values.map(normalizedID)
    }

    private static func normalizedID(_ value: String) -> String {
        UUID(uuidString: value)?.uuidString.lowercased() ?? value
    }

    private static func paperIDs(_ header: [Substring]) -> [String] {
        ["doi", "arxiv", "arxiv_id", "url", "source_url", "link", "链接"].compactMap { key in
            guard let index = field(key, in: header) else { return nil }
            let value = scalar(header[index].dropFirst(key.count + 1))
            if let id = paperID(value) { return id }
            if key == "doi" { return paperID("https://doi.org/" + value) }
            if key == "arxiv" || key == "arxiv_id" { return paperID("https://arxiv.org/abs/" + value) }
            return nil
        }
    }

    private static func arxivBase(_ key: String) -> String? {
        guard key.hasPrefix("arXiv:") else { return nil }
        guard let version = key.firstMatch(of: #/v[1-9][0-9]*$/#) else { return key }
        return String(key[..<version.range.lowerBound])
    }

    private static func paperID(_ link: String) -> String? {
        guard let url = URLComponents(string: link), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let path = url.path
        switch url.host?.lowercased() {
        case "doi.org", "dx.doi.org":
            let id = path.dropFirst().lowercased()
            guard id.wholeMatch(of: #/10\.[0-9]{4,9}/[a-z0-9._;()/:+-]+/#) != nil else { return nil }
            return "DOI:" + id
        case "arxiv.org", "www.arxiv.org":
            guard path.hasPrefix("/abs/") || path.hasPrefix("/pdf/") else { return nil }
            var id = String(path.dropFirst(5))
            if path.hasPrefix("/pdf/"), id.hasSuffix(".pdf") { id.removeLast(4) }
            guard id.wholeMatch(of: #/(?:[0-9]{4}\.[0-9]{4,5}|[a-zA-Z.-]+/[0-9]{7})(?:v[1-9][0-9]*)?/#) != nil else { return nil }
            return "arXiv:" + id
        default: return nil
        }
    }
}
