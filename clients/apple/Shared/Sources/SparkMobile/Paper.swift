import Foundation
import os
import PDFKit
import SparkCapture

/// Papers: what arXiv says about one, and the words of a PDF. The rules are those of Spark 1.0 (`Paper.swift`).
/// Everything is read on this phone, one request after the other.
enum Paper {
    static let category = "论文"
    /// Longer ones are not opened.
    static let maxBytes = 50 * 1024 * 1024, maxPages = 1000
    /// A page of the web with less than that is no paper, so its PDF is read.
    static let minText = 2000
    /// So much of a paper goes to a model.
    static let most = 400_000

    static let beginning = "bytes=0-1023"
    /// The system cannot be stopped inside of a page. A page can be made so that it takes hours.
    static let longest = Duration.seconds(120)

    static let scanned = "这份 PDF 是扫描版，取不出文字。"
    static let locked = "这个 PDF 打不开，可能已损坏或设了密码。"
    static let tooLarge = "PDF 超过50 MB，没有读取。"
    static let tooSlow = "这份 PDF 太复杂，两分钟内没有读完。"
    static let tooLong = "PDF 超过1000页，没有读取。"

    // MARK: Addresses

    /// The number of a paper on arXiv, without its version. Mirrors are ordinary pages.
    static func arxiv(_ url: URL) -> String? {
        guard ["arxiv.org", "www.arxiv.org", "export.arxiv.org"].contains(url.host()?.lowercased() ?? "") else { return nil }
        return url.path().wholeMatch(of: /\/(?:abs|pdf|html)\/(\d{4}\.\d{4,5}|[a-z][a-z-]*(?:\.[A-Z]{2})?\/\d{7})(?:v\d+)?(?:\.pdf)?\/?/).map { String($0.1) }
    }

    static func isPDF(_ url: URL) -> Bool { url.path().lowercased().hasSuffix(".pdf") }
    static func isPDF(_ data: Data) -> Bool { data.starts(with: Array("%PDF-".utf8)) }

    // MARK: arXiv

    struct Meta: Equatable {
        var title = "", authors = [String](), day = "", summary = ""

        var facts: ArticleFacts { ArticleFacts(author: Paper.line(authors), published: ArticleFacts.moment(day)) }
    }

    /// 「A、B、C、D、E 等 N 人」, or fewer of them where the names are long.
    static func line(_ authors: [String]) -> String? {
        let names = authors.compactMap(ArticleFacts.name)
        for count in stride(from: min(5, names.count), to: 0, by: -1) {
            let line = names.prefix(count).joined(separator: "、") + (count < names.count ? " 等 \(names.count) 人" : "")
            if let line = ArticleFacts.name(line) { return line }
        }
        return nil
    }

    static func squash(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// The answer of export.arxiv.org. Nil when it names no paper.
    static func meta(atom data: Data) -> Meta? {
        let reader = Atom(), parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), !(reader.found["id"] ?? "").contains("/api/errors"), let title = reader.found["title"].map(squash), !title.isEmpty else { return nil }
        return Meta(title: title, authors: reader.authors.map(squash).filter { !$0.isEmpty }, day: String(squash(reader.found["published"] ?? "").prefix(10)), summary: squash(reader.found["summary"] ?? ""))
    }

    /// Reads the first entry.
    private final class Atom: NSObject, XMLParserDelegate {
        var found = [String: String](), authors = [String]()
        private var path = [String](), isDone = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            path.append(name)
            if !isDone, path == ["feed", "entry", "author", "name"] { authors.append("") }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if path == ["feed", "entry"] { isDone = true }
            path.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            guard !isDone, path.starts(with: ["feed", "entry"]) else { return }
            if path.count == 3 { found[path[2], default: ""] += text } else if path.count == 4, path[2] == "author", path[3] == "name", !authors.isEmpty { authors[authors.count - 1] += text }
        }
    }

    /// The page of the paper says the same, for when the interface does not answer.
    static func meta(page html: String) -> Meta? {
        var found = [String: [String]]()
        for match in html.prefix(500_000).matches(of: /<meta\s[^<>]{0,20000}>/.ignoresCase()) {
            let tag = String(match.0.dropFirst(5))
            guard let name = FeedText.attribute("name", tag)?.lowercased(), name.hasPrefix("citation_"), let content = FeedText.attribute("content", tag) else { continue }
            found[name, default: []].append(squash(content))
        }
        guard let title = found["citation_title"]?.first, !title.isEmpty else { return nil }
        let authors = (found["citation_author"] ?? []).map { name in
            let parts = name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return parts.count == 2 ? parts[1] + " " + parts[0] : name
        }
        return Meta(title: title, authors: authors, day: (found["citation_date"]?.first ?? "").replacing("/", with: "-"), summary: found["citation_abstract"]?.first ?? "")
    }

    // MARK: Reading

    /// The web page of a paper as Markdown.
    typealias Look = @MainActor (URL) async throws -> String

    /// Nil when the address names no paper.
    @MainActor static func read(_ url: URL, load: Subscriptions.Load, large: Subscriptions.Load, keepLargePDF: Bool = false, look: Look) async throws -> Clipper.Page? {
        if let id = arxiv(url) { return try await read(id, load: load, large: large, keepLargePDF: keepLargePDF, look: look) }
        guard isPDF(url) else { return nil }
        return try await page(of: file(url, large), at: url, keepLargePDF: keepLargePDF, load: load)
    }

    /// What lies at an address that turned out to hold a PDF.
    static func page(of data: Data, at url: URL, keepLargePDF: Bool = false, load: Subscriptions.Load) async throws -> Clipper.Page {
        let name = title(file: url.lastPathComponent)
        let words: Words
        do { words = try await Self.words(of: data) }
        catch let failure as SitePages.Failure where keepLargePDF && failure.errorDescription == scanned {
            words = Words(title: "", text: scanned, stamp: nil)
        }
        var page = Clipper.Page(title: words.title.isEmpty ? name : words.title, text: words.text + unkept(data, keepLargePDF: keepLargePDF), facts: await stamped(words, load: load))
        page.category = category
        page.files = kept(data, name: page.title, keepLargePDF: keepLargePDF)
        return page
    }

    /// For a page that is no text of the web: the PDF that lies there without saying so in its address.
    static func hidden(at url: URL, load: Subscriptions.Load, large: Subscriptions.Load, keepLargePDF: Bool = false) async throws -> Clipper.Page? {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(beginning, forHTTPHeaderField: "Range")
        guard let start = try await probe(request, load: load)?.data, isPDF(start) else { return nil }
        return try await page(of: file(url, large), at: url, keepLargePDF: keepLargePDF, load: load)
    }

    /// One hop from a short cover to its uniquely labelled paper. The cover remains the source.
    @MainActor static func follow(_ url: URL, cover: WebCapture.Page?, load: Subscriptions.Load,
                                  large: Subscriptions.Load, keepLargePDF: Bool = false, capture: Clipper.WebRead) async throws -> Clipper.Page? {
        if let cover, hasBody(cover.markdown) { return nil }
        if cover == nil, let pdf = try await hidden(at: url, load: load, large: large, keepLargePDF: keepLargePDF) { return pdf }

        let origin = cover?.url ?? url
        var request = URLRequest(url: origin, timeoutInterval: 30)
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        guard let answer = try await probe(request, load: load) else { return nil }
        if cover == nil, isPDF(answer.data) {
            return try await page(of: answer.data, at: answer.address, keepLargePDF: keepLargePDF, load: load)
        }
        let html = String(decoding: answer.data, as: UTF8.self)
        guard let link = paperLink(in: html, at: answer.address), link != url, link != origin, link != answer.address else { return nil }

        var paper: Clipper.Page
        if let known = try await read(link, load: load, large: large, keepLargePDF: keepLargePDF, look: { try await capture($0).markdown }) {
            paper = known
        } else if let hidden = try await hidden(at: link, load: load, large: large, keepLargePDF: keepLargePDF) {
            paper = hidden
        } else {
            let found = try await capture(link)
            guard hasBody(found.markdown) else { return nil }
            paper = Clipper.fromWeb(found)
            paper.category = category
        }
        let title = cover?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty {
            paper = Clipper.Page(title: title, text: paper.text, facts: cover.map(Clipper.fromWeb)?.facts ?? paper.facts,
                                category: paper.category, files: paper.files)
        } else if let title = coverTitle(in: html) {
            paper = Clipper.Page(title: title, text: paper.text, facts: paper.facts, category: paper.category, files: paper.files)
        }
        return paper
    }

    /// A usable page survives a failed attempt to add the full paper.
    @MainActor static func expand(_ cover: WebCapture.Page, from url: URL, load: Subscriptions.Load,
                                   large: Subscriptions.Load, keepLargePDF: Bool = false,
                                   capture: Clipper.WebRead) async throws -> Clipper.Page? {
        do {
            return try await follow(url, cover: cover, load: load, large: large, keepLargePDF: keepLargePDF, capture: capture)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            if let cancelled = error as? URLError, cancelled.code == .cancelled { throw cancelled }
            return nil
        }
    }

    private static func probe(_ request: URLRequest, load: Subscriptions.Load) async throws -> Subscriptions.Answer? {
        do { return try await load(request) }
        catch let refused as FeedSource.Refused {
            // A server may reject a Range request even though it serves the full HTML document.
            if refused.status == 416, request.value(forHTTPHeaderField: "Range") != nil { return nil }
            throw Refused(status: refused.status)
        } catch let failure as CapturePolicy.HTTPFailure { throw failure }
        catch let blocked as CapturePolicy.Blocked { throw blocked }
        catch {
            try Task.checkCancellation()
            if let cancelled = error as? URLError, cancelled.code == .cancelled { throw cancelled }
            return nil
        }
    }

    static func hasBody(_ markdown: String) -> Bool {
        markdown.replacing(/!?\[([^\]\n]*)\]\(<[^<>]*>\)/) { $0.0.hasPrefix("!") ? "" : String($0.1) }
            .count(where: { !$0.isWhitespace }) >= 120
    }

    private static func paperLink(in html: String, at base: URL) -> URL? {
        let inert = html.replacing(/<!--[\s\S]*?-->|<(?:script|style|template)\b[^>]*>[\s\S]*?<\/(?:script|style|template)\s*>/.ignoresCase(), with: "")
        let labels: Set<String> = ["read the paper", "read the full paper", "read paper", "阅读论文", "查看论文"]
        let trim = CharacterSet(charactersIn: " →›»>↗.:：")
        var links = Set<URL>()
        for match in inert.matches(of: /<a\s([^>]{1,8192})>([\s\S]{0,4096}?)<\/a\s*>/.ignoresCase()) {
            let words = squash(FeedText.markdown(String(match.2), base: nil)).trimmingCharacters(in: trim).lowercased()
            guard labels.contains(words), let href = FeedText.attribute("href", String(match.1)),
                  !href.isEmpty, !href.hasPrefix("#"),
                  let url = URL(string: href, relativeTo: base)?.absoluteURL, let safe = FeedSource.encrypted(url),
                  var parts = URLComponents(url: safe, resolvingAgainstBaseURL: false) else { continue }
            parts.fragment = nil
            if let link = parts.url { links.insert(link) }
        }
        return links.count == 1 ? links.first : nil
    }

    private static func coverTitle(in html: String) -> String? {
        for pattern in [/<h1\b[^>]*>([\s\S]{0,4096}?)<\/h1\s*>/.ignoresCase(), /<title\b[^>]*>([\s\S]{0,4096}?)<\/title\s*>/.ignoresCase()] {
            if let match = html.firstMatch(of: pattern) {
                let title = squash(FeedText.markdown(String(match.1), base: nil))
                if !title.isEmpty { return title }
            }
        }
        return nil
    }

    /// The date and the authors of a PDF that carries the stamp of arXiv.
    static func stamped(_ words: Words, load: Subscriptions.Load) async -> ArticleFacts {
        guard let id = words.stamp, let meta = await meta(id, load: load) else { return ArticleFacts() }
        return meta.facts
    }

    struct Refused: LocalizedError {
        let status: Int
        /// It may be there later.
        var isPassing: Bool { status == 408 || status == 429 || status >= 500 }
        var errorDescription: String? { isPassing ? "网站暂时没有给出 PDF（\(status)），过一会儿再试。" : "PDF 没有打开（\(status)）。" }
    }

    private static func file(_ url: URL, _ large: Subscriptions.Load) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        do { return try await large(request).data } catch let refused as FeedSource.Refused { throw Refused(status: refused.status) } catch let error as URLError where error.code == .dataLengthExceedsMaximum { throw SitePages.Failure(tooLarge) }
    }

    /// Nil when neither the interface nor the page of the paper answers.
    static func meta(_ id: String, load: Subscriptions.Load) async -> Meta? {
        func ask(_ address: String) async -> Data? {
            guard let url = URL(string: address) else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
            return try? await load(request).data
        }
        if let meta = await ask("https://export.arxiv.org/api/query?id_list=\(id)").flatMap(meta(atom:)) { return meta }
        return await ask("https://arxiv.org/abs/\(id)").flatMap { meta(page: String(decoding: $0, as: UTF8.self)) }
    }

    @MainActor private static func read(_ id: String, load: Subscriptions.Load, large: Subscriptions.Load, keepLargePDF: Bool, look: Look) async throws -> Clipper.Page {
        let meta = await meta(id, load: load)
        try Task.checkCancellation()
        var text = "", problem: (any Error)?
        // Papers of the last years also have a web page, which keeps headings, formulas and pictures.
        if let url = URL(string: "https://arxiv.org/html/\(id)"), let found = try? await look(url) { text = spaced(withoutTitle(found, meta?.title ?? "")) }
        try Task.checkCancellation()
        var data: Data?
        do { data = try await file(URL(string: "https://arxiv.org/pdf/\(id)")!, large) } catch { problem = error }
        try Task.checkCancellation()
        var title = meta?.title ?? ""
        if text.count(where: { !$0.isWhitespace }) < minText {
            text = ""
            if let data {
                do {
                    let words = try await words(of: data)
                    text = words.text
                    if title.isEmpty { title = words.title }
                } catch { problem = error }
            }
        }
        var note = ""
        if text.isEmpty {
            // Without a network it is read later. The abstract is only better than nothing.
            if let problem, problem is CancellationError || problem is URLError || (problem as? Refused)?.isPassing == true { throw problem }
            guard let summary = meta?.summary, !summary.isEmpty else { throw problem ?? SitePages.Failure("没有取到这篇论文的正文。") }
            (text, note) = (summary, "正文没有取到，只存了 arXiv 上的摘要。")
        }
        var page = Clipper.Page(title: title.isEmpty ? "arXiv \(id)" : title, text: (note.isEmpty ? "" : "> " + note + "\n\n") + text + (data.map { unkept($0, keepLargePDF: keepLargePDF) } ?? ""), facts: meta?.facts ?? ArticleFacts())
        page.category = category
        if let data { page.files = kept(data, name: page.title, keepLargePDF: keepLargePDF) }
        return page
    }

    private static let mostKept = 8 * 1024 * 1024
    /// The same words as on Android.
    private static func unkept(_ data: Data, keepLargePDF: Bool) -> String { !keepLargePDF && isPDF(data) && data.count > mostKept ? "\n\n> PDF 超过 8 MB，没有存为附件。" : "" }

    /// The file itself stays beside its text when a service would take it as well.
    private static func kept(_ data: Data, name: String, keepLargePDF: Bool) -> [(name: String, data: Data)] {
        isPDF(data) && data.count <= (keepLargePDF ? maxBytes : mostKept) ? [(InboxFolder.names([String(name.prefix(80)) + ".pdf"])[0], data)] : []
    }

    // MARK: PDF

    struct Words: Sendable { let title, text: String; let stamp: String? }

    /// Whoever comes first gives the result: the work, the clock, or the person who no longer wants it.
    private final class Race: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (waiting: CheckedContinuation<Words, any Error>?.none, result: Result<Words, any Error>?.none))
        var isOver: Bool { state.withLock { $0.result != nil } }
        func give(_ result: Result<Words, any Error>) {
            state.withLock { state in
                guard state.result == nil else { return nil as CheckedContinuation<Words, any Error>? }
                state.result = result
                defer { state.waiting = nil }
                return state.waiting
            }?.resume(with: result)
        }
        func wait(_ waiting: CheckedContinuation<Words, any Error>) {
            let result = state.withLock { state in
                if state.result == nil { state.waiting = waiting }
                return state.result
            }
            if let result { waiting.resume(with: result) }
        }
    }
    /// Threads that read a file, also those that nobody waits for any more.
    private static let threads = OSAllocatedUnfairLock(initialState: 0)

    /// Away from the screen, because a long one takes a while. What takes too long goes on alone, and the others need not wait for it.
    static func words(of data: Data, within time: Duration = longest) async throws -> Words {
        guard threads.withLock({ if $0 < 3 { $0 += 1; return true } else { return false } }) else { throw SitePages.Failure("有几份 PDF 太复杂，还没有停下。请重新打开 Spark 再试。") }
        let race = Race()
        // Not one of the few threads that all other work shares, because the system may never come back from a page.
        let thread = Thread {
            race.give(Result { try read(data, race) })
            threads.withLock { $0 -= 1 }
        }
        thread.stackSize = 8 << 20
        thread.start()
        let clock = Task.detached {
            // In small steps, because the time goes on while the system holds Spark still.
            for _ in 0..<120 { try await Task.sleep(for: time / 120) }
            race.give(.failure(SitePages.Failure(tooSlow)))
        }
        defer { clock.cancel() }
        return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation(race.wait) } onCancel: { race.give(.failure(CancellationError())) }
    }

    private static func read(_ data: Data, _ race: Race) throws -> Words {
        guard data.count <= maxBytes else { throw SitePages.Failure(tooLarge) }
        guard isPDF(data), let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else { throw SitePages.Failure(locked) }
        guard document.pageCount <= maxPages else { throw SitePages.Failure(tooLong) }
        var pages = [String](), size = 0
        for number in 0..<document.pageCount {
            if race.isOver { throw CancellationError() }
            let text = try autoreleasepool {
                guard let page = document.page(at: number) else { return "" }
                let raw = try PDFWordSpacing.text(on: page, cancelled: { race.isOver })
                return letters(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            size += text.utf8.count
            guard size <= 6_000_000 else { throw SitePages.Failure("这份 PDF 的文字太多，没有收下。") }
            pages.append(text)
        }
        guard pages.reduce(0, { $0 + $1.unicodeScalars.count { !$0.properties.isWhitespace } }) >= 20 * pages.count else { throw SitePages.Failure(scanned) }
        return Words(title: squash(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? ""), text: SitePages.words(paragraphs(clean(pages))), stamp: stamp(pages[0]))
    }

    /// The parts of Chinese signs that have a place of their own in Unicode and look like a whole one. The same list as on Android.
    private static let parts = Dictionary(uniqueKeysWithValues: zip("⺠⻄⻅⻆⻉⻋⻓⻔⻘⻙⻚⻛⻜⻝⻢⻣⻤⻥⻦⻧⻨⻩⻬⻮⻰".unicodeScalars, "民西见角贝车长门青韦页风飞食马骨鬼鱼鸟卤麦黄齐齿龙".unicodeScalars))

    /// Some files name these parts where they mean the sign, and then nobody finds the word.
    static func letters(_ text: String) -> String {
        func isPart(_ letter: Unicode.Scalar) -> Bool { (0x2E80...0x2FDF).contains(letter.value) }
        guard text.unicodeScalars.contains(where: isPart) else { return text }
        var whole = String.UnicodeScalarView()
        for letter in text.unicodeScalars {
            if let sign = parts[letter] { whole.append(sign) } else if isPart(letter) { whole.append(contentsOf: String(letter).precomposedStringWithCompatibilityMapping.unicodeScalars) } else { whole.append(letter) }
        }
        return String(whole)
    }

    static func title(file: String) -> String {
        let name = file.lowercased().hasSuffix(".pdf") ? String(file.dropLast(4)) : file
        return squash(name.replacing(/[_-]/, with: " "))
    }

    /// The web pages of arXiv run the number of a section into its name.
    static func spaced(_ text: String) -> String { text.replacing(/(?m)^(#{1,6} (?:[A-Z]|\d{1,2})(?:\.\d{1,2}){0,3})(?=[A-Z][a-z])/) { $0.1 + " " } }

    /// Takes the first heading away when it is the title once more.
    static func withoutTitle(_ text: String, _ title: String) -> String {
        guard !title.isEmpty, let heading = text.firstMatch(of: /(?m)^#{1,6}[ \t]+([^\n]+)\n*/), squash(String(heading.1)).lowercased() == squash(title).lowercased() else { return text }
        return text.replacingCharacters(in: heading.range, with: "")
    }

    private static let references = #"(?:(?:[0-9]{1,2}|[ivx]{1,5})[.)]?\s+)?(?:references|bibliography|参考文献)"#
    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// Takes away the lines that stand at the top and at the bottom of most pages, and the numbers of the pages.
    /// The line above the references becomes a heading.
    static func clean(_ pages: [String]) -> [String] {
        let number = #"^(?:[-–—]\s*[0-9]{1,4}\s*[-–—]|[0-9]{1,4}|[0-9]{1,4}\s*/\s*[0-9]{1,4}|page\s*[0-9]{1,4}(?:\s*of\s*[0-9]{1,4})?)$"#
        let split = pages.map { $0.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) } }
        let edges = split.map { lines in
            let full = lines.indices.filter { !lines[$0].isEmpty }
            return Set(full.prefix(2) + full.suffix(2))
        }
        // The number of a page may stand at either end of such a line. It moves on with the pages, as the numbers of a table do not.
        func key(_ line: String, _ page: Int) -> String {
            let line = squash(line).lowercased()
            // 「Question 3」 on the third page is a heading.
            let words = line.split(separator: " ").filter { Int($0) == nil }
            guard words.count > 1 || words.contains(where: { $0.count >= 4 && !$0.utf8.contains { $0 < 0x80 } }) else { return line }
            if let match = line.wholeMatch(of: /([0-9]{1,4})(\D.*)/), let number = Int(match.1) { return "\(number - page)<" + match.2 }
            if let match = line.wholeMatch(of: /(.*\D)([0-9]{1,4})/), let number = Int(match.2) { return match.1 + ">\(number - page)" }
            return line
        }
        // Left and right pages often have different ones, and the first page has none.
        var counts = [[String: Int]](repeating: [:], count: 3)
        if pages.count >= 3 {
            for (page, (lines, edge)) in zip(split, edges).enumerated() {
                // Some lines stay the same with their number.
                let here = edge.map { lines[$0] }.filter { $0.count <= 120 }
                for key in Set(here.flatMap { [key($0, page), squash($0).lowercased()] }) { for side in [page % 2, 2] { counts[side][key, default: 0] += 1 } }
            }
        }
        let sides = [(pages.count + 1) / 2, pages.count / 2, pages.count]
        func isRunning(_ line: String, _ page: Int) -> Bool {
            let keys = [key(line, page), squash(line).lowercased()]
            return [page % 2, 2].contains { side in keys.contains { counts[side][$0, default: 0] >= max(3, (sides[side] + 1) / 2) } }
        }
        return zip(split, edges).enumerated().map { page, both in
            let (lines, edge) = both
            return lines.enumerated().flatMap { index, line -> [String] in
                guard !line.isEmpty, line.count <= 120 else { return [line] }
                if edge.contains(index), isRunning(line, page) || matches(line.lowercased(), number) { return [] }
                return matches(line.lowercased(), "^" + references + "$") ? ["", "## " + line, ""] : [line]
            }.joined(separator: "\n")
        }
    }

    /// Puts the broken lines of a PDF together. A short line that ends a sentence ends the paragraph.
    static func paragraphs(_ pages: [String]) -> String {
        func isHan(_ letter: Unicode.Scalar) -> Bool { [0x4E00...0x9FFF, 0x3000...0x303F, 0xFF00...0xFFEF].contains { $0.contains(letter.value) } }
        var found = [String]()
        for page in pages {
            let lines = page.components(separatedBy: "\n").map { Array($0.trimmingCharacters(in: .whitespaces).unicodeScalars) }, width = lines.map(\.count).max() ?? 0
            var part = [Unicode.Scalar]()
            func flush() {
                if !part.isEmpty { found.append(String(String.UnicodeScalarView(part))) }
                part = []
            }
            for line in lines {
                guard let first = line.first, let last = line.last else { flush(); continue }
                if part.count >= 2, part.last == "-", Character(part[part.count - 2]).isLetter, Character(first).isLowercase { part.removeLast() } else if let end = part.last, !(isHan(end) && isHan(first)) { part.append(" ") }
                part += line
                if ".!?。！？:：".unicodeScalars.contains(last), Double(line.count) < 0.8 * Double(width) { flush() }
            }
            flush()
        }
        return found.joined(separator: "\n\n")
    }

    /// The text up to its references, which say nothing to a model. A heading in the first fifth of the text is another one.
    static func beforeReferences(_ text: String) -> String {
        var place = text.startIndex
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            place = line.startIndex
            guard line.hasPrefix("#"), line.count <= 130, matches(line.trimmingCharacters(in: .whitespaces).lowercased(), "^#{1,6} " + references + "$") else { continue }
            let head = text[..<place].trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty, head.utf8.count * 5 >= text.utf8.count { return head }
        }
        return text
    }

    /// The number that arXiv prints beside the first page. A number in the text belongs to another paper.
    static func stamp(_ page: String) -> String? {
        page.prefix(20_000).firstMatch(of: /arXiv\s{0,3}:\s{0,3}(?:(\d{4}\.\d{4,5})(?:v\d+)?\s{0,9}\[[A-Za-z][A-Za-z.\-]{0,20}\]|([a-z][a-z-]{0,20}(?:\.[A-Z]{2})?\/\d{7})(?:v\d+)?(?:\s{0,9}\[[A-Za-z][A-Za-z.\-]{0,20}\])?)\s{0,9}\d{1,2}\s{1,3}[A-Z][a-z]{2}\s{1,3}\d{4}/)
            .flatMap { ($0.1 ?? $0.2).map { String($0) } }
    }
}
