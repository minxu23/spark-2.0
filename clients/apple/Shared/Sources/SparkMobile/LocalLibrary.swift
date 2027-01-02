import Foundation
import SparkCore

/// 「本机资料库」: the person's own materials on this phone, for which no service is needed.
///
/// It answers the same requests as a service, so every screen that reads a service also reads this library.
/// Each document has a folder of its own. A change writes the new text beside the old one and then replaces
/// the entry, so a document is there in its old or in its new form and never in between.
public actor LocalLibrary {
    /// Until when an article is not sent to the Mac, because what was just done to it can still be taken back.
    var heldBack = [String: ContinuousClock.Instant]()
    public enum Problem: LocalizedError, Equatable {
        /// The files are protected while the phone is locked.
        case closed
        case disk
        /// A file of one article is gone.
        case missing

        public var errorDescription: String? {
            switch self {
            case .closed: "本机资料库暂时读不出来，内容仍在这台设备上。解锁后再试。"
            case .disk: "没有存进本机资料库。请解锁后再试，或检查剩余空间。"
            case .missing: "这一篇在这台设备上的文件不完整。"
            }
        }
    }

    /// What the person did with an article. It lives in the reading state of this phone and not in the library.
    public struct State: Sendable, Equatable {
        struct Mark: Sendable, Equatable {
            let id: UUID
            let quote, note: String
        }
        var read = false, starred = false, later = false
        var marks = [Mark]()
        var reflection = ""
        /// When it was read last, on this phone or on another one.
        var opened: Date?
        /// The accounts that some of the notes came from.
        var accounts = Set<String>()
        var tags = [String]()
        /// Notes that only the service has.
        var more = 0

        var notes: Int { marks.count + (reflection.isEmpty ? 0 : 1) + more }
    }

    public typealias States = @MainActor @Sendable () -> [String: State]
    typealias There = @MainActor @Sendable () -> Guests.Snapshot?

    struct Entry: Codable, Sendable, Equatable {
        struct File: Codable, Sendable, Equatable {
            let name, digest: String
            let size: Int
        }
        enum Page: Codable, Sendable, Equatable {
            /// The text of the web page is still to be read.
            case waiting(String)
            case failed(String, reason: String)
        }

        var version = 1
        let id: String
        var title: String
        var rev: Int
        let created: Int
        var updated: Int
        var category = "", source = "", summary = ""
        var archived = false
        var files = [File]()
        /// The last request that wrote this. The same one again changes nothing.
        var request = ""
        var page: Page?
        /// The subscription that brought it, and what the source says about it.
        var feed: UUID?
        var link: String?
        var published: Int?
        var author: String?
        var seconds: Int?
        var audio: String?
        var video: String?
        /// What the feed itself gave of the text, for a page that cannot be read.
        var given: String?
        var transcript: String?
        /// The model that wrote the summary.
        var writer: String?
        /// Whether the words of the episode lie beside the text.
        var hasWords: Bool?
        /// The account of a service that it came from. It does not go on to another one.
        var origin: String?
        /// The articles that a report was made of.
        var sources: [String]?
        /// The digest of the collected item that it was made of.
        var collected: String?
        /// A selection and a paywall preview are not reusable as a complete article.
        var visibleKind: VisiblePage.Kind?
        /// Independent of the current subscription list and of the number of saved episodes.
        var singleEpisode: Bool?
        var learningPlaylist: Bool?
        /// The subscription that brought it is not of the site that the page lies on.
        var isGuest: Bool?
        /// The text is that of a paper, although a subscription brought it and its category stays.
        var holdsPaper: Bool?

        /// Of a talk at a meeting: the track it belongs to, and its number in the list of its meeting.
        var track: String?
        var number: Int?
        /// A page about a meeting rather than a talk at it: `MeetingRole`.
        var role: String?

        var isPaper: Bool { category == Paper.category || holdsPaper == true }

        var bytes: Int { files.reduce(0) { $0 + $1.size } }
    }

    static let member = "me"
    /// Stands where the text of a page belongs until it has been read.
    public static let placeholder = "这里只存了链接，没有抓取正文。"
    /// The same for a PDF that the person collected.
    static let unread = "这里只存了 PDF，还没有取出文字。"

    /// The PDF whose words are still to be read stands where another article has the address of its page.
    static func file(in address: String) -> String? { address.hasPrefix("file:") ? String(address.dropFirst(5)) : nil }
    private static func gap(in body: String) -> Range<String.Index>? { body.range(of: placeholder, options: .backwards) ?? body.range(of: unread, options: .backwards) }
    static let categories = ["播客", "会议", "信息", "论文", "剪藏", "简报", "随手记", "报告"]

    /// No address on any network. Requests to it never leave the app.
    static let route = try! ServiceRoute(addresses: [URL(string: "https://library.invalid")!])
    static let info = try! JSONDecoder().decode(Capabilities.self, from: JSONSerialization.data(withJSONObject: [
        "version": 1, "workspace": "local", "service": "team", "member": member, "role": "owner", "paired": true, "episode": false, "remaining": 0,
        "reading": true, "library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": true] as [String: Any]
    ] as [String: Any]))

    public nonisolated let root: URL
    private nonisolated var documents: URL { root.appending(path: "Documents") }
    var entries = [String: Entry]() { didSet { (own, joined) = (nil, nil) } }
    /// What the lists show, without and with the rows of a service. Every page of a list needs all of it.
    var own: Joined?
    var joined: Joined?
    /// Finding out which page an address names takes a while, and the same ones are asked for again and again.
    var identities = [String: String]()
    private var loaded = false
    /// Told after every change of an article.
    private var changed: (@Sendable () -> Void)?
    /// Entries that a newer Spark wrote or that are broken. They stay as they are.
    public private(set) var damaged = 0

    /// The research projects of this phone, which its pages ask for in the way of a service.
    nonisolated let studies: PhoneResearch

    public init(_ root: URL) { (self.root, studies) = (root, PhoneResearch(root.appending(path: "研究项目"))) }

    /// Where the reading state of this library lies. Apart from that of the services, so nothing that clears theirs comes here.
    nonisolated var notes: URL { root.appending(path: "Reading") }

    /// Whether the person was in the library when the app was left.
    nonisolated var wasOpen: Bool {
        get { FileManager.default.fileExists(atPath: root.appending(path: "open").path) }
        set {
            let mark = root.appending(path: "open")
            if newValue {
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: mark.path, contents: nil)
            } else {
                try? FileManager.default.removeItem(at: mark)
            }
        }
    }

    // MARK: Topics

    private nonisolated var topicsFile: URL { root.appending(path: "topics.json") }

    func topicChoices() -> TopicChoices {
        (try? Data(contentsOf: topicsFile)).flatMap { try? JSONDecoder().decode(TopicChoices.self, from: $0) } ?? TopicChoices()
    }

    func decide(_ change: @Sendable (inout TopicChoices) -> Void) {
        // What cannot be read, such as what a newer build wrote, is not written over.
        if let data = try? Data(contentsOf: topicsFile), (try? JSONDecoder().decode(TopicChoices.self, from: data)) == nil { return }
        var choices = topicChoices()
        change(&choices)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(choices).write(to: topicsFile, options: Self.options)
    }

    // MARK: Files

    static var options: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        .atomic
        #endif
    }

    /// Also used as the name of a folder.
    /// The same name for the same text.
    static func name(of text: String) -> String {
        let mark = Array(SparkTransport.fingerprint(Data(text.utf8)))
        return [mark[0..<8], mark[8..<12], mark[12..<16], mark[16..<20], mark[20..<32]].map { String($0) }.joined(separator: "-")
    }

    static func isName(_ id: String) -> Bool { id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]{0,127}/) != nil }

    /// Remembers what the person deleted for good. A folder that is merely missing or broken says nothing about that.
    private func grave(_ id: String) -> URL { root.appending(path: "Deleted").appending(path: id) }
    func folder(_ id: String) -> URL { documents.appending(path: id) }
    static func body(_ rev: Int) -> String { "body-\(rev).md" }

    func load() throws {
        guard !loaded else { return }
        let folders: [URL]
        do { folders = try FileManager.default.contentsOfDirectory(at: documents, includingPropertiesForKeys: nil) } catch CocoaError.fileReadNoSuchFile {
            loaded = true
            return
        } catch { throw Problem.closed }
        var found = [String: Entry](), broken = 0
        for folder in folders {
            let name = folder.lastPathComponent
            // Left behind when the app was ended while it wrote a new one.
            if name.hasPrefix(".new-") { try? FileManager.default.removeItem(at: folder); continue }
            guard Self.isName(name) else { continue }
            let data: Data
            do { data = try Data(contentsOf: folder.appending(path: "entry.json")) } catch CocoaError.fileReadNoSuchFile {
                broken += 1
                continue
            } catch { throw Problem.closed }
            guard let entry = try? JSONDecoder().decode(Entry.self, from: data), entry.version == 1, entry.id == name else { broken += 1; continue }
            found[name] = entry
        }
        (entries, damaged, loaded) = (found, broken, true)
    }

    func text(_ entry: Entry) throws -> String {
        do { return try String(contentsOf: folder(entry.id).appending(path: Self.body(entry.rev)), encoding: .utf8) } catch CocoaError.fileReadNoSuchFile { throw Problem.missing } catch { throw Problem.closed }
    }

    func save(_ entry: Entry) throws {
        do { try JSONEncoder().encode(entry).write(to: folder(entry.id).appending(path: "entry.json"), options: Self.options) } catch { throw Problem.disk }
        entries[entry.id] = entry
        changed?()
    }

    /// What a cable brought about articles from the Mac. An article that was changed here takes it too, because it says nothing about the text.
    func takePlaces() async throws {
        let list = root.appending(path: PhoneCopy.Place.file)
        guard let data = try? Data(contentsOf: list), let places = try? JSONDecoder().decode([String: PhoneCopy.Place].self, from: data) else { return }
        try load()
        let ids = Array(places.keys)
        for start in stride(from: 0, to: ids.count, by: 50) {
            var placed = [String: Entry]()
            for id in ids[start..<min(start + 50, ids.count)] {
                guard let place = places[id], var entry = entries[id], entry.origin == PhoneCopy.origin,
                      (entry.source, entry.track, entry.number, entry.role) != (place.source, place.track, place.number, place.role) else { continue }
                (entry.source, entry.track, entry.number, entry.role) = (place.source, place.track, place.number, place.role)
                do { try JSONEncoder().encode(entry).write(to: folder(id).appending(path: "entry.json"), options: Self.options) } catch { throw Problem.disk }
                placed[id] = entry
            }
            if !placed.isEmpty { entries.merge(placed) { $1 } }
            await Task.yield()
        }
        changed?()
        // Only now, so that what was cut short begins again.
        try? FileManager.default.removeItem(at: list)
    }

    /// Articles that came from the Mac before `excerpt` knew the facts of Spark 1.0 show these in the lists. Everything else of them stays.
    func mendSummaries() async throws {
        try load()
        let ids = entries.values.filter { $0.origin == PhoneCopy.origin && $0.summary.starts(with: /时长：约|视频链接：|<!-- spark-|本目录由 summit2md|由 summit2md/) }.map(\.id)
        for start in stride(from: 0, to: ids.count, by: 50) {
            var mended = [String: Entry]()
            for id in ids[start..<min(start + 50, ids.count)] {
                guard var entry = entries[id], let words = (try? text(entry)).map(Self.excerpt), !words.isEmpty, words != entry.summary else { continue }
                entry.summary = words
                do { try JSONEncoder().encode(entry).write(to: folder(id).appending(path: "entry.json"), options: Self.options) } catch { throw Problem.disk }
                mended[id] = entry
            }
            if !mended.isEmpty { entries.merge(mended) { $1 } }
            // A page or a list may be asked for meanwhile.
            await Task.yield()
        }
        if !ids.isEmpty { changed?() }
    }

    func create(_ entry: Entry, body: String, files: [Data]) throws {
        try create(entry, body: body) { place in
            for (file, data) in zip(entry.files, files) { try data.write(to: place.appending(path: file.digest), options: Self.options) }
        }
    }

    /// `fill` puts the files into their folder.
    private func create(_ entry: Entry, body: String, fill: (URL) throws -> Void) throws {
        guard !FileManager.default.fileExists(atPath: folder(entry.id).path) else { throw Problem.disk }
        let making = documents.appending(path: ".new-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: making.appending(path: "files"), withIntermediateDirectories: true)
            try fill(making.appending(path: "files"))
            try Data(body.utf8).write(to: making.appending(path: Self.body(entry.rev)), options: Self.options)
            try JSONEncoder().encode(entry).write(to: making.appending(path: "entry.json"), options: Self.options)
            try FileManager.default.moveItem(at: making, to: folder(entry.id))
        } catch {
            try? FileManager.default.removeItem(at: making)
            throw Problem.disk
        }
        try? FileManager.default.removeItem(at: grave(entry.id))
        entries[entry.id] = entry
        changed?()
    }

    func replace(_ old: Entry, title: String, body: String, _ change: (inout Entry) -> Void = { _ in }) throws -> Entry {
        var new = old
        (new.title, new.rev, new.updated, new.summary) = (title, old.rev + 1, Self.now, Self.excerpt(body))
        change(&new)
        let place = folder(old.id)
        do { try Data(body.utf8).write(to: place.appending(path: Self.body(new.rev)), options: Self.options) } catch { throw Problem.disk }
        do { try save(new) } catch {
            try? FileManager.default.removeItem(at: place.appending(path: Self.body(new.rev)))
            throw error
        }
        try? FileManager.default.removeItem(at: place.appending(path: Self.body(old.rev)))
        return new
    }

    private static var now: Int { Int(Date().timeIntervalSince1970) }

    /// The beginning of the text without headings, pictures and addresses.
    static func excerpt(_ body: String) -> String {
        // A comment is for programs, also where it runs over several lines. 「summit2md」 stands in one and is looked for below.
        let isMade = body.prefix(2000).contains("summit2md")
        var lines = body.prefix(100_000).replacing(/(?s)<!--.*?(-->|$)/, with: "").split(whereSeparator: \.isNewline).prefix(200)
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        // Talks and episodes of Spark 1.0 begin with a list of facts. Behind it stands one line that says it all, or the talk itself.
        if lines.contains(where: { $0.hasPrefix("- 时长：约") }), let start = lines.firstIndex(where: { $0.hasPrefix("## ") }) {
            let isGist = lines[start] == "## 议题小结"
            lines = lines[(start + 1)...]
            if isGist, let line = lines.first, line.hasPrefix("**") { lines = lines.prefix(1) }
        }
        // The page of a whole meeting begins with how it was made.
        if isMade || lines.contains(where: { $0.contains("summit2md") }), let start = lines.firstIndex(of: "### 大会概览") ?? lines.firstIndex(of: "### 主题综述") ?? lines.firstIndex(where: { $0.hasPrefix("## ") }) {
            lines = lines[(start + 1)...]
        }
        var words = ""
        for line in lines where words.count < 160 {
            guard !line.hasPrefix("#"), !line.hasPrefix("!["), !line.hasPrefix("<!--"), !ArticleFacts.isFact(String(line)), !line.hasPrefix("```"), line != placeholder, line != unread else { continue }
            let plain = ArticleText.plain(line.short(600)).trimmingCharacters(in: CharacterSet(charactersIn: ">-*| ").union(.whitespaces))
            if !plain.isEmpty { words += (words.isEmpty ? "" : " ") + plain }
        }
        return words.short(160)
    }

    // MARK: Collecting

    func title(from address: String) throws -> String? {
        try load()
        let page = LinkText.identity(address)
        return entries.values.first { !$0.archived && $0.link.map { LinkText.identity($0) } == page }?.title
    }

    /// Only locally collected, readable articles qualify. A synced document
    /// may belong to an account which is no longer selected.
    func savedArticle(_ address: String) throws -> Entry? {
        try load()
        guard let clean = VisiblePage.source(address), LinkText.identity(clean) == LinkText.identity(address),
              InboxItem.video(in: clean) == nil, let url = URL(string: clean), !Paper.isPDF(url) else { return nil }
        let identity = LinkText.identity(clean)
        let candidates = entries.values.filter { row in
            guard !row.archived, row.origin == nil, row.feed == nil, row.category == "剪藏",
                  row.page == nil, let link = row.link,
                  row.visibleKind != .partial, row.visibleKind != .selection,
                  URL(string: link)?.fragment == URL(string: address)?.fragment,
                  let stored = VisiblePage.source(link), LinkText.identity(stored) == LinkText.identity(link) else { return false }
            return LinkText.identity(stored) == identity
        }.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }
        for row in candidates {
            guard let body = try? text(row), !body.contains(Self.placeholder) else { continue }
            // Older imports place the remark and selected text before the URL.
            // Only text which replaced the placeholder below it can be an article.
            let lines = body.split(whereSeparator: \.isNewline)
            guard let link = row.link, let index = lines.firstIndex(of: Substring("原网页：" + link)) else { continue }
            let article = lines.suffix(from: index + 1).contains { line in
                !line.hasPrefix("原网页：") && !line.hasPrefix(">") && !line.hasPrefix("![") &&
                    !ArticleFacts.isFact(String(line)) && !line.trimmingCharacters(in: .whitespaces).isEmpty
            }
            if article { return row }
        }
        return nil
    }

    /// Takes in something that was collected on this phone. The same item again is there already.
    /// One that was changed after it came here, such as when Spark was ended before it left the inbox, becomes another article.
    @discardableResult func collect(_ item: InboxItem, files: [Data]) throws -> String {
        try load()
        var id = item.id.uuidString.lowercased()
        let words = Self.digest(item.title, item.body)
        // Only pictures of the page. A file that the person shared is taken as it is.
        let unwanted = RemovedPictures.known(in: root), placed = Set(item.placedPictures ?? [])
        let dropped = Set(item.files.filter { placed.contains($0.name) && unwanted.contains($0.digest) }.map(\.name))
        let kept = item.files.filter { !dropped.contains($0.name) }
        let contents = zip(item.files, files).filter { !dropped.contains($0.0.name) }.map(\.1)
        let single = item.episodeSource != nil && item.address != nil && item.files.isEmpty && item.text.isEmpty
        if single, let url = item.address, item.remark.isEmpty {
            let identity = LinkText.identity(url)
            if let previous = entries.values.first(where: {
                !$0.archived && $0.origin == nil && $0.category == "播客" &&
                $0.link.map(LinkText.identity) == identity
            }) { return previous.id }
        }
        if !single, item.remark.isEmpty, let address = item.address,
           (item.text.isEmpty && item.files.isEmpty || item.visibleKind == .article),
           let saved = try savedArticle(address) {
            if item.text.isEmpty, item.files.isEmpty,
               item.title.isEmpty || DefaultTitle.standsFor(address, item.title) ||
               item.title == saved.title || item.visibleKind == .link { return saved.id }
            if item.visibleKind == .article, saved.collected == words,
               saved.files.map(\.digest) == kept.map(\.digest) { return saved.id }
        }
        if let known = entries[id] {
            // An entry of an earlier version does not say what it was made of.
            if let collected = known.collected { if collected == words { return id } } else if known.title == item.title.short(300), (try? text(known)) == item.body { return id }
            // The same name every time, because the item may come again.
            id = Self.name(of: id + words)
            if entries[id] != nil { return id }
        }
        var page = item.address.flatMap { item.text.isEmpty && item.video == nil ? $0 : nil }, body = Self.without(dropped, item.body)
        // A PDF alone is a paper, as in Spark 1.0. Beside words or other files it belongs to a note.
        let paper = item.address == nil && item.text.isEmpty && item.files.count == 1 && item.files[0].name.lowercased().hasSuffix(".pdf") ? item.files[0].name : nil
        if let paper { (page, body) = ("file:" + paper, body + "\n\n" + Self.unread) }
        var entry = Entry(id: id, title: item.title.short(300), rev: 1, created: Self.now, updated: Self.now,
                          category: paper != nil ? Paper.category : item.address == nil && item.shared != true ? "随手记" : "剪藏", source: String((item.address.flatMap { URL(string: $0)?.host() } ?? "").prefix(200)),
                          summary: Self.excerpt(body), files: kept.map { .init(name: $0.name, digest: $0.digest, size: $0.size) },
                          page: page.map { .waiting($0) }, link: item.address, collected: words, visibleKind: item.visibleKind)
        if single {
            entry.singleEpisode = true
            entry.learningPlaylist = item.learningPlaylist
            entry.category = "播客"
            entry.video = item.video
            entry.page = nil
            if let show = item.episodeSource?.trimmingCharacters(in: .whitespacesAndNewlines), !show.isEmpty {
                entry.source = String(show.prefix(200))
            }
        }
        try create(entry, body: body, files: contents)
        return id
    }

    /// A nil write alone is not proof of collection. Leave the candidate pending
    /// unless there is an accessible local record, including after an interrupted save.
    func acceptCandidate(_ item: FeedItem, of feed: Feed, isOwn: Bool, others: Set<UUID>, at date: Date = .now) throws -> (id: String, created: Bool) {
        let created = try take(item, of: feed, at: date, isOwn: isOwn, others: others)
        let match = EpisodeMatch(item, feed: feed, own: isOwn, others: others)
        guard let id = created ?? entries.values.first(where: match.matches)?.id,
              let row = entries[id], row.origin == nil, !row.archived,
              FileManager.default.isReadableFile(atPath: folder(id).appending(path: Self.body(row.rev)).path) else { throw Problem.missing }
        return (id, created != nil)
    }

    /// Takes in what a subscription brought. Nil when it is there already.
    func take(_ item: FeedItem, of feed: Feed, at date: Date, isOwn: Bool = true, others: Set<UUID> = []) throws -> String? {
        try load()
        let match = EpisodeMatch(item, feed: feed, own: isOwn, others: others)
        guard entries[match.id] == nil, !entries.values.contains(where: match.matches) else { return nil }
        let id = match.id, published = match.published, link = item.link.isEmpty ? nil : item.link
        let text = unwelcome(item.text)
        let page = item.isWhole ? nil : link
        // Many shows name themselves as the author.
        let facts = ArticleFacts(author: item.author.isEmpty || item.author == feed.title ? nil : item.author, published: published, seconds: item.seconds > 0 ? item.seconds : nil)
        let begin = page == nil ? "" : Self.excerpt(text)
        let body = [facts.line, begin.isEmpty ? "" : "> " + begin, link.map { "原网页：" + $0 } ?? "",
                    page == nil ? text : Self.placeholder].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let entry = Entry(id: id, title: item.title.short(300), rev: 1, created: Self.now, updated: Int(date.timeIntervalSince1970), category: feed.kind,
                          source: feed.title, summary: Self.excerpt(text), page: page.map { .waiting($0) }, feed: feed.id, link: link,
                          published: published, author: facts.author, seconds: facts.seconds,
                          audio: item.audio.isEmpty ? nil : item.audio, video: item.video.isEmpty ? nil : item.video,
                          given: page != nil && text.count > begin.count ? text.short(200_000) : nil,
                          transcript: item.transcript.isEmpty ? nil : item.transcript, isGuest: isOwn ? nil : true)
        try create(entry, body: body, files: [])
        return id
    }

    func rename(feed: UUID, to name: String) throws {
        try load()
        for var entry in entries.values where entry.feed == feed && entry.source != name {
            entry.source = name
            try save(entry)
        }
    }

    /// The pages that are still to be read, the latest first.
    func waiting() throws -> [(id: String, address: String, isFed: Bool)] {
        try load()
        return entries.values.filter { !$0.archived }.sorted { ($0.created, $0.id) > ($1.created, $1.id) }.compactMap {
            if case .waiting(let address) = $0.page { ($0.id, address, $0.feed != nil) } else { nil }
        }
    }

    func page(_ id: String) throws -> Entry.Page? {
        try load()
        return entries[id]?.page
    }

    /// Puts the text of the page where it belongs. Nil when the person took that place out of the article meanwhile.
    func arrived(_ id: String, title: String, text: String, facts: ArticleFacts = ArticleFacts(), category: String? = nil, files: [(name: String, data: Data)] = [], expectedRevision: Int? = nil) throws -> (title: String, rev: Int)? {
        try load()
        guard var entry = entries[id], let page = entry.page else { return nil }
        guard !entry.archived, expectedRevision == nil || expectedRevision == entry.rev else { return nil }
        let address = switch page { case .waiting(let address): address; case .failed(let address, _): address }
        let old = try self.text(entry)
        guard let place = Self.gap(in: old) ?? entry.given.flatMap({ old.range(of: $0, options: .backwards) }) else {
            entry.page = nil
            try save(entry)
            return nil
        }
        // A title that the person wrote stays.
        let file = Self.file(in: address)
        let isPlain = DefaultTitle.standsFor(address, entry.title) || file.map { [$0, Paper.title(file: $0), String($0.dropLast(4))].contains(entry.title) } == true
        let name = isPlain && SparkText.hasVisibleText(title) ? title.short(300) : entry.title
        let unwanted = RemovedPictures.known(in: root)
        let dropped = Set(files.filter { unwanted.contains(SparkTransport.fingerprint($0.data)) }.map(\.name))
        // A page of a subscription keeps its pictures on the web, where only their addresses tell them apart.
        let text = unwelcome(Self.without(dropped, text))
        let more = try add(files.filter { !dropped.contains($0.name) }, to: id)
        // What the subscription said about it stands there already.
        let found = ArticleFacts(author: entry.author == nil ? facts.author : nil, published: entry.published == nil ? facts.published : nil)
        var body = old.replacingCharacters(in: place, with: text)
        if !found.line.isEmpty {
            let origin = "原网页：" + address
            if let line = body.range(of: origin), line.lowerBound < place.lowerBound { body.replaceSubrange(line, with: found.line + "\n\n" + origin) } else { body = found.line + "\n\n" + body }
        }
        let new = try replace(entry, title: name, body: body) {
            ($0.page, $0.given) = (nil, nil)
            if let category {
                if $0.category == "剪藏" { $0.category = category } else if category == Paper.category { $0.holdsPaper = true }
            }
            ($0.author, $0.published) = (entry.author ?? facts.author, entry.published ?? facts.published)
            $0.files += more
            // Reading its page does not make an article newer.
            if entry.feed != nil { $0.updated = entry.updated }
        }
        return (new.title, new.rev)
    }

    func unwelcome(_ text: String) -> String { RemovedPictures.unwelcome(text, in: root) }

    /// The text without the pictures of these files.
    static func without(_ names: Set<String>, _ text: String) -> String {
        guard !names.isEmpty else { return text }
        let places = PictureRemoval.references(in: text).enumerated()
            .filter { ArticleBlock.attachment($0.element.target).map(names.contains) == true }.map(\.offset)
        return PictureRemoval.removing(at: Set(places), from: text)
    }

    /// Puts pictures into an article that named them on the web. Nil when it was changed meanwhile.
    func illustrate(_ id: String, over rev: Int, text: String, files: [(name: String, data: Data)]) throws -> Int? {
        try load()
        guard let entry = entries[id], entry.rev == rev, !entry.archived else { return nil }
        let more = try add(files, to: id)
        return try replace(entry, title: entry.title, body: text) {
            $0.files += more
            // Neither the summary nor the date speaks of pictures.
            ($0.summary, $0.updated) = (entry.summary, entry.updated)
        }.rev
    }

    /// Lies beside the others before the entry names it.
    func add(_ files: [(name: String, data: Data)], to id: String) throws -> [Entry.File] {
        let place = folder(id).appending(path: "files")
        do {
            if !files.isEmpty { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
            return try files.map { file in
                let digest = SparkTransport.fingerprint(file.data)
                try file.data.write(to: place.appending(path: digest), options: Self.options)
                return .init(name: file.name, digest: digest, size: file.data.count)
            }
        } catch { throw Problem.disk }
    }

    /// The text that the feed gave takes the place of the page. The new title and revision when that changed the article.
    @discardableResult func missed(_ id: String, _ reason: String) throws -> (title: String, rev: Int)? {
        try load()
        guard var entry = entries[id], case .waiting(let address) = entry.page else { return nil }
        entry.page = .failed(address, reason: reason)
        let old = try text(entry)
        guard let given = entry.given, let place = Self.gap(in: old) else {
            try save(entry)
            return nil
        }
        let new = try replace(entry, title: entry.title, body: old.replacingCharacters(in: place, with: given)) { $0.updated = entry.updated }
        return (new.title, new.rev)
    }

    /// The content of one of its files, as it was stored.
    func files(of id: String, revision: Int) throws -> (files: [String: Data], damaged: Int) {
        try load()
        guard let entry = entries[id], entry.rev == revision, !entry.archived else { throw ReadingProblem.refused(status: 409, reason: "revision_conflict") }
        var files = [String: Data](), damaged = 0
        for file in entry.files {
            if let data = try? Data(contentsOf: folder(id).appending(path: "files").appending(path: file.digest)), SparkTransport.fingerprint(data) == file.digest {
                files[file.name] = data
            } else { damaged += 1 }
        }
        return (files, damaged)
    }

    func data(of name: String, in id: String) throws -> Data? {
        try load()
        guard let file = entries[id]?.files.first(where: { $0.name == name }) else { return nil }
        do { return try Data(contentsOf: folder(id).appending(path: "files").appending(path: file.digest)) } catch CocoaError.fileReadNoSuchFile { return nil } catch { throw Problem.closed }
    }

    /// How often the page of an article was begun and never ended. A file that ends the app would otherwise end it at every start.
    /// It lies by itself, where it can be written while the phone is locked.
    private var begun: URL { root.appending(path: "reading.json") }
    private func counts() -> [String: Int] { (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: begun))) ?? [:] }
    private func keep(_ counts: [String: Int]) {
        try? JSONEncoder().encode(counts).write(to: begun, options: Self.workOptions)
    }

    /// Before its page is read. False when Spark was ended twice in the middle of that.
    func begin(_ id: String) -> Bool {
        var counts = counts()
        guard counts[id, default: 0] < 2 else { return false }
        counts[id, default: 0] += 1
        keep(counts)
        return true
    }

    /// The reading ended in some way, or nobody looks at Spark any more, and the system may end it for no fault of the page.
    func settle(_ id: String) {
        var counts = counts()
        if counts.removeValue(forKey: id) != nil { keep(counts) }
    }

    func tryAgain(_ id: String) throws {
        try load()
        guard var entry = entries[id], case .failed(let address, _) = entry.page else { return }
        entry.page = .waiting(address)
        try save(entry)
    }

    // MARK: Summaries

    /// What there is to work with.
    struct Material: Sendable {
        let title, source, category: String
        let video, audio, transcript: String?
        let seconds: Int
        /// The text without the facts above it and without an earlier summary.
        let text: String
        let writer: String?
        let hasWords, isSubscribed, isWaiting, isPaper: Bool

        var isEpisode: Bool { video != nil || audio != nil || ["播客", "会议"].contains(category) }
        /// Notes on an episode are not what was said. People say at least this much in a second.
        var isSpoken: Bool {
            guard isEpisode else { return false }
            let isChinese = EpisodePrompt.chineseShare(String(text.prefix(5000))) > 0.3
            return text.count >= max(isChinese ? 2000 : 6000, seconds * (isChinese ? 2 : 6))
        }
        /// Reports and briefs are summaries already.
        var isWorkable: Bool { isEpisode || !isWaiting && !["报告", "简报"].contains(category) && text.count >= 400 }
    }

    /// False for what is deleted or lies in the trash.
    func isKept(_ id: String) -> Bool { entries[id]?.archived == false }

    /// Whether a publisher wrote it, and not the person. An episode that came from another device has lost its subscription.
    func isPublished(_ id: String) throws -> Bool {
        try load()
        guard let entry = entries[id] else { return true }
        return entry.feed != nil || entry.audio != nil || entry.video != nil || ["播客", "会议"].contains(entry.category)
    }

    func feed(of id: String) throws -> UUID? {
        try load()
        return entries[id]?.feed
    }

    func material(_ id: String) throws -> Material? {
        try load()
        guard let entry = entries[id], !entry.archived else { return nil }
        return try material(of: entry)
    }

    private func material(of entry: Entry) throws -> Material {
        let isWaiting = if case .waiting = entry.page { true } else { false }
        var text = FollowUp.before(try parts(entry).rest)
        for mark in [Self.placeholder, Self.unread] where text.contains(mark) { text = text.replacing(mark, with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
        return Material(title: entry.title, source: entry.source, category: entry.category, video: entry.video ?? entry.link.flatMap(InboxItem.video),
                        audio: entry.audio, transcript: entry.transcript, seconds: entry.seconds ?? 0, text: text,
                        writer: entry.writer, hasWords: entry.hasWords == true, isSubscribed: entry.feed != nil, isWaiting: isWaiting, isPaper: entry.isPaper)
    }

    private static let headings = ["## 节目简介", "## 原文"]

    /// The facts above the text, the summary that was made before, and the text itself.
    /// A summary that the person changed is no longer found and stays as a part of the text.
    private func parts(_ entry: Entry) throws -> (head: String, made: String, rest: String) { Self.parts(of: try text(entry), in: folder(entry.id)) }

    static func parts(of body: String, in folder: URL) -> (head: String, made: String, rest: String) {
        var head = "", rest = body, found = ""
        // The second one is there when Spark was ended while it wrote.
        let made = ["made.md", "made-next.md"].lazy.compactMap { try? String(contentsOf: folder.appending(path: $0), encoding: .utf8) }.first { !$0.isEmpty && body.contains($0) }
        if let made, let range = body.range(of: made) {
            (head, found, rest) = (String(body[..<range.lowerBound]), made, String(body[range.upperBound...]))
        } else {
            for line in body.split(separator: "\n", omittingEmptySubsequences: false).prefix(40) {
                if line.hasPrefix("原网页：") {
                    (head, rest) = (String(body[..<line.endIndex]), String(body[line.endIndex...]))
                    break
                }
            }
        }
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        for heading in headings where rest.hasPrefix(heading + "\n") { rest = String(rest.dropFirst(heading.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return (head.trimmingCharacters(in: .whitespacesAndNewlines), found, rest)
    }

    /// Puts a summary between the facts and the text. A translation stands below its paragraph, as in the edited text of an episode.
    func finish(_ id: String, made: String, tldr: String, writer: String, translations: [String: String] = [:]) throws -> (title: String, rev: Int)? {
        try load()
        guard let entry = entries[id], !entry.archived else { return nil }
        let old = try parts(entry), made = made.trimmingCharacters(in: .whitespacesAndNewlines)
        var rest = old.rest
        if !translations.isEmpty {
            let paragraphs = SpeechScript.splitParagraphs(rest)
            rest = paragraphs.enumerated().map { place, paragraph in
                let block = translations[paragraph].map { SpeechScript.translationBlock(paragraph, $0) } ?? ""
                return block.isEmpty || place + 1 < paragraphs.count && paragraphs[place + 1] == block ? paragraph : paragraph + "\n\n" + block
            }.joined(separator: "\n\n")
        }
        if rest == Self.placeholder, entry.page == nil { rest = "" }
        let heading = Self.headings[entry.video ?? entry.audio ?? entry.link.flatMap(InboxItem.video) != nil ? 0 : 1]
        let body = [old.head, made, rest.isEmpty ? "" : heading + "\n\n" + rest].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let next = folder(id).appending(path: "made-next.md")
        do { try Data(made.utf8).write(to: next, options: Self.options) } catch { throw Problem.disk }
        let new = try replace(entry, title: entry.title, body: body) {
            $0.writer = writer
            if !tldr.isEmpty { $0.summary = String(tldr.prefix(160)) }
            // A summary does not make an article newer.
            $0.updated = entry.updated
        }
        if (try? Data(made.utf8).write(to: folder(id).appending(path: "made.md"), options: Self.options)) != nil { try? FileManager.default.removeItem(at: next) }
        return (new.title, new.rev)
    }

    enum Rewriting: Equatable { case written(title: String, rev: Int), gone, changedMeanwhile }

    /// Changes the text of an article below its facts and its summary.
    /// Neither a translation nor an answer makes an article newer. But the person worked on it, so it is synchronised and never replaced without a copy.
    func rewrite(_ id: String, _ old: String, to new: String) throws -> Rewriting {
        try load()
        guard let entry = entries[id], !entry.archived else { return .gone }
        let body = try text(entry)
        guard !old.isEmpty, let range = body.range(of: old, options: .backwards) else { return .changedMeanwhile }
        let changed = try replace(entry, title: entry.title, body: body.replacingCharacters(in: range, with: new)) { ($0.updated, $0.summary, $0.request) = (entry.updated, entry.summary, Self.worked(entry)) }
        return .written(title: changed.title, rev: changed.rev)
    }

    /// Puts translations below the paragraphs that they belong to, named by marker and words. What changed in the article meanwhile,
    /// such as a picture that arrived, stays. Nil when the article is gone.
    func translate(_ id: String, _ translations: [String: String]) throws -> (placed: Int, missing: Int, title: String, rev: Int)? {
        try load()
        guard let entry = entries[id], !entry.archived else { return nil }
        var body = try text(entry)
        let old = FollowUp.before(try parts(entry).rest)
        guard !old.isEmpty, let range = body.range(of: old, options: [.backwards, .literal]) else { return (0, 0, entry.title, entry.rev) }
        let pieces = ArticleTranslation.pieces(old), wanted = pieces.indices.filter { pieces[$0].wants }
        var placed = [Int: String]()
        for place in wanted { placed[place] = translations[pieces[place].marker + pieces[place].source] }
        guard !placed.isEmpty else { return (0, wanted.count, entry.title, entry.rev) }
        body.replaceSubrange(range, with: ArticleTranslation.joined(pieces, placed))
        let changed = try replace(entry, title: entry.title, body: body) { ($0.updated, $0.summary, $0.request) = (entry.updated, entry.summary, Self.worked(entry)) }
        return (placed.count, wanted.count - placed.count, changed.title, changed.rev)
    }

    /// The text below the facts and the summary. Nil while there is none.
    func rest(_ id: String) throws -> (text: String, rev: Int)? {
        try load()
        guard let entry = entries[id], !entry.archived else { return nil }
        let rest = try parts(entry).rest
        return rest.isEmpty || Self.gap(in: rest) != nil ? nil : (rest, entry.rev)
    }

    /// Changes the text below the summary, or what the lists show of an article. Nil when it is another one than `rev` by now.
    /// The person worked on it, so it is synchronised, but it does not become newer.
    func amend(_ id: String, over rev: Int, text: String? = nil, _ change: @Sendable (inout Entry) -> Void = { _ in }) throws -> Int? {
        try load()
        guard let entry = entries[id], entry.rev == rev, !entry.archived else { return nil }
        var body = try self.text(entry), facts = entry
        if let text {
            guard let old = try rest(id)?.text, let range = body.range(of: old, options: [.backwards, .literal]) else { return nil }
            body.replaceSubrange(range, with: text)
        }
        change(&facts)
        return try replace(entry, title: facts.title, body: body) {
            ($0.updated, $0.request) = (entry.updated, Self.worked(entry))
            // One that a model wrote says nothing of single words.
            if text == nil || entry.writer != nil { $0.summary = entry.summary }
            ($0.source, $0.author, $0.published) = (facts.source, facts.author, facts.published)
        }.rev
    }

    static func worked(_ entry: Entry) -> String { entry.request.isEmpty ? "model" : entry.request }

    /// Adds answers to the end of an article. Those made of the words of an account must not reach another one.
    func append(_ turns: [FollowUp.Turn], to id: String, accounts: Set<String>) throws -> (title: String, rev: Int)? {
        try load()
        guard let entry = entries[id], !entry.archived else { return nil }
        let changed = try replace(entry, title: entry.title, body: FollowUp.appending(try text(entry), turns)) {
            ($0.updated, $0.summary, $0.request) = (entry.updated, entry.summary, Self.worked(entry))
            $0.origin = Self.origin(accounts.union([entry.origin].compactMap { $0 }))
        }
        return (changed.title, changed.rev)
    }

    /// Work that goes on in the background writes on a locked phone.
    static var workOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        .atomic
        #endif
    }

    /// Keeps what was said in an episode, so that nothing has to be asked or heard again.
    func keep(_ words: Transcript, of id: String) throws -> (title: String, rev: Int)? {
        try load()
        guard let entry = entries[id] else { return nil }
        do { try JSONEncoder().encode(words).write(to: folder(id).appending(path: "words.json"), options: Self.workOptions) } catch { throw Problem.disk }
        return try note(words, for: entry)
    }

    private func note(_ words: Transcript, for old: Entry) throws -> (title: String, rev: Int) {
        var entry = old
        let isNamed = !words.title.isEmpty && (entry.link.map { DefaultTitle.standsFor($0, entry.title) } == true || SparkText.hasVisibleText(entry.title) == false)
        if isNamed { entry.title = String(words.title.prefix(300)) }
        if entry.feed == nil {
            // A video that the person collected is an episode from now on.
            if !words.show.isEmpty { entry.source = String(words.show.prefix(200)) }
            if entry.category == "剪藏", entry.link.flatMap(InboxItem.video) != nil { entry.category = "播客" }
        }
        if words.seconds > 0 { entry.seconds = words.seconds }
        entry.hasWords = true
        try save(entry)
        return (entry.title, entry.rev)
    }

    func words(of id: String) throws -> Transcript? {
        try load()
        guard let entry = entries[id], let data = try? Data(contentsOf: folder(id).appending(path: "words.json")),
              let words = try? JSONDecoder().decode(Transcript.self, from: data) else { return nil }
        // A locked phone kept the words, but could not note it.
        if entry.hasWords != true { _ = try note(words, for: entry) }
        return words
    }

    /// Where work lies that is not done: beside its article, or in a folder of its own for a report that is still being written.
    enum Desk: Sendable, Equatable {
        case article(String), report(String), questions(Discussion.Subject)
        /// The conversation that gets things done.
        case organizer
    }

    private func place(_ desk: Desk) -> URL {
        switch desk {
        case .article(let id): folder(id)
        case .report(let id): root.appending(path: "Reports").appending(path: id)
        case .questions(.article(let id)): root.appending(path: "Questions").appending(path: id)
        // No article has a name with a dot.
        case .questions(.library): root.appending(path: "Questions").appending(path: "all.library")
        case .organizer: root.appending(path: "Questions").appending(path: "all.organizer")
        // A tag may hold a slash, and its name may be too long for a file.
        case .questions(.tag(let tag)): root.appending(path: "Questions").appending(path: SparkTransport.fingerprint(Data(tag.utf8)) + ".tag")
        }
    }

    /// Keeps a step of work that goes on without the person. It stops when there is no room, because every step costs money.
    func store(_ answer: String, as question: String, for desk: Desk) throws {
        do { try keep(answer: answer, to: question, for: desk) } catch is Problem { throw ModelClient.Interrupted(reason: "没有存下进度，请检查剩余空间", isStorage: true) }
    }

    /// Answers of a model, by the question. Work that was interrupted goes on without paying twice.
    func answer(_ question: String, for desk: Desk) -> String? {
        try? String(contentsOf: place(desk).appending(path: "Answers").appending(path: question), encoding: .utf8)
    }

    func keep(answer: String, to question: String, for desk: Desk) throws {
        if case .article(let id) = desk, entries[id] == nil { throw Episodes.Gone() }
        let place = place(desk).appending(path: "Answers")
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try Data(answer.utf8).write(to: place.appending(path: question), options: Self.workOptions)
        } catch { throw Problem.disk }
    }

    func forget(answer question: String, for id: String) { try? FileManager.default.removeItem(at: folder(id).appending(path: "Answers").appending(path: question)) }

    func forget(_ question: String, for desk: Desk) { try? FileManager.default.removeItem(at: place(desk).appending(path: "Answers").appending(path: question)) }

    /// Reports that nobody waits for any more. At once, because the next one may begin right after.
    nonisolated func forgetReports(but wanted: Set<String>) {
        let reports = root.appending(path: "Reports")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: reports.path)) ?? [] where !wanted.contains(name) { try? FileManager.default.removeItem(at: reports.appending(path: name)) }
    }

    func forgetAnswers(for desk: Desk) {
        if case .article = desk { try? FileManager.default.removeItem(at: place(desk).appending(path: "Answers")) } else { try? FileManager.default.removeItem(at: place(desk)) }
    }

    /// Only for what already lies in the trash. False when it does not, such as after another device took it out.
    @discardableResult func delete(_ id: String) throws -> Bool {
        try load()
        guard let entry = entries[id] else { return true }
        guard entry.archived else { return false }
        do {
            try FileManager.default.createDirectory(at: grave(id).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(entry.title.utf8).write(to: grave(id), options: Self.options)
        } catch { throw Problem.disk }
        do { try FileManager.default.removeItem(at: folder(id)) } catch CocoaError.fileNoSuchFile {} catch { throw Problem.disk }
        entries[id] = nil
        forgetAnswers(for: .questions(.article(id)))
        changed?()
        return true
    }

    public func size() throws -> (count: Int, bytes: Int) {
        try load()
        let all = FileManager.default.enumerator(at: documents, includingPropertiesForKeys: [.fileSizeKey])
        var bytes = 0
        while let file = all?.nextObject() as? URL { bytes += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return (entries.values.filter { !$0.archived }.count, bytes)
    }

    // MARK: Going together with a service

    struct File: Sendable, Equatable {
        let name: String
        let data: Data
    }

    /// One article as the service has it.
    struct Brought: Sendable {
        let title, body, category, source: String
        let updated: Int?
        let link: String?
        let files: [File]
        let origin: String?
        var track: String? = nil, number: Int? = nil, seconds: Int? = nil, published: Int? = nil
    }

    struct Whole: Sendable {
        let title, body: String
        let files: [File]
        let digest, fileDigest: String
    }

    /// The same for the same attachments in any order.
    static func digest(of files: [(name: String, digest: String)]) -> String {
        SparkTransport.fingerprint(Data(files.map { $0.name + "\n" + $0.digest }.sorted().joined(separator: "\n").utf8))
    }

    /// Two texts with the same digest are the same article.
    static func digest(_ title: String, _ body: String) -> String { SparkTransport.fingerprint(Data((title + "\n" + body).utf8)) }

    /// The page that an article names as its origin. Only its beginning speaks of that.
    static func link(in body: String) -> String? {
        for line in body.split(whereSeparator: \.isNewline).prefix(20) {
            if let found = line.firstMatch(of: /^(?:- )?(?:原网页|原文链接|链接|url|source_url|link)[:：]\s*["'<]?(https?:\/\/[^\s"'<>]+)/.ignoresCase()) { return String(found.1) }
        }
        return nil
    }

    func tell(_ changed: (@Sendable () -> Void)?) { self.changed = changed }

    func all() throws -> [Entry] {
        try load()
        return entries.values.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    func entry(_ id: String) throws -> Entry? {
        try load()
        return entries[id]
    }

    func linked(_ link: String, except known: Set<String>, of origin: String) throws -> String? {
        try load()
        return entries.values.filter { $0.link == link && !$0.archived && !known.contains($0.id) && ($0.origin == nil || $0.origin == origin) }.map(\.id).min()
    }

    /// The Mac knows some dates without a time and sends the beginning of the day, where the subscription has the minute.
    static func isSameDay(_ one: Int, _ other: Int) -> Bool {
        [TimeZone.current, .gmt].contains { zone in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let dates = [one, other].map { Date(timeIntervalSince1970: Double($0)) }
            return dates.contains { calendar.startOfDay(for: $0) == $0 } && calendar.isDate(dates[0], inSameDayAs: dates[1])
        }
    }

    /// The one article of a subscription here that an article of the Mac is the same as. Nil when that is not certain.
    /// Some feeds give all their articles one link. A shared date alone is not sufficient.
    func twin(of new: MacShare.Article) throws -> Entry? {
        try load()
        guard let link = new.link, !link.isEmpty else { return nil }
        let same = entries.values.filter { $0.id != new.id && $0.link == link && !$0.archived }
        guard same.count == 1, let one = same.first, one.feed != nil, one.origin == nil else { return nil }
        guard !one.title.isEmpty, one.title == new.title else { return nil }
        if let own = one.published, let there = new.published {
            guard own == there || Self.isSameDay(own, there) else { return nil }
        } else {
            // An undated recurring digest can reuse both the headline and the link.
            guard !new.body.isEmpty, one.page == nil,
                  let body = try? String(contentsOf: folder(one.id).appending(path: Self.body(one.rev)), encoding: .utf8),
                  body == new.body else { return nil }
        }
        return one
    }

    /// The title of an article that the person deleted for good.
    func deleted(_ id: String) throws -> String? {
        try load()
        guard entries[id] == nil else { return nil }
        do { return try String(contentsOf: grave(id), encoding: .utf8) } catch CocoaError.fileReadNoSuchFile { return nil } catch { throw Problem.closed }
    }

    /// It lies here, but this Spark cannot read it.
    func isBroken(_ id: String) throws -> Bool {
        try load()
        return entries[id] == nil && Self.isName(id) && FileManager.default.fileExists(atPath: folder(id).path)
    }

    func whole(_ id: String) throws -> Whole? {
        try load()
        guard let entry = entries[id] else { return nil }
        func data(_ path: String) throws -> Data {
            do { return try Data(contentsOf: folder(id).appending(path: path)) } catch CocoaError.fileReadNoSuchFile { throw Problem.missing } catch { throw Problem.closed }
        }
        guard let body = String(data: try data(Self.body(entry.rev)), encoding: .utf8) else { throw Problem.missing }
        return Whole(title: entry.title, body: body, files: try entry.files.map { File(name: $0.name, data: try data("files/" + $0.digest)) },
                     digest: Self.digest(entry.title, body), fileDigest: Self.digest(of: entry.files.map { ($0.name, $0.digest) }))
    }

    // Catalog facts can arrive after the transcript. Never rewrite the body or advance its revision.
    func supplementEpisode(_ id: String, over rev: Int, origin: String, published: Int?, seconds: Int?) throws {
        guard var row = try entry(id), row.rev == rev, row.origin == origin, !row.archived else { return }
        let before = (row.published, row.seconds)
        if row.published == nil { row.published = published }
        if (row.seconds ?? 0) <= 0, let seconds, seconds > 0 { row.seconds = seconds }
        if before != (row.published, row.seconds) { try save(row) }
    }

    /// Takes in the text of the service. Nil when the article here is no longer the one it was compared with.
    /// With `copy`, the present text stays beside it under that title.
    func bring(_ new: Brought, as id: String, over rev: Int?, copy title: String? = nil, if wasArchived: Bool? = nil) throws -> Int? {
        try load()
        // It may also have gone into the trash meanwhile.
        guard entries[id]?.rev == rev, wasArchived == nil || entries[id]?.archived == wasArchived else { return nil }
        if let title { try copy(id, titled: title) }
        let files = new.files.map { Entry.File(name: $0.name, digest: SparkTransport.fingerprint($0.data), size: $0.data.count) }
        let category = Self.categories.contains(new.category) ? new.category : ""
        guard let old = entries[id] else {
            try create(Entry(id: id, title: new.title, rev: 1, created: Self.now, updated: new.updated ?? Self.now, category: category, source: new.source,
                             summary: Self.excerpt(new.body), files: files, link: new.link, published: new.published, seconds: new.seconds, origin: new.origin, track: new.track, number: new.number), body: new.body, files: new.files.map(\.data))
            return 1
        }
        let place = folder(id).appending(path: "files")
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            for (file, data) in zip(files, new.files.map(\.data)) where !old.files.contains(where: { $0.digest == file.digest }) {
                try data.write(to: place.appending(path: file.digest), options: Self.options)
            }
        } catch { throw Problem.disk }
        let entry = try replace(old, title: new.title, body: new.body) {
            ($0.files, $0.archived, $0.page, $0.updated) = (files, false, nil, new.updated ?? Self.now)
            if !new.category.isEmpty { $0.category = category }
            if !new.source.isEmpty { $0.source = new.source }
            if $0.link == nil { $0.link = new.link }
            if let published = new.published { $0.published = published }
            if let seconds = new.seconds, seconds > 0 { $0.seconds = seconds }
            if let track = new.track { ($0.track, $0.number) = (track, new.number) }
            else if let number = new.number { $0.number = number }
            // From now on it is a text of that account.
            $0.origin = new.origin
        }
        for file in old.files where !files.contains(where: { $0.digest == file.digest }) { try? FileManager.default.removeItem(at: place.appending(path: file.digest)) }
        return entry.rev
    }

    /// The digests of the title with the text, and of the files as the entry names them. Large files are not read for it.
    func digests(_ id: String) throws -> (content: String, files: String)? {
        try load()
        guard let entry = entries[id] else { return nil }
        return (Self.digest(entry.title, try text(entry)), Self.digest(of: entry.files.map { ($0.name, $0.digest) }))
    }

    /// The articles that a service has, or is being sent, by the records on this phone. They count also while the
    /// service cannot be reached or is disconnected. Nil when a record cannot be read.
    func heldByServices() -> (held: Set<String>, sending: Set<String>)? {
        let folder = root.appending(path: "Sync")
        guard FileManager.default.fileExists(atPath: folder.path) else { return ([], []) }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var held = Set<String>(), sending = Set<String>()
        for name in names where name.hasSuffix(".json") || name.hasSuffix(".sending") {
            guard let data = try? Data(contentsOf: folder.appending(path: name)),
                  let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            if name.hasSuffix(".sending") { sending.formUnion(all.keys) } else { held.formUnion((all["pairs"] as? [String: Any] ?? [:]).keys) }
        }
        return (held, sending)
    }

    /// The Mac has it now, so it goes to no service. False when it belongs to one already.
    func claim(_ id: String) throws -> Bool {
        guard var entry = try entry(id), entry.origin == nil || entry.origin == PhoneCopy.origin else { return false }
        entry.origin = PhoneCopy.origin
        try save(entry)
        return true
    }

    /// The sync text token includes the summary, but the document digest does not.
    /// Keep the body revision (and its reading anchors) untouched on a metadata-only update.
    func receiveSummary(_ new: MacShare.Article, over expected: Entry) throws -> Bool {
        try Task.checkCancellation()
        guard var entry = try entry(new.id), entry == expected, !entry.archived else { return false }
        // What kind of text it is, and its place in a meeting, can change while the text stays.
        if entry.origin == PhoneCopy.origin, (entry.category, entry.source, entry.track, entry.number, entry.role) != (new.category, new.source, new.track, new.number, new.role) {
            (entry.category, entry.source, entry.track, entry.number, entry.role) = (new.category, new.source, new.track, new.number, new.role)
            try save(entry)
        }
        guard entry.origin == PhoneCopy.origin, entry.writer == nil || entry.writer == "Spark 1.0",
              !new.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              entry.summary.short(160) != new.summary else { return true }
        entry.summary = new.summary.short(160)
        try save(entry)
        return true
    }

    /// Takes in an article of the person's own Mac. Its new files lie at `arrived` and are moved from there.
    /// Nil when the article here is no longer the one it was compared with.
    func receive(_ new: MacShare.Article, files arrived: [String: URL], over rev: Int?) throws -> Int? {
        try load()
        guard entries[new.id]?.rev == rev, entries[new.id]?.archived != true else { return nil }
        let files = new.files.map { Entry.File(name: $0.name, digest: $0.digest, size: $0.size) }
        func fill(_ place: URL) throws {
            for digest in Set(files.map(\.digest)) {
                let target = place.appending(path: digest)
                guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                guard let source = arrived[digest] else { throw Problem.missing }
                try FileManager.default.moveItem(at: source, to: target)
            }
        }
        // Taken now, because writing a new text makes a summary of its own first.
        let kept = entries[new.id]?.summary ?? ""
        func describe(_ entry: inout Entry) {
            (entry.files, entry.category, entry.source, entry.summary, entry.updated) = (files, new.category, new.source,
                // The Mac cuts it off after some words.
                !new.summary.isEmpty && kept.hasPrefix(new.summary) ? kept : new.summary, new.updated)
            (entry.link, entry.author, entry.published, entry.seconds) = (new.link, new.author, new.published, new.seconds)
            (entry.track, entry.number, entry.role, entry.writer) = (new.track, new.number, new.role, entry.writer ?? new.writer)
            (entry.origin, entry.page) = (PhoneCopy.origin, nil)
        }
        guard let old = entries[new.id] else {
            var entry = Entry(id: new.id, title: new.title, rev: 1, created: new.created, updated: new.updated)
            describe(&entry)
            try create(entry, body: new.body, fill: fill)
            return 1
        }
        let place = folder(new.id).appending(path: "files")
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try fill(place)
        } catch let problem as Problem { throw problem } catch { throw Problem.disk }
        let entry = try replace(old, title: new.title, body: new.body, describe)
        for file in old.files where !files.contains(where: { $0.digest == file.digest }) { try? FileManager.default.removeItem(at: place.appending(path: file.digest)) }
        return entry.rev
    }

    /// Keeps the text of this phone beside the one that takes its place. The name comes from the text, so the same one is kept once.
    private func copy(_ id: String, titled title: String) throws {
        guard let old = entries[id], let whole = try whole(id) else { return }
        var name = "copy-" + SparkTransport.fingerprint(Data([id, whole.digest, whole.fileDigest].joined(separator: "\n").utf8)).prefix(40)
        if let kept = entries[name], !kept.archived, kept.files == old.files, try text(kept) == whole.body { return }
        if FileManager.default.fileExists(atPath: folder(name).path) { name = UUID().uuidString.lowercased() }
        // Without the link, or it would count as the same page.
        try create(Entry(id: name, title: title, rev: 1, created: Self.now, updated: Self.now, category: old.category, source: old.source, summary: old.summary,
                         files: old.files, origin: old.origin), body: whole.body, files: whole.files.map(\.data))
    }

    /// Follows the service into the trash. What was written here since `digest` stays outside, under that title.
    func bury(_ id: String, since digest: String, copy title: String) throws {
        guard let entry = try entry(id), !entry.archived else { return }
        if try whole(id)?.digest != digest { try copy(id, titled: title) }
        try setArchived(id, true)
    }

    func setArchived(_ id: String, _ archived: Bool) throws {
        guard var entry = try entry(id), entry.archived != archived else { return }
        entry.archived = archived
        try save(entry)
    }

    // MARK: Answering like a service

    /// `there` is what a connected service adds to the lists. Nothing of it is written anywhere.
    nonisolated func send(there: @escaping There = { nil }, _ states: @escaping States) -> SparkTransport.Send {
        { request, _, _ in
            if let operation = request.url?.lastPathComponent, PhoneResearch.isOperation(operation) {
                let answer = await self.studies.answer(operation, request.httpBody)
                return (answer.data, Self.reply(to: request, answer.status))
            }
            let (now, there) = await MainActor.run { (states(), there()) }
            if var search = try await self.search(request, now, there) {
                // Outside, because it may read every text. An article opens meanwhile.
                for _ in 0..<3 {
                    do { return (try await search.answer(), Self.reply(to: request, 200)) }
                    catch let old as LibrarySearch.Moved {
                        search = try await self.search(request, now, there) ?? search
                        // It did not move. Its text is lost, and must not hide the others.
                        if search.candidates.contains(where: { $0.entry.id == old.id && $0.entry.rev == old.rev }) { search.skipsMissing = true }
                    }
                }
                search.skipsMissing = true
                return (try await search.answer(), Self.reply(to: request, 200))
            }
            return try await self.answer(request, now, there)
        }
    }

    private nonisolated static func reply(to request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    private static func input(_ request: URLRequest) -> [String: Any] {
        (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    /// Nil for everything but a list with words to look for.
    private func search(_ request: URLRequest, _ own: [String: State], _ there: Guests.Snapshot?) throws -> LibrarySearch? {
        guard request.url?.lastPathComponent == "shelf" else { return nil }
        var input = Self.input(request)
        let words = SearchWords(input["query"] as? String ?? "")
        guard !words.text.isEmpty else { return nil }
        // The best results come first, whatever the list was sorted by. Otherwise the newest could be cut off.
        input["order"] = nil
        try load()
        let (lists, states) = lists(own, there)
        // The service looked through its own texts.
        let also = Set((input["also"] as? [String] ?? []).compactMap { lists.names[$0] })
        return LibrarySearch(words: words, candidates: chosen(input, lists, states).map {
            .init(entry: $0, state: states[$0.id] ?? State(), folder: lists.isAway($0.id) ? nil : folder($0.id), row: lists.rows[$0.id], isFoundThere: also.contains($0.id))
        })
    }

    private struct Refused: Error {
        let status: Int
        let reason: String
    }

    private func answer(_ request: URLRequest, _ states: [String: State], _ there: Guests.Snapshot?) throws -> (Data, HTTPURLResponse) {
        try load()
        let input = Self.input(request)
        func reply(_ status: Int, _ value: Any) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes), Self.reply(to: request, status))
        }
        do {
            return try reply(200, value(request.url?.lastPathComponent ?? "", input, states, there))
        } catch let refused as Refused {
            return try reply(refused.status, ["error": refused.reason])
        }
    }

    private func value(_ operation: String, _ input: [String: Any], _ states: [String: State], _ there: Guests.Snapshot?) throws -> Any {
        switch operation {
        case "shelf":
            let (lists, states) = lists(states, there)
            return shelf(input, lists, states)
        case "shelf_facets":
            let (lists, states) = lists(states, there)
            return facets(lists, states)
        case "brief": return brief(input["today"] as? Int ?? 0, states)
        case "reader":
            let entry = try named(input["id"], present: true)
            guard input["kind"] as? String == ResourceKind.doc.rawValue else { throw Refused(status: 404, reason: "not_found") }
            // The text does not always show it, such as in a paper that came from the Mac.
            let papers = entry.category == Paper.category ? entry.files.map(\.name).filter { $0.lowercased().hasSuffix(".pdf") } : []
            let facts: [String: Any?] = ["author": entry.author, "published": entry.published, "seconds": entry.seconds, "paper": papers.count == 1 ? papers[0] : nil]
            return ["kind": "doc", "id": entry.id, "title": entry.title, "rev": entry.rev, "updated": entry.updated, "body": try text(entry), "summary": "",
                    "section": "body", "paragraph": 0, "marks": [Any](), "version": 0, "owner": Self.member, "shared": false]
                .merging(facts.compactMapValues { $0 }) { $1 }
        case "read":
            let entry = try named(input["id"])
            var files = [[String: Any]]()
            for file in entry.files {
                // A file that is missing is reported by its digest, not hidden.
                let data = (try? Data(contentsOf: folder(entry.id).appending(path: "files").appending(path: file.digest))) ?? Data()
                files.append(["name": file.name, "data": data.base64EncodedString(), "sha256": file.digest])
            }
            return Self.stored(entry).merging(["body": try text(entry), "attachments": files]) { $1 }
        case "pull": return ["items": entries.values.filter(\.archived).sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }.map(Self.stored)]
        case "versions":
            let ids = input["ids"] as? [String] ?? []
            return Dictionary(ids.compactMap { id -> (String, Int)? in entries[id].flatMap { $0.archived ? nil : (id, $0.rev) } }) { $1 }
        case "put": return try put(input)
        case "archive", "restore":
            var entry = try named(input["id"])
            guard input["rev"] as? Int == entry.rev else { throw Refused(status: 409, reason: "revision_conflict") }
            entry.archived = operation == "archive"
            try save(entry)
            return ["id": entry.id, "rev": entry.rev] as [String: Any]
        default: throw Refused(status: 404, reason: "not_found")
        }
    }

    private func named(_ id: Any?, present: Bool = false) throws -> Entry {
        guard let id = id as? String, let entry = entries[id], !present || !entry.archived else { throw Refused(status: 404, reason: "not_found") }
        return entry
    }

    private static func stored(_ entry: Entry) -> [String: Any] {
        ["id": entry.id, "title": entry.title, "rev": entry.rev, "archived": entry.archived, "owner": member, "shared": false]
    }

    private func put(_ input: [String: Any]) throws -> [String: Any] {
        guard let id = input["id"] as? String, Self.isName(id), let base = input["base"] as? Int, let request = input["request"] as? String,
              let title = input["title"] as? String, SparkText.hasVisibleText(title), let body = input["body"] as? String,
              input["category"].map({ Self.categories.contains($0 as? String ?? "?") || $0 as? String == "" }) ?? true
        else { throw Refused(status: 400, reason: "invalid_request") }
        let known = entries[id]
        // The same request again, after an answer that was not heard.
        if let known, known.request == request { return ["id": id, "rev": known.rev] }
        guard base == known?.rev ?? 0, known?.archived != true else { throw Refused(status: 409, reason: "revision_conflict") }
        if let known {
            // A rename advances the sync revision, not the article's position in the shelf.
            let sameBody = try SparkText.normalizeLineEndings(text(known)).utf8.elementsEqual(SparkText.normalizeLineEndings(body).utf8)
            let new = try replace(known, title: title, body: body) {
                $0.request = request
                if sameBody { ($0.updated, $0.summary) = (known.updated, known.summary) }
            }
            return ["id": id, "rev": new.rev]
        }
        var files = [Entry.File](), contents = [Data]()
        for file in input["attachments"] as? [[String: Any]] ?? [] {
            guard let name = file["name"] as? String, let data = (file["data"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let digest = file["sha256"] as? String, SparkTransport.fingerprint(data) == digest
            else { throw Refused(status: 400, reason: "invalid_request") }
            files.append(.init(name: name, digest: digest, size: data.count))
            contents.append(data)
        }
        try create(Entry(id: id, title: title, rev: 1, created: Self.now, updated: Self.now, category: input["category"] as? String ?? "",
                         source: input["source"] as? String ?? "", summary: Self.excerpt(body), files: files, request: request,
                         // A copy is still the text of the account that it came from.
                         origin: (input["of"] as? String).flatMap { entries[$0]?.origin }), body: body, files: contents)
        return ["id": id, "rev": 1]
    }

    // MARK: Lists

    /// `there` is the row of the service, when that is the one to open.
    static func row(_ entry: Entry, _ state: State?, as there: ShelfItem? = nil) -> [String: Any] {
        let state = state ?? State()
        let choices: [String: Any] = ["read": state.read, "starred": state.starred, "later": state.later, "notes": state.notes]
        if let there {
            let facts: [String: Any?] = ["owner": there.owner, "shared": there.shared, "category": there.category, "source": there.source, "summary": there.summary,
                                         "author": there.author, "published": there.published, "link": there.link, "away": there.away?.rawValue, "size": there.size,
                                         "track": there.track, "number": there.number, "seconds": there.seconds, "overview": there.overview]
            return ["kind": there.kind.rawValue, "id": there.id, "title": there.title, "rev": there.rev, "updated": there.updated]
                .merging(facts.compactMapValues { $0 }) { $1 }.merging(choices) { $1 }
        }
        // Seen in the list, or an empty article would only be found days later.
        let summary = switch entry.page {
        case .failed(_, let reason): "没有取到正文：" + reason
        case .waiting: "正文还没有取到"
        case nil: entry.summary
        }
        let facts: [String: Any?] = ["author": entry.author, "published": entry.published, "link": entry.link,
                                     "track": entry.track, "number": entry.number, "seconds": entry.seconds]
        // A page about a programme or a meeting says so, as the row of a service does: 「今天」 leaves it out.
        let isAbout = entry.role == MeetingRole.overview.rawValue || entry.role == MeetingRole.theme.rawValue && entry.category == "播客"
        return ["kind": "doc", "id": entry.id, "title": entry.title, "rev": entry.rev, "updated": entry.updated, "owner": member, "shared": false,
                "category": entry.category, "source": entry.source, "summary": summary].merging(isAbout ? ["overview": true] : [:]) { $1 }.merging(choices) { $1 }.merging(facts.compactMapValues { $0 }) { $1 }
    }

    var present: [Entry] { alone.present(by: .newest) }

    /// What decides the place of an article in a list. It also names the last row of a page, which may be gone when the next one is asked for.
    struct Rank {
        let id: String
        var moment = 0
        var name = ""
        /// Counts only where the unread ones come first.
        var isRead = false

        init(_ entry: Entry, by order: ShelfOrder) {
            id = entry.id
            switch order {
            case .newest, .oldest, .unread: moment = entry.updated
            case .published: moment = entry.published ?? entry.updated
            case .name: name = entry.title
            }
        }

        init?(cursor: String, by order: ShelfOrder) {
            // A title may have spaces, an identifier has none.
            guard let space = cursor.lastIndex(of: " ") else { return nil }
            id = String(cursor[cursor.index(after: space)...])
            let value = String(cursor[..<space])
            if order == .name { name = value } else {
                guard let number = Int(value) else { return nil }
                (moment, isRead) = (abs(number), order == .unread && value.hasPrefix("-"))
            }
        }

        func cursor(by order: ShelfOrder) -> String { (order == .name ? name : (isRead ? "-" : "") + String(moment)) + " " + id }

        func goesBefore(_ other: Rank, by order: ShelfOrder) -> Bool {
            if order == .unread, isRead != other.isRead { return !isRead }
            switch order {
            case .oldest: return moment != other.moment ? moment < other.moment : id < other.id
            case .newest, .published, .unread: return moment != other.moment ? moment > other.moment : id < other.id
            case .name:
                // By the sounds of the characters, as in Spark 1.0.
                let result = name.compare(other.name, options: [.caseInsensitive, .numeric], locale: Self.chinese)
                return result == .orderedSame ? id < other.id : result == .orderedAscending
            }
        }

        private static let chinese = Locale(identifier: "zh_Hans")
    }

    /// What the filters leave, in the order that was asked for.
    private func chosen(_ input: [String: Any], _ lists: Joined, _ states: [String: State]) -> [Entry] {
        let today = input["today"] as? Int ?? 0, order = ShelfOrder(rawValue: input["order"] as? String ?? "") ?? .newest
        let category = input["category"] as? String ?? "", source = input["source"] as? String ?? "", list = input["list"] as? String ?? ""
        let fold = (input["fold"] as? String).map { FoldRule(filter: $0)?.place.matcher() ?? { _ in false } }
        guard input["owned"] as? String != "others" else { return [] }
        let rows = lists.present(by: order).filter { entry in
            guard entry.updated >= today, category.isEmpty || entry.category == (category == ShelfFilter.uncategorized ? "" : category),
                  source.isEmpty || entry.source == source, fold?(.init(entry)) != false else { return false }
            let state = states[entry.id] ?? State()
            return switch list {
            case "starred": state.starred
            case "later": state.later
            case "unread": !state.read && !isNoNews(entry, away: lists.isAway(entry.id))
            case "notes": state.notes > 0
            case "shared": lists.shared.contains(entry.id)
            case "cloud": lists.own(entry.id) != nil
            default: true
            }
        }
        return order == .unread ? rows.filter { states[$0.id]?.read != true } + rows.filter { states[$0.id]?.read == true } : rows
    }

    /// Build the shelf from one authorized snapshot, without sorting the entire
    /// library again for each cursor. Decode the same wire rows in bounded chunks.
    func timelineRows(_ filter: ShelfFilter, order: ShelfOrder, states own: [String: State],
                      there: Guests.Snapshot?, hideOverviews: Bool) throws -> [ShelfItem] {
        try load()
        let (joined, states) = lists(own, there)
        let input = ["category": filter.category, "source": filter.source, "list": filter.list.rawValue,
                     "owned": filter.owned.rawValue, "fold": filter.fold, "order": order.rawValue]
        let entries = chosen(input.filter { !$0.value.isEmpty }, joined, states)
        var result = [ShelfItem]()
        result.reserveCapacity(entries.count)
        let decoder = JSONDecoder()
        for start in stride(from: 0, to: entries.count, by: 256) {
            try Task.checkCancellation()
            let chunk = entries[start..<min(start + 256, entries.count)]
            let data = try JSONSerialization.data(withJSONObject: chunk.map { joined.row($0, states[$0.id]) })
            let rows = try decoder.decode([ShelfItem].self, from: data)
            result += hideOverviews ? excludingMediaOverviews(rows) : rows
        }
        return result
    }

    private func shelf(_ input: [String: Any], _ lists: Joined, _ states: [String: State]) -> [String: Any] {
        let order = ShelfOrder(rawValue: input["order"] as? String ?? "") ?? .newest
        func rank(_ entry: Entry) -> Rank {
            var rank = Rank(entry, by: order)
            rank.isRead = order == .unread && states[entry.id]?.read == true
            return rank
        }
        var rows = chosen(input, lists, states)[...]
        if let last = (input["after"] as? String).flatMap({ Rank(cursor: $0, by: order) }) {
            func isPast(_ entry: Entry) -> Bool { last.goesBefore(rank(entry), by: order) }
            // A row may have been read since the page before, and then it stands in the other part.
            rows = order == .unread ? rows.filter(isPast)[...] : rows.drop { !isPast($0) }
        }
        var page: [String: Any] = ["items": rows.prefix(100).map { lists.row($0, states[$0.id]) }]
        if rows.count > 100 { page["next"] = rank(rows[rows.startIndex + 99]).cursor(by: order) }
        return page
    }

    struct SourceCounts: Equatable, Sendable {
        var byName = [String: Tally]()
        var byFeed = [UUID: Tally]()
        var articleFeeds = [String: UUID]()
    }

    /// Folder labels can coincide. Subscription statistics require an actual local feed.
    func sourceCounts(_ own: [String: State], there: Guests.Snapshot? = nil) throws -> SourceCounts {
        try load()
        let (lists, states) = lists(own, there)
        return lists.present(by: .newest).reduce(into: SourceCounts()) { result, entry in
            func adding(_ previous: Tally?) -> Tally {
                var tally = previous ?? Tally(latest: entry.updated)
                tally.count += 1
                if states[entry.id]?.read != true, !isNoNews(entry, away: lists.isAway(entry.id)) { tally.unread += 1 }
                return tally
            }
            result.byName[entry.source] = adding(result.byName[entry.source])
            if let feed = entry.feed, entry.origin == nil, entry.singleEpisode != true {
                result.articleFeeds[entry.id] = feed
                result.byFeed[feed] = adding(result.byFeed[feed])
            }
        }
    }

    func tallies(_ own: [String: State], there: Guests.Snapshot? = nil) throws -> [String: Tally] {
        try sourceCounts(own, there: there).byName
    }

    /// The same for groups of articles that stand as one row, by the names of their rules.
    func tallies(_ rules: [FoldRule], _ own: [String: State], there: Guests.Snapshot? = nil) throws -> [String: Tally] {
        try load()
        let (lists, states) = lists(own, there), all = rules.map { ($0.id, $0.place.matcher()) }
        guard !all.isEmpty else { return [:] }
        return lists.present(by: .newest).reduce(into: [:]) { result, entry in
            let subject = Where.Subject(entry)
            // An article stands in the first group that it fits.
            guard let name = all.first(where: { $0.1(subject) })?.0 else { return }
            var tally = result[name] ?? Tally(latest: entry.updated)
            tally.count += 1
            if states[entry.id]?.read != true, !isNoNews(entry, away: lists.isAway(entry.id)) { tally.unread += 1 }
            result[name] = tally
        }
    }

    public struct Tally: Sendable, Equatable {
        public internal(set) var count = 0, unread = 0
        /// When the newest one came.
        public let latest: Int
    }

    /// The articles of these sources that were not read yet, the newest first.
    func unread(of sources: Set<String>, _ states: [String: State]) throws -> [String] {
        try load()
        return present.filter { sources.contains($0.source) && states[$0.id]?.read != true && !isNoNews($0, away: false) }.map(\.id)
    }

    private func facets(_ lists: Joined, _ states: [String: State]) -> [String: Any] {
        let all = lists.present(by: .newest)
        let quiet = Set(all.filter { isNoNews($0, away: lists.isAway($0.id)) }.map(\.id))
        func isUnread(_ id: String) -> Bool { states[id]?.read != true && !quiet.contains(id) }
        func counts(_ name: (Entry) -> String) -> [String: (all: Int, unread: Int)] {
            all.reduce(into: [:]) { result, entry in
                let old = result[name(entry)] ?? (0, 0)
                result[name(entry)] = (old.all + 1, old.unread + (isUnread(entry.id) ? 1 : 0))
            }
        }
        func row(_ name: String, _ count: (all: Int, unread: Int)) -> [String: Any] { ["name": name, "count": count.all, "unread": count.unread] }
        let categories = counts(\.category), sources = counts(\.source).filter { !$0.key.isEmpty }
        func count(_ matches: (State) -> Bool) -> Int { all.count { matches(states[$0.id] ?? State()) } }
        return ["total": all.count, "mine": all.count,
                // Services know fewer categories than others may have used.
                "categories": (Self.categories + categories.keys.filter { !Self.categories.contains($0) && !$0.isEmpty }.sorted() + [""]).compactMap { name in categories[name].map { row(name, $0) } },
                "sources": sources.sorted { ($1.value.all, $0.key) < ($0.value.all, $1.key) }.prefix(200).map { row($0.key, $0.value) },
                "lists": ["starred": count(\.starred), "later": count(\.later), "unread": all.count { isUnread($0.id) }, "notes": count { $0.notes > 0 }, "shared": lists.shared.count]]
    }

    /// Three that were not read yet. The sources take turns, as on the service.
    private func brief(_ today: Int, _ states: [String: State]) -> [String: Any] {
        let new = present.filter { $0.updated >= today }, rest = new.filter { !["简报", "报告"].contains($0.category) && !isNoNews($0, away: false) }
        let unread = rest.filter { states[$0.id]?.read != true }
        var groups = [String](), byGroup = [String: [Entry]]()
        for entry in unread {
            let group = entry.category + "\n" + entry.source
            if byGroup[group] == nil { groups.append(group) }
            byGroup[group, default: []].append(entry)
        }
        var chosen = [Entry]()
        for turn in 0..<3 { for group in groups where chosen.count < 3 && byGroup[group]!.count > turn { chosen.append(byGroup[group]![turn]) } }
        var value: [String: Any] = ["today": today, "total": rest.count, "unread": unread.count, "items": chosen.map { Self.row($0, states[$0.id]) }]
        if let edition = new.first(where: { $0.category == "简报" }) { value["edition"] = Self.row(edition, states[edition.id]) }
        return value
    }
}
