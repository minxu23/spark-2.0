import AppKit
import ImageIO
import SparkCore
import SparkMobile

/// Makes a phone library of a library of this Mac: `Spark --copy-for-phone <library> <folder> [reading log] [subscriptions] [--some <n>] [--repair] [--large]`.
/// With `--some`, only articles with something of the person's own on them and the newest n of each category.
/// With `--repair`, articles that nobody changed on the phone are written again, such as after pictures were missing. Notes stay.
/// With `--large`, files up to 150 MB come along instead of 60 MB. That is for an iPad or a Duo, not for a phone.
/// Pictures that lie only on the web are loaded, because the phone shows none from there.
/// Beside the folder, `places.json` says where talks and episodes belong. Alone in the folder of a phone that has the articles, it adds just that.
/// Beside the folder, `phone-ledger.json` says what was written for which article.
/// A cable then brings the folder onto the phone. The library is only read, and only counts are printed.
/// A folder that already holds a phone library keeps what it has, so the same command can run again.
/// For a phone that is in use, begin with the folder as it lies on the phone now: its file of notes is changed, and a copy of
/// an older one would take away what was noted since. Leave out the subscriptions then, or those that were ended come back.
enum PhoneExport {
    static let argument = "--copy-for-phone"
    static let largest: Int64 = 60 * 1024 * 1024
    /// With `--large`, for an iPad or a Duo.
    static let largestThere: Int64 = 150 * 1024 * 1024

    struct Report: Equatable {
        var articles = 0, files = 0, missingPictures = 0, webPictures = 0, loaded = 0, tooLarge = 0, read = 0, readUnknown = 0, skipped = 0
    }

    static let ledger = "phone-ledger.json"

    struct Row: Codable, Equatable {
        struct Left: Codable, Equatable {
            let name, path, why: String
            var size: Int64?
        }
        let id, key: String
        let documents: [String]
        let content, files: String
        let exported: Int
        let left: [Left]
    }

    @MainActor static func run(_ arguments: [String]) async -> Int32 {
        var arguments = arguments, some: Int?
        let repairs = arguments.contains("--repair")
        let limit = arguments.contains("--large") ? largestThere : largest
        arguments.removeAll { ["--repair", "--large"].contains($0) }
        if let place = arguments.firstIndex(of: "--some") {
            guard arguments.count > place + 1, let number = Int(arguments[place + 1]), number >= 0 else { return usage() }
            some = number
            arguments.removeSubrange(place...(place + 1))
        }
        guard let place = arguments.firstIndex(of: argument), arguments.count > place + 2 else { return usage() }
        let rest = arguments.dropFirst(place + 1).map { URL(fileURLWithPath: $0) }
        do {
            let (report, tally) = try await copy(rest[0], to: rest[1], log: rest.count > 2 ? Data(contentsOf: rest[2]) : nil, subscriptions: rest.count > 3 ? Data(contentsOf: rest[3]) : nil, some: some, repairs: repairs, limit: limit)
            print("articles \(report.articles), added \(tally.added), repaired \(tally.repaired), known \(tally.known), marks \(tally.marks), marks kept as text \(tally.unplaced), read \(report.read), log lines without article \(report.readUnknown)")
            print("files \(report.files), pictures loaded \(report.loaded), still only on the web \(report.webPictures), pictures missing \(report.missingPictures), files too large \(report.tooLarge), left out of the library \(report.skipped)")
            print("subscriptions \(tally.feeds), without a feed \(tally.leftFeeds)")
            return 0
        } catch {
            print("failed: \(type(of: error))")
            return 1
        }
    }

    private static func usage() -> Int32 {
        print("\(argument) <library> <folder> [reading log] [subscriptions] [--some <n>] [--repair] [--large]")
        return 2
    }

    @MainActor static func copy(_ source: URL, to target: URL, log: Data? = nil, subscriptions: Data? = nil, some: Int? = nil, repairs: Bool = false, limit: Int64 = largest,
                                load: @escaping Subscriptions.Load = Subscriptions.network) async throws -> (Report, PhoneCopy.Tally) {
        let load = photos(load)
        let location = try LibraryLocation(source)
        guard !(real(target) + "/").hasPrefix(location.folder.path + "/") else { throw LibraryIssue.protected }
        let library = try await LocalLibrary.load(LocalLibrary.scan(location), indexing: false, zeros: true)
        var report = Report(skipped: library.skipped), phone = PhoneCopy(root: target)
        let opened = try log.map { try dates($0, in: library, &report) } ?? [:]
        // In the order of their ids, so that of two files with the same number the same one keeps it every time.
        let all = library.articles.sorted { $0.id < $1.id }
        var keys = [String: String](), numbers = Set<String>()
        for article in all {
            if let number = article.sparkID, !number.isEmpty, numbers.insert(number).inserted { keys[article.id] = number } else { keys[article.id] = article.id }
        }
        let place = target.standardizedFileURL.deletingLastPathComponent().appendingPathComponent(ledger)
        var rows = [Row]()
        do { rows = try JSONDecoder().decode([Row].self, from: Data(contentsOf: place)) } catch CocoaError.fileReadNoSuchFile {}
        var listed = Set(rows.map(\.id)), places = [String: PhoneCopy.Place]()
        for article in all {
            places[PhoneCopy.name(keys[article.id] ?? article.id)] = Self.place(of: article)
        }
        let chosen = some.map { choose($0, of: all, in: library) }
        func keep() throws {
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(rows).write(to: place, options: .atomic)
        }
        do {
            let wanted = all.filter { chosen?.contains($0.id) != false }
            for start in stride(from: 0, to: wanted.count, by: 8) {
                var made = [(copy: PhoneCopy.Article, article: Article, left: [Row.Left])]()
                for article in wanted[start..<min(start + 8, wanted.count)] {
                    let key = keys[article.id] ?? article.id
                    report.articles += 1
                    // Loading the pictures of what stays as it is would be for nothing.
                    if !repairs, listed.contains(PhoneCopy.name(key)), try await phone.has(key) { phone.pass(); continue }
                    var left = [Row.Left]()
                    var copy = Self.article(article, in: library, limit: limit, &report, &left)
                    (copy.key, copy.opened) = (key, opened[article.id])
                    made.append((copy, article, left))
                }
                let ready = await withTaskGroup(of: (Int, PhoneCopy.Article, Int, Int).self) { group in
                    for (index, one) in made.enumerated() {
                        let copy = one.copy
                        group.addTask { let done = await copy.illustrated(load: load); return (index, done.article, done.stored, done.missing) }
                    }
                    var done = [Int: (PhoneCopy.Article, Int, Int)]()
                    for await one in group { done[one.0] = (one.1, one.2, one.3) }
                    return done
                }
                for (index, one) in made.enumerated() {
                    guard let (copy, stored, missing) = ready[index] else { continue }
                    report.loaded += stored
                    report.webPictures += missing
                    guard let written = try await phone.add(copy, repairs: repairs) else { continue }
                    let row = Row(id: written.id, key: copy.key, documents: one.article.documents.map(\.path), content: written.content,
                                  files: written.files, exported: Int(Date().timeIntervalSince1970), left: one.left)
                    if listed.insert(written.id).inserted { rows.append(row) } else if written.isRepaired, let place = rows.firstIndex(where: { $0.id == row.id }) { rows[place] = row }
                }
            }
        } catch {
            // The articles that are written already count as known the next time, so their notes must be there too.
            try? phone.finish()
            try? keep()
            throw error
        }
        try phone.finish()
        try keep()
        // For a phone that has the articles already.
        try JSONEncoder().encode(places).write(to: place.deletingLastPathComponent().appendingPathComponent(PhoneCopy.Place.file), options: .atomic)
        if let subscriptions { try phone.add(subscriptions: subscriptions) }
        try phone.finish()
        return (report, phone.tally)
    }

    /// The loader takes no drawings, so they come to it as photos.
    static func photos(_ load: @escaping Subscriptions.Load) -> Subscriptions.Load {
        { request in
            let answer = try await load(request)
            guard isDrawing(answer.data), let photo = drawn(answer.data) else { return answer }
            return .init(photo, answer.address, lasting: answer.lasting)
        }
    }

    private static func place(of article: Article) -> PhoneCopy.Place? {
        article.documents.first.flatMap {
            place($0.path, isOverview: $0.markdown.contains(/^#+ 大会总结[ \t]*$/.anchorsMatchLineEndings()),
                  material: article.meta.materialClass, order: article.meta.agendaOrder)
        }
    }

    /// The place of an article in its meeting or its show, by the folders of Spark 1.0: `会议/<meeting>/<track>/speech/012_Title.md`.
    /// The migrated library keeps a talk as `会议/<meeting>/<track>/Title.md`. Its files say what they are in `material`, and their number in `order`.
    static func place(_ path: String, isOverview: Bool, material: String? = nil, order: Int? = nil) -> PhoneCopy.Place? {
        var parts = path.components(separatedBy: "/")
        if parts.first == "Spark" { parts.removeFirst() }
        guard parts.count > 2, ["会议", "播客"].contains(parts[0]), let file = parts.last else { return nil }
        if let material {
            var place = PhoneCopy.Place(source: parts[1])
            if parts[0] == "会议", parts.count > 3 { place.track = parts[2] }
            switch material {
            case "大会综述", "节目综述": (place.track, place.role) = (nil, MeetingRole.overview.rawValue)
            case "专题综述": place.role = (place.track == nil ? MeetingRole.theme : .index).rawValue
            default: place.number = order.flatMap { $0 > 0 ? $0 : nil }
            }
            return place
        }
        let name = (file as NSString).deletingPathExtension, isOld = parts[2] == "旧版产物"
        let folders = parts[2..<(parts.count - 1)].filter { $0 != "旧版产物" && $0 != "根目录遗留" }, texts = ["speech", "notes", "transcripts"]
        let isTalk = folders.contains(where: texts.contains)
        var place = PhoneCopy.Place(source: parts[1], number: isTalk ? name.prefixMatch(of: /(\d{1,4})_/).flatMap { Int($0.1) } : nil)
        if parts[0] == "会议", let track = folders.first, track != "topics", !texts.contains(track) { place.track = track }
        if !isTalk {
            // A meeting has one summary. Others beside it speak of a part of it, or are from an earlier run.
            let role: MeetingRole = folders.contains("topics") ? .theme : place.track != nil || isOld ? .index : name != parts[1] ? .theme : isOverview ? .overview : .index
            // Spark 2.0 keeps a new episode right in the folder of its programme. Only what lies in 「topics」 speaks of several.
            if parts[0] == "会议" || folders.contains("topics") || name == parts[1] { place.role = role.rawValue }
        }
        return place
    }

    /// The path as the location of a library has it, also for a folder that is not there yet. Foundation leaves out `/private`.
    private static func real(_ url: URL) -> String {
        var url = url.standardizedFileURL, rest = [String]()
        while url.path != "/", !FileManager.default.fileExists(atPath: url.path) {
            rest.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        guard let found = realpath(url.path, nil) else { return url.path }
        defer { free(found) }
        return rest.reduce(URL(fileURLWithPath: String(cString: found))) { $0.appendingPathComponent($1) }.path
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

    /// Those with marks, thoughts, a remark, a star or "later", and the newest of each category.
    private static func choose(_ newest: Int, of all: [Article], in library: LocalLibrary) -> Set<String> {
        var chosen = Set<String>()
        for article in all {
            let own = article.wasStarred || article.wasLater || !article.remark.isEmpty || article.documents.contains { document in
                let text = PhoneText(document.markdown, title: article.title, link: nil) { _ in nil }
                return !text.reflections.isEmpty || !text.notes.isEmpty || text.body.contains(PhoneCopy.opens)
            }
            if own { chosen.insert(article.id) }
        }
        func date(_ article: Article) -> Date { article.meta.collected ?? article.meta.published ?? article.modified ?? .distantPast }
        for group in Dictionary(grouping: all, by: \.kind).values {
            chosen.formUnion(group.sorted { (date($0), $0.id) > (date($1), $1.id) }.prefix(newest).map(\.id))
        }
        return chosen
    }

    static func isDrawing(_ data: Data) -> Bool {
        let start = String(decoding: data.prefix(600), as: UTF8.self).drop { $0.isWhitespace || $0 == "\u{FEFF}" }.lowercased()
        return start.hasPrefix("<svg") || start.hasPrefix("<?xml") && start.contains("<svg")
    }

    static func isUnreadable(_ data: Data) -> Bool {
        CGImageSourceCreateWithData(data as CFData, nil).map { CGImageSourceGetCount($0) == 0 } ?? true
    }

    static func drawn(_ data: Data) -> Data? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(3, 2400 / max(image.size.width, image.size.height)), width = Int(image.size.width * scale), height = Int(image.size.height * scale)
        guard width > 0, height > 0, let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                                              hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: map)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        return map.representation(using: .png, properties: [:])
    }

    // MARK: One article

    /// The files that an article names, by their paths. With it the files are only named and not read,
    /// so that a whole library can be looked through for changes.
    final class Trace {
        fileprivate(set) var paths = Set<String>()
    }

    static func article(_ article: Article, in library: LocalLibrary, limit: Int64, trace: Trace? = nil, _ report: inout Report, _ left: inout [Row.Left]) -> PhoneCopy.Article {
        var copy = PhoneCopy.Article(), files = Files(library: library, limit: limit, trace: trace)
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
            for path in [document.pdf, document.video].compactMap({ $0 }) where files.attach(path, from: document.path) == nil { files.leftOut(path, from: document.path) }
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
                if hasScript, ReviewExtract.parse(document.markdown).isEmpty { files.add(document.label + ".txt", Data(document.markdown.utf8)); continue }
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
        if let place = place(of: article) {
            (copy.source, copy.track, copy.number, copy.role) = (place.source, place.track, place.number, place.role.flatMap(MeetingRole.init))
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
        report.tooLarge += files.tooLarge
        left = files.left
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
        let limit: Int64
        private(set) var all = [PhoneCopy.Article.File]()
        private(set) var missing = 0, tooLarge = 0
        private var names = [String: String?]()
        private(set) var left = [Row.Left]()
        private var sizes = [String: Int64]()

        /// Notes, once, that a file of the article did not come along.
        func leftOut(_ link: String, from document: String) {
            guard !link.contains("://") else { return }
            let path = LibraryAsset.resolve(link, from: document) ?? link
            trace?.paths.insert(path)
            guard !left.contains(where: { $0.path == path }) else { return }
            left.append(.init(name: (path as NSString).lastPathComponent, path: path, why: sizes[path] == nil ? "missing" : "too large", size: sizes[path]))
        }

        private let trace: Trace?

        init(library: LocalLibrary, limit: Int64, trace: Trace?) { (self.library, self.limit, self.trace) = (library, limit, trace) }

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
            if let trace {
                trace.paths.insert(path)
                let name = free((path as NSString).lastPathComponent)
                all.append(.init(name: name, data: Data()))
                names[path] = name
                return name
            }
            var data: Data?
            do {
                let (file, size) = try asset.openVerified(limit: .max)
                defer { try? file.close() }
                if size > limit {
                    tooLarge += 1
                    sizes[path] = Int64(size)
                } else { data = try file.readToEnd() }
            } catch {}
            guard let data, !data.isEmpty else { names[path] = .some(nil); return nil }
            var own = (path as NSString).lastPathComponent, bytes = data
            // Some pictures are drawings under the name of a photo, which the phone cannot read.
            if asset.mime.hasPrefix("image/"), PhoneExport.isUnreadable(data), let drawn = PhoneExport.drawn(data) {
                (own, bytes) = ((own as NSString).deletingPathExtension + ".png", drawn)
            }
            let name = free(own)
            all.append(.init(name: name, data: bytes))
            names[path] = name
            return name
        }

        /// What a picture or a link to a file is called on the phone: the name of an attachment, or the address on the web.
        func name(_ link: String, from document: String) -> String? {
            if let name = attach(link, from: document) { return "attachments/" + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name) }
            if let path = LibraryAsset.resolve(link, from: document), let picture = MissingPicture(path, library: library) {
                return picture.address.absoluteString
            }
            if LibraryAsset.resolve(link, from: document).flatMap({ sizes[$0] }) == nil { missing += 1 }
            leftOut(link, from: document)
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

    // The signs in front are taken along, so that a longer run of them, such as a rule, is no mark.
    private static var marks: Regex<(Substring, Substring, Substring, Substring)> { /(=*)==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?:(?!=)|(?===(?!=)))((?:\[\^note-\d+\])*)/ }

    init(_ source: String, title: String, link: String?, told: Set<String> = [], file: (String) -> String?) {
        let source = source.replacing("\r\n", with: "\n").filter { $0 != PhoneCopy.opens && $0 != PhoneCopy.closes }
        var lines = source.components(separatedBy: "\n"), isCode = [Bool](), fence: String?
        for line in lines {
            if let open = fence {
                isCode.append(true)
                if line.trimmingCharacters(in: .whitespaces).hasPrefix(open) { fence = nil }
            } else if (line.contains("`") || line.contains("~")), let start = line.prefixMatch(of: /\ {0,3}(`{3,}|~{3,})/) {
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
            guard lines[index].hasPrefix("[^note-"), let found = lines[index].wholeMatch(of: /\[\^note-(\d+)\]:[ \t]?(.*)/) else { continue }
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

        // Compile once per document, and only if the source contains a possible mark.
        let marks = source.contains("==") ? Self.marks : nil
        var used = Set<String>(), made = [String]()
        for index in lines.indices where !isCode[index] && !dropped.contains(index) {
            // What stands between ticks is code and no mark.
            let line = AddressSigns.hidden(lines[index])
            guard let marks, line.contains("==") else {
                lines[index] = Self.linked(AddressSigns.shown(line), file)
                continue
            }
            let code = line.contains("`") ? line.ranges(of: /(`+)[^\n]*?\1/) : []
            lines[index] = line.replacing(marks) { match in
                guard match.1.isEmpty, !code.contains(where: { $0.overlaps(match.range) }) else { return String(match.0) }
                let numbers = match.3.isEmpty ? [] : match.3.matches(of: /note-(\d+)/).map { String($0.1) }
                used.formUnion(numbers)
                made.append(numbers.compactMap { definitions[$0] }.joined(separator: "\n"))
                return "\(PhoneCopy.opens)\(match.2)\(PhoneCopy.closes)"
            }
            lines[index] = Self.linked(AddressSigns.shown(lines[index]), file)
        }
        notes = made
        // A note whose mark is gone is still the person's.
        reflections += definitions.filter { !used.contains($0.key) && !$0.value.isEmpty }.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }.map(\.value)
        body = lines.indices.filter { !dropped.contains($0) }.map { lines[$0] }.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .newlines)
    }

    /// Pictures get the names of the phone, and links to other files of the library become plain words.
    private static func linked(_ line: String, _ file: (String) -> String?) -> String {
        guard line.contains("](") || line.contains("<img") || line.contains("![[") else { return line }
        func isLocal(_ target: Substring) -> Bool { !target.isEmpty && !target.contains(":") && !target.hasPrefix("#") && !target.hasPrefix("/") }
        return line.replacing(/<img\b[^>]*?\bsrc="([^"]+)"[^>]*>/) { "![](<\($0.1)>)" }
            .replacing(/!\[\[([^\[\]|]+\.(?:png|jpe?g|gif|webp|avif|heic|bmp|pdf))(?:\|[^\[\]]*)?\]\]/.ignoresCase()) { "![](<\($0.1)>)" }
            // A picture that is a link opens in Spark. The phone draws no other kind.
            .replacing(/\[(!\[[^\[\]]*\]\((?:<[^<>]+>|(?:[^()]|\([^()]*\))+)\))\]\((?:<[^<>]*>|(?:[^()]|\([^()]*\))*)\)/) { String($0.1) }
            .replacing(/(!?)\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\((?:<([^<>]+)>|((?:[^()"]|\([^()]*\))+?))(?:[ \t]+"[^"]*")?\)/) { match in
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
