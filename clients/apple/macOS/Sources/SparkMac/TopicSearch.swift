import Foundation

/// Learn an acronym's expansion from independent document titles/bodies in the
/// requested scope. Never use folders, tags or file names as evidence of a hit.
struct TopicSearch {
    struct Candidate {
        let article: Article
        let exact: Bool
        let aliases: Set<String>
        let acronymCount: Int
        let matches: Int
    }
    private let abbreviation: NSRegularExpression?
    private let expansion: NSRegularExpression?
    private let terms: [String]
    private let phrase: String
    private var candidates = [Candidate]()
    private var votes = [String:Set<String>]()

    init(_ question: String) {
        let words: [String] = question.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let key = words.first {
            (2...5).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isUppercase }
        }
        abbreviation = key.flatMap { try? NSRegularExpression(pattern:"(?<![A-Za-z0-9])\($0)(?![A-Za-z0-9])",options:.caseInsensitive) }
        expansion = key.flatMap {
            let words = $0.map { "\($0)[a-z]{1,24}" }.joined(separator:"[ -]")
            return try? NSRegularExpression(pattern:"(?<![a-z])\(words)(?![a-z])",options:.caseInsensitive)
        }
        let rest = words.filter { $0 != key }.joined(separator:" ")
        phrase = rest.lowercased()
        terms = LocalTasks.terms(rest).map { $0.lowercased() }
    }

    static func eligible(_ article: Article, includingGuides: Bool = false) -> Bool {
        article.kind != "报告" && !article.documents.contains(where: {
            let parts = $0.path.split(separator:"/")
            return parts.contains("报告") || parts.contains("旧版产物")
        }) && (includingGuides || !ResearchNavigation.isGuide(article))
    }

    mutating func add(_ article: Article) {
        guard Self.eligible(article) else { return }
        let text = ([article.title] + article.sections).joined(separator:"\n").lowercased()
        let range = NSRange(text.startIndex...,in:text)
        let count = abbreviation?.numberOfMatches(in:text,range:range) ?? 0
        let hits = terms.filter { text.contains($0) }.count
        let aliases = Set((expansion?.matches(in:text,range:range) ?? []).compactMap {
            Range($0.range,in:text).map { text[$0].replacingOccurrences(of:"-",with:" ") }
        })
        let exact = !phrase.isEmpty && text.contains(phrase)
        guard hits > 0 || count > 0 || !aliases.isEmpty || exact else { return }
        if count > 0 && (phrase.isEmpty || hits > 0) {
            for alias in aliases { votes[alias,default:[]].insert(article.title) }
        }
        candidates.append(Candidate(article:article,exact:exact,aliases:aliases,acronymCount:count,matches:hits))
    }

    var alias: String? {
        let best = votes.filter { $0.value.count >= 2 }.sorted {
            $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
        }
        guard let first = best.first, first.value.count > (best.dropFirst().first?.value.count ?? 0) else { return nil }
        return first.key
    }

    func ranked() -> [Article] {
        let learned = alias
        var scored = [(Article,Int,String)]()
        for item in candidates {
            let a = item.article, title = a.title.lowercased()
            let translated = learned.map { item.aliases.contains($0) } ?? false
            let exact = item.exact
            let required = abbreviation != nil && !phrase.isEmpty ? min(2,terms.count) : 1
            guard exact || translated || (required > 0 && item.matches >= required) ||
                (item.acronymCount > 0 && (phrase.isEmpty || item.matches > 0)) else { continue }
            let titleAlias = learned.map { title.replacingOccurrences(of:"-",with:" ").contains($0) } ?? false
            let titleKey = abbreviation?.firstMatch(in:title,range:NSRange(title.startIndex...,in:title)) != nil
            let path = a.documents.first?.path ?? ""
            let transcript = path.split(separator:"/").contains("transcripts")
            var score = min(8,item.acronymCount) + min(6,item.matches * 2)
            if exact || translated { score += 10 }
            if titleAlias || (!phrase.isEmpty && title.contains(phrase)) { score += 14 }
            else if titleKey { score += 9 }
            else { score += min(8,terms.filter { title.contains($0) }.count * 3) }
            if transcript { score += 3 }
            if path.contains("/notes/") || path.contains("/topics/") { score -= 5 }
            if path.contains("/剪藏/") { score -= 2 }
            let key = String(title.filter { $0.isLetter || $0.isNumber })
            scored.append((a,score,key.isEmpty ? a.id : key))
        }
        scored.sort { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 > $1.1 }
        // Rank a work using every edition, then cite the transcript when available.
        var transcripts = [String:Article]()
        for (item,_,key) in scored where item.documents.first?.path.split(separator:"/").contains("transcripts") == true {
            if transcripts[key] == nil { transcripts[key] = item }
        }
        var seen = Set<String>()
        return scored.compactMap { seen.insert($0.2).inserted ? (transcripts[$0.2] ?? $0.0) : nil }
    }

    static func recommend(_ question:String, items:[Article]) async -> [Article] {
        var search = TopicSearch(question)
        for item in items {
            if Task.isCancelled { return [] }
            search.add(item)
        }
        return search.ranked()
    }
}

extension TopicSearch {
    /// Explicit whole-vault search. Keep raw notes separate from the ordinary
    /// reading index. Bound each batch by bytes as well as file count.
    static func vault(_ question: String, location: LibraryLocation, excluding hidden: Set<String> = []) async throws -> [Article] {
        var search = TopicSearch(question)
        try await visit(location,excluding:hidden) { search.add($0) }
        return search.ranked()
    }

    struct Coverage: Sendable {
        let scanned: Int
        var unreadable = 0
        var partial = 0
        var inspection = ResearchInspection()
    }

    @discardableResult
    static func visit(_ location:LibraryLocation, excluding hidden:Set<String>, inspect: Bool = false, _ body:(Article) -> Void) async throws -> Coverage {
        var batch = try await LocalLibrary.scan(location, includingSiblingNotes:true)
        let files = batch.files
        var coverage = Coverage(scanned: files.count)
        batch.sparkPrefix = nil
        if inspect { coverage.inspection.assets = Set(batch.assets.keys) } else { batch.assets = [:] }
        var cursor = 0
        while cursor < files.count {
            try Task.checkCancellation()
            let start = cursor
            var bytes = 0
            repeat {
                bytes += files[cursor].size
                cursor += 1
            } while cursor < files.count && cursor - start < 400 && bytes < LocalLibrary.total - LocalLibrary.perFile
            batch.files = Array(files[start..<cursor])
            var missing = batch.files
            do {
                let library = try await LocalLibrary.load(batch,indexing:false)
                missing = batch.files.filter { library.records[$0.relative] == nil }
                for item in library.articles where !hidden.contains(item.id) &&
                    ReviewPermission.forArticle(item,localLibrary:true) == .modelAllowed {
                    if inspect { coverage.inspection.observe(item, in: library) }
                    body(item)
                }
            } catch LibraryIssue.noReadableFiles { /* Check even a batch with no ordinary reads. */ }
            for entry in missing {
                try Task.checkCancellation()
                let id = "local:" + entry.relative
                guard !hidden.contains(id) else { continue }
                guard ResearchPaper.isPaperPath(entry.relative),
                      let paper = LocalLibrary.researchNote(id, at: location, expectedInode: entry.inode),
                      ReviewPermission.forArticle(paper, localLibrary:true) == .modelAllowed else {
                    coverage.unreadable += 1
                    if inspect { coverage.inspection.failed.insert(id) }
                    continue
                }
                coverage.partial += 1
                if inspect {
                    coverage.inspection.partial.insert(id)
                    coverage.inspection.observe(paper)
                }
                body(paper)
            }
        }
        return coverage
    }
}
