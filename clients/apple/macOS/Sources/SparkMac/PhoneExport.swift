import Foundation
import SparkMobile

/// Makes a phone library of a library of this Mac: `Spark --copy-for-phone <library> <folder> [reading log] [subscriptions]`.
/// A cable then brings the folder onto the phone. The library is only read, and only counts are printed.
/// A folder that already holds a phone library keeps what it has, so the same command can run again.
enum PhoneExport {
    static let argument = "--copy-for-phone"
    static let largest: Int64 = 60 * 1024 * 1024

    struct Report: Equatable {
        var articles = 0, files = 0, missingPictures = 0, webPictures = 0, tooLarge = 0, read = 0, readUnknown = 0
    }

    @MainActor static func run(_ arguments: [String]) async -> Int32 {
        guard let place = arguments.firstIndex(of: argument), arguments.count > place + 2 else { return usage() }
        let rest = arguments.dropFirst(place + 1).map { URL(fileURLWithPath: $0) }
        do {
            let (report, tally) = try await copy(rest[0], to: rest[1], log: rest.count > 2 ? Data(contentsOf: rest[2]) : nil, subscriptions: rest.count > 3 ? Data(contentsOf: rest[3]) : nil)
            print("articles \(report.articles), added \(tally.added), known \(tally.known), marks \(tally.marks), marks kept as text \(tally.unplaced), read \(report.read), log lines without article \(report.readUnknown)")
            print("files \(report.files), pictures on the web \(report.webPictures), pictures missing \(report.missingPictures), files too large \(report.tooLarge)")
            print("subscriptions \(tally.feeds), without a feed \(tally.leftFeeds)")
            return 0
        } catch {
            print("failed: \(type(of: error))")
            return 1
        }
    }

    private static func usage() -> Int32 {
        print("\(argument) <library> <folder> [reading log] [subscriptions]")
        return 2
    }

    @MainActor static func copy(_ source: URL, to target: URL, log: Data? = nil, subscriptions: Data? = nil) async throws -> (Report, PhoneCopy.Tally) {
        let location = try LibraryLocation(source)
        let inside = target.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard !inside.hasPrefix(location.folder.path + "/") else { throw LibraryIssue.protected }
        let library = try await LocalLibrary.load(LocalLibrary.scan(location), indexing: false)
        var report = Report(), phone = PhoneCopy(root: target)
        let opened = try log.map { try dates($0, in: library, &report) } ?? [:]
        for article in library.articles {
            var copy = Self.article(article, in: library, &report)
            copy.opened = opened[article.id]
            try await phone.add(copy)
            report.articles += 1
        }
        if let subscriptions { try phone.add(subscriptions: subscriptions) }
        try phone.finish()
        return (report, phone.tally)
    }

    /// The journal keeps 300 articles, so the log goes through it in pieces.
    private static func dates(_ log: Data, in library: LocalLibrary, _ report: inout Report) throws -> [String: Date] {
        let lines = log.split(separator: 10), ids = library.articles.map(\.id)
        var dates = [String: Date]()
        for start in stride(from: 0, to: lines.count, by: 200) {
            var journal = ReadingJournal(library.location, defaults: nil)
            let part = lines[start..<min(start + 200, lines.count)]
            guard part.contains(where: { (try? JSONSerialization.jsonObject(with: Data($0))) != nil }) else { report.readUnknown += part.count; continue }
            do { _ = try journal.restore(Data(part.joined(separator: [10])), in: library) } catch CocoaError.fileReadCorruptFile { report.readUnknown += part.count; continue }
            dates.merge(journal.lastReadingDates(for: ids)) { max($0, $1) }
        }
        report.read = dates.count
        return dates
    }

    // MARK: One article

    static func article(_ article: Article, in library: LocalLibrary, _ report: inout Report) -> PhoneCopy.Article {
        var copy = PhoneCopy.Article(), files = Files(library: library)
        copy.key = article.id
        (copy.title, copy.category, copy.source, copy.tags) = (article.title, article.kind, article.source, article.tags)
        (copy.starred, copy.later) = (article.wasStarred, article.wasLater)
        copy.updated = article.modified ?? article.meta.collected ?? Date()
        copy.created = article.meta.collected ?? copy.updated
        copy.published = article.meta.published
        copy.author = article.meta.author.isEmpty ? nil : article.meta.author
        copy.seconds = article.meta.seconds
        copy.link = article.meta.episodeURL?.absoluteString ?? article.documents.lazy.compactMap { link(library.original($0.path, of: article)) }.first

        // Lines that the phone says itself, above the title or in front of the text.
        var told: Set<String> = ["来源", "所属节目", "所属会议", "单集笔记", "整理稿见", "单集小结与双语整理稿见"]
        if copy.link != nil { told.formUnion(["链接", "原文链接"]) }
        if copy.author != nil { told.insert("作者") }
        if copy.published != nil { told.formUnion(["发表时间", "发布时间"]) }
        if copy.seconds > 0 { told.insert("时长") }
        if article.meta.collected != nil { told.insert("收录时间") }
        var reflections = article.remark.isEmpty ? [] : [article.remark], parts = [String]()
        let hasScript = article.documents.contains { $0.label == "整理稿" }
        func take(_ document: Article.Document) -> String {
            let text = PhoneText(document.markdown, title: article.title, link: copy.link, told: told) { files.name($0, from: document.path) }
            copy.notes += text.notes
            reflections += text.reflections
            return text.body
        }
        for document in article.documents {
            for path in [document.pdf, document.video].compactMap({ $0 }) { files.attach(path, from: document.path) }
            let isMarked = !ReviewExtract.parse(document.markdown).isEmpty
            switch document.label {
            case "小结":
                copy.isSummarized = true
                parts.append("## 小结\n\n" + take(document) + "\n\n*由 Spark 1.0 写成，可能有误。*")
            case "整理稿":
                let text = take(document)
                if let heading = text.firstRange(of: /^## 演讲稿[ \t]*$/.anchorsMatchLineEndings()) {
                    parts.append(text.replacingCharacters(in: heading, with: "## 整理稿"))
                } else { parts.append("## 整理稿\n\n" + text) }
            // Long, and nobody reads it beside the script. With marks in it, it stays in the text.
            case "英文整理稿", "文字记录":
                if hasScript, !isMarked { files.add(document.label + ".txt", Data(document.markdown.utf8)); continue }
                parts.append((hasScript ? "## " + document.label : "## 原文") + "\n\n" + take(document))
            default:
                var text = take(document)
                let heading = /^## 正文[ \t]*$/.anchorsMatchLineEndings()
                if text.contains(/^## (?:摘要|小结|导读)[ \t]*$/.anchorsMatchLineEndings()) {
                    copy.isSummarized = true
                    if let place = text.firstRange(of: heading) { text.replaceSubrange(place, with: "## 原文") }
                } else if let place = text.firstRange(of: heading) { text.removeSubrange(place) }
                parts.append(text)
            }
        }
        var head = [String]()
        let facts = ArticleFacts(author: copy.author, published: copy.published.map { Int($0.timeIntervalSince1970) }, seconds: copy.seconds > 0 ? copy.seconds : nil)
        if !facts.words.isEmpty { head.append(facts.words) }
        if let link = copy.link { head.append("原网页：" + link) }
        copy.body = (head + parts).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        if copy.isSummarized { copy.summary = article.summary }
        var seen = Set<String>()
        copy.reflection = reflections.filter { seen.insert($0).inserted }.joined(separator: "\n\n")
        copy.files = files.all
        report.files += files.all.count
        report.missingPictures += files.missing
        report.webPictures += files.web
        report.tooLarge += files.tooLarge
        return copy
    }

    /// The address in the header, also one without encryption, which the shelf of the Mac leaves out.
    static func link(_ original: String) -> String? {
        guard original.hasPrefix("---\n"), let end = original.range(of: "\n---\n"),
              let line = original[..<end.lowerBound].firstMatch(of: /\n(?:url|链接|link):[ \t]*["']?(https?:\/\/[^\s"']+)/) else { return nil }
        return String(line.1)
    }

    /// The files of one article under names that differ.
    private final class Files {
        let library: LocalLibrary
        private(set) var all = [PhoneCopy.Article.File]()
        private(set) var missing = 0, web = 0, tooLarge = 0
        private var names = [String: String?]()

        init(library: LocalLibrary) { self.library = library }

        func add(_ name: String, _ data: Data) {
            guard !data.isEmpty else { return }
            all.append(.init(name: free(name), data: data))
        }

        private func free(_ name: String) -> String {
            var result = name, number = 2
            while all.contains(where: { $0.name.lowercased() == result.lowercased() }) {
                let parts = name as NSString
                result = parts.deletingPathExtension + "-\(number)." + parts.pathExtension
                number += 1
            }
            return result
        }

        @discardableResult func attach(_ link: String, from document: String) -> String? {
            guard let path = LibraryAsset.resolve(link, from: document) else { return nil }
            if let known = names[path] { return known }
            guard let asset = library.asset(path) else { return nil }
            var data: Data?
            do {
                let (file, size) = try asset.openVerified(limit: .max)
                defer { try? file.close() }
                if size > PhoneExport.largest { tooLarge += 1 } else { data = try file.readToEnd() }
            } catch {}
            guard let data, !data.isEmpty else { names[path] = .some(nil); return nil }
            let name = free((path as NSString).lastPathComponent)
            all.append(.init(name: name, data: data))
            names[path] = name
            return name
        }

        /// What a picture or a link to a file is called on the phone: the name of an attachment, or the address on the web.
        func name(_ link: String, from document: String) -> String? {
            if let name = attach(link, from: document) { return "attachments/" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name) }
            if let path = LibraryAsset.resolve(link, from: document), let picture = MissingPicture(path, library: library) {
                web += 1
                return picture.address.absoluteString
            }
            missing += 1
            return nil
        }
    }
}

private extension LocalLibrary {
    func original(_ path: String, of article: Article) -> String { article.originals[path] ?? "" }
}

/// A text of Spark 1.0 without its own signs for marks and notes, and without lines that only lead to its other files.
struct PhoneText {
    private(set) var body = "", notes = [String](), reflections = [String]()

    private static let marks = /(?<!=)==([^=\n](?:=?[^=\n])*)==(?!=)((?:\[\^note-\d+\])*)/

    init(_ source: String, title: String, link: String?, told: Set<String> = [], file: (String) -> String?) {
        let source = source.replacing("\r\n", with: "\n").filter { $0 != PhoneCopy.opens && $0 != PhoneCopy.closes }
        var lines = source.components(separatedBy: "\n"), isCode = [Bool](), fence: String?
        for line in lines {
            if let open = fence {
                isCode.append(true)
                if line.trimmingCharacters(in: .whitespaces).hasPrefix(open) { fence = nil }
            } else if let start = line.prefixMatch(of: /\ {0,3}(`{3,}|~{3,})/) {
                fence = String(start.1)
                isCode.append(true)
            } else { isCode.append(false) }
        }
        var dropped = Set<Int>()

        // The thoughts stand behind the link to the original. The author may have a chapter of that name.
        let after = lines.indices.last { !isCode[$0] && lines[$0].hasPrefix("[阅读原文](") } ?? -1
        if let start = lines.indices.last(where: { $0 > after && !isCode[$0] && lines[$0].trimmingCharacters(in: .whitespaces) == "## 读后感" }) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") || $0.hasPrefix("[^note-") } ?? lines.endIndex
            let words = lines[(start + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { reflections.append(words) }
            dropped.formUnion(start..<end)
        }
        var definitions = [String: String]()
        for index in lines.indices where !isCode[index] {
            guard let found = lines[index].wholeMatch(of: /\[\^note-(\d+)\]:[ \t]?(.*)/) else { continue }
            definitions[String(found.1)] = String(found.2)
            dropped.insert(index)
        }

        // The title and what the shelf already says about the article.
        var place = lines.firstIndex { !$0.allSatisfy(\.isWhitespace) } ?? lines.endIndex
        if place < lines.endIndex, lines[place].hasPrefix("# "), lines[place].dropFirst(2).trimmingCharacters(in: .whitespaces) == title {
            dropped.insert(place)
            place = lines[(place + 1)...].firstIndex { !$0.allSatisfy(\.isWhitespace) } ?? lines.endIndex
        }
        while place < lines.endIndex, lines[place].hasPrefix("- ") {
            if let label = lines[place].prefixMatch(of: /- ([^:：]{1,20})[:：]/), told.contains(String(label.1)) { dropped.insert(place) } else if let note = lines[place].prefixMatch(of: /- 备注：/) {
                reflections.append(String(lines[place][note.range.upperBound...]))
                dropped.insert(place)
            }
            place += 1
        }
        for index in lines.indices where !isCode[index] && !dropped.contains(index) {
            if let link, lines[index].trimmingCharacters(in: .whitespaces) == "[阅读原文](\(link))" { dropped.insert(index) }
            // The last line of an episode's note: links to its other files, under a rule.
            if lines[index].hasPrefix("["), lines[index].contains(/\]\(<?\.\.\/(?:speech|transcripts)\//),
               lines[index].components(separatedBy: " · ").allSatisfy({ $0.wholeMatch(of: /\[[^\]]*\]\(.*\)/) != nil }) {
                dropped.insert(index)
                if index > 0, lines[index - 1] == "---" { dropped.insert(index - 1) }
            }
        }

        var used = Set<String>(), made = [String]()
        for index in lines.indices where !isCode[index] && !dropped.contains(index) {
            // What stands between ticks is code and no mark.
            let code = lines[index].contains("`") ? lines[index].ranges(of: /(`+)[^\n]*?\1/) : []
            let line = lines[index]
            lines[index] = line.replacing(Self.marks) { match in
                guard !code.contains(where: { $0.overlaps(match.range) }) else { return String(match.0) }
                let numbers = match.2.matches(of: /note-(\d+)/).map { String($0.1) }
                used.formUnion(numbers)
                made.append(numbers.compactMap { definitions[$0] }.joined(separator: "\n"))
                return "\(PhoneCopy.opens)\(match.1)\(PhoneCopy.closes)"
            }
            lines[index] = Self.linked(lines[index], file)
        }
        notes = made
        // A note whose mark is gone is still the person's.
        reflections += definitions.filter { !used.contains($0.key) && !$0.value.isEmpty }.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }.map(\.value)
        body = lines.indices.filter { !dropped.contains($0) }.map { lines[$0] }.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .newlines)
    }

    /// Pictures get the names of the phone, and links to other files of the library become plain words.
    private static func linked(_ line: String, _ file: (String) -> String?) -> String {
        guard line.contains("](") || line.contains("<img") else { return line }
        func isLocal(_ target: Substring) -> Bool { !target.isEmpty && !target.contains(":") && !target.hasPrefix("#") && !target.hasPrefix("/") }
        return line.replacing(/<img\b[^>]*?\bsrc="([^"]+)"[^>]*>/) { match in isLocal(match.1) ? "![](\(file(String(match.1)) ?? String(match.1)))" : String(match.0) }
            .replacing(/(!?)\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\((?:<([^<>]+)>|((?:[^()]|\([^()]*\))+))\)/) { match in
                let target = match.3 ?? match.4 ?? ""
                guard isLocal(target) else { return String(match.0) }
                if match.1.isEmpty {
                    if !target.lowercased().hasSuffix(".md") { _ = file(String(target)) }
                    return String(match.2)
                }
                return file(String(target)).map { "![\(match.2)](\($0))" } ?? String(match.0)
            }
    }
}
