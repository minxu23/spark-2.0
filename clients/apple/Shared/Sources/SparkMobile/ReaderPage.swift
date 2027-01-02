import Foundation
import Observation
import SparkCore

/// One open article or episode draft.
@MainActor @Observable public final class ReaderPage: Identifiable, Hashable {
    public nonisolated static func == (one: ReaderPage, other: ReaderPage) -> Bool { one === other }
    public nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    public enum Pictures: Equatable { case none, loading, failed, ready }

    public let item: ShelfItem
    public internal(set) var document: ReaderDocument?
    public private(set) var loading = false
    public private(set) var problem: String?
    /// The draft in which the person reads. Nothing observes it, because it changes while the page scrolls from the summary into the text.
    @ObservationIgnored public private(set) var section = ReadingSection.body
    public private(set) var blocks = [ReadingSection: [ArticleBlock]]() { didSet { readingEnds = nil; (bilinguals, showing) = (blocks.compactMapValues { Bilingual($0) }, [:]) } }
    private var bilinguals = [ReadingSection: Bilingual]()
    /// Where translations stand below their paragraphs.
    public var bilingual: Bilingual? { bilinguals[section] }
    public func shows(_ block: Int, in language: Bilingual.Language) -> Bool { bilingual?.shows(block, in: language) ?? true }
    /// Read together with the blocks. A long text has too many headings to read them again on every update of a view.
    private var outlines = [ReadingSection: [Heading]]()
    /// The summary that stands folded in front of the text.
    public private(set) var summary: ArticleSummary? { didSet { showing = [:] } }
    /// Blocks of the text that the page leaves out, because it says the same elsewhere.
    private var said = Set<Int>() { didSet { showing = [:] } }
    /// Blocks about the article that the page shows behind the text, in their order.
    private var behind = [Int]() { didSet { showing = [:] } }
    /// What `shown` found. The page asks for it several times in every update.
    @ObservationIgnored private var showing = [Showing: [ArticleBlock]]()
    private struct Showing: Hashable { let asSummary: Bool, language: Bilingual.Language }
    /// The PDF that this text was taken from.
    public private(set) var paper: String?
    public private(set) var pictures = Pictures.none
    /// The picture that the person has just taken out, while that can be undone.
    public internal(set) var removedPicture: RemovedPicture?
    public internal(set) var pictureProblem: String?
    /// The person asks for them, or the text shows them.
    public internal(set) var files = [String: Data]()

    @ObservationIgnored public internal(set) weak var connection: Connection?
    /// The first visible block of each draft.
    @ObservationIgnored var places = [ReadingSection: Int]()
    @ObservationIgnored var paragraphs = [ReadingSection: [String]]()
    /// Counts the jumps that the screen has to follow, as opposed to its own scrolling.
    public private(set) var jumps = 0
    /// Somebody asked for the passage at the place of the page. It is not where another device stopped, and the screen has not shown it yet.
    public var isAsked = false
    /// Where the highlights of this phone stand in the text. One that is missing here was not found again.
    public internal(set) var spots = [UUID: Spot]()
    /// Highlights whose words stand somewhere else since an edit. The person confirms the new place.
    public internal(set) var moved = Set<UUID>()
    /// Highlights that cannot be named in the Markdown, or that the service did not take.
    public internal(set) var stuck = Set<UUID>()
    /// New places that the person confirmed and the service does not know yet.
    @ObservationIgnored var confirming = Set<UUID>()
    /// The reading state that the service has now. Saving a place does not touch `document`,
    /// because an update of the page would stop a text that moves under a finger.
    @ObservationIgnored var saved: ReaderDocument?
    @ObservationIgnored var reporting: Task<Void, Never>?
    @ObservationIgnored var isReporting = false
    /// Notes on former texts of this article that wait for a decision.
    public internal(set) var earlier: EarlierNotes?
    /// What this report quotes. Nil for everything else.
    public internal(set) var origin: ReportOrigin?
    /// Why a paragraph note was not saved.
    public internal(set) var markProblem: String?
    public internal(set) var savingMark = false
    /// The digest of the text, without its title.
    @ObservationIgnored private(set) var digest = ""
    /// Nil until the service said it. What others wrote stands in a report too.
    @ObservationIgnored var isReport: Bool?
    /// Counts how often the text had to leave the screen.
    @ObservationIgnored private var hidings = 0
    /// Highlights as they were when the person began to write.
    @ObservationIgnored private var writing = [UUID: Highlight]()
    /// Why the last reading did not work.
    @ObservationIgnored var failure: ReadingProblem?
    /// When this text was kept, while the service cannot be reached.
    public private(set) var offlineSince: Date?
    /// Whether a screen shows this page.
    public var isOpen: Bool { openings > 0 }
    /// The windows that show it.
    @ObservationIgnored private var openings = 0
    /// The cursor stands in one of its notes.
    public var isWriting: Bool { !editors.isEmpty }
    @ObservationIgnored private var editors = Set<UUID>()

    public func setWriting(_ isWriting: Bool, in editor: UUID) {
        if isWriting { editors.insert(editor) } else if editors.remove(editor) != nil, editors.isEmpty {
            connection?.sync.wrote(item.key)
            connection?.session?.librarySync?.wrote(item)
        }
    }
    public func show(_ on: Bool) { openings = max(0, openings + (on ? 1 : -1)) }

    init(item: ShelfItem, connection: Connection) {
        (self.item, isGlance) = (item, false)
        self.connection = connection
    }

    /// What was just read from the web. It is kept nowhere, so nothing can be marked in it.
    public let isGlance: Bool

    /// With `files` everything that the text names is there already, and nothing more is asked for.
    init(glance page: Clipper.Page, of item: ShelfItem, files: [String: Data]? = nil) {
        (self.item, isGlance) = (item, true)
        if let files { (self.files, pictures) = (files, .ready) }
        blocks = [.body: ArticleBlock.parse(page.text, title: page.title)]
        // A new value in an initializer tells nobody.
        bilinguals = blocks.compactMapValues { Bilingual($0) }
    }

    /// The drafts that have text, in reading order.
    public var sections: [ReadingSection] {
        [.summary, .body].filter { !(blocks[$0]?.isEmpty ?? true) }
    }

    public var current: [ArticleBlock] { blocks[section] ?? [] }

    /// The draft that is read as the text. The summary in front of it is no draft of its own on the screen.
    public var text: ReadingSection { blocks[.body]?.isEmpty == false ? .body : .summary }

    /// Whether this block belongs to the summary in front.
    public func isSummary(_ id: Int, in section: ReadingSection) -> Bool {
        guard let summary, summary.section == section else { return false }
        // Every line of a summary of its own belongs to it, also those that the page leaves out.
        return section != text || blocks[section].flatMap { all in all.firstIndex { $0.id == id } }.map(summary.places.contains) == true
    }

    /// What stands on the screen as the summary, or as the text below it.
    public func shown(asSummary: Bool, in language: Bilingual.Language) -> [ArticleBlock] {
        let section = asSummary ? summary?.section ?? text : text, all = blocks[section] ?? [], both = bilinguals[section]
        guard summary != nil || !asSummary else { return [] }
        let places = summary?.section == section ? summary?.places : nil, said = said, key = Showing(asSummary: asSummary, language: language)
        let origin = asSummary ? [] : originLines?.hidden ?? []
        if let known = showing[key] { return origin.isEmpty ? known : known.filter { !origin.contains($0.id) } }
        let found = all.enumerated().filter { place, block in
            (asSummary ? places?.contains(place) == true : places?.contains(place) != true && !(section == .body && said.contains(place))) && both?.shows(block.id, in: language) != false
        }.map(\.element)
        let ordered = section == .body && !asSummary && !behind.isEmpty
            ? found.filter { !behind.contains($0.id) } + behind.compactMap { id in found.first { $0.id == id } } : found
        showing[key] = ordered
        return origin.isEmpty ? ordered : ordered.filter { !origin.contains($0.id) }
    }

    /// The list at the start of the text that the line below the title says instead. An episode keeps its text.
    public var originLines: OriginLines? {
        // A page that was only just read has no line below a title, and would lose what its list says.
        guard item.kind != .job, document != nil, !["播客", "简报"].contains(item.category ?? "") else { return nil }
        let marked = Set(record.highlights.compactMap { highlight in highlight.section == text ? spots[highlight.id]?.path.first : nil })
        return OriginLines(blocks[text] ?? [], kept: marked)
    }

    /// The one line below the title: what it is, where it comes from, and when it came out and was saved.
    public var line: [String] {
        guard let origin = originLines, let document else { return facts }
        let written = Self.written(document), kind = item.category.flatMap { $0.isEmpty ? nil : $0 } ?? "文章"
        var seen = Set<String>()
        return [kind, origin.source ?? item.source ?? "", written.author ?? "", origin.published ?? written.published.map { Self.day($0) + "发布" } ?? "", origin.collected ?? "", written.seconds.map(ArticleFacts.duration) ?? ""]
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public func bilingual(in section: ReadingSection) -> Bilingual? { bilinguals[section] }

    /// The headings of the text that this choice shows, in its words. Those of the summary are left out.
    public func chapters(in language: Bilingual.Language) -> [Heading] {
        let section = text, both = bilinguals[section], blocks = Dictionary(shown(asSummary: false, in: .both).map { ($0.id, $0) }) { first, _ in first }
        return (outlines[section] ?? []).compactMap { heading in
            guard blocks[heading.id] != nil else { return nil }
            guard let both, !both.shows(heading.id, in: language) else { return heading }
            let id = both.visible(heading.id, in: language)
            guard let block = blocks[id], let words = both.body(of: block)?.lazy.compactMap({ inner -> String? in
                switch inner.kind { case .heading(_, let text), .paragraph(let text): text; default: nil }
            }).first else { return nil }
            return Heading(id: id, level: heading.level, title: ArticleText.plain(words))
        }
    }

    /// A place on the screen, by its draft and its block.
    public struct Stand: Equatable, Sendable {
        public let section: ReadingSection
        public let block: Int
        public init(_ section: ReadingSection, _ block: Int) { (self.section, self.block) = (section, block) }
    }

    /// Where somebody asked to go. The screen takes it once.
    @ObservationIgnored private var goal: Stand?
    public func takeGoal() -> Stand? { defer { goal = nil }; return goal }

    /// Where the person stopped. Nil at the beginning, above the title. Other devices say the same with the first block of a summary.
    public var stand: Stand? { place.flatMap { $0 > 0 && current.indices.contains($0) ? Stand(section, current[$0].id) : nil } }

    /// The screen shows this block at its top. Nil stands for what is above the text.
    public func stands(at spot: Stand?) {
        let next = spot?.section ?? text, isOther = next != section
        if isOther { section = next }
        let place = spot.flatMap { spot in current.firstIndex { $0.id == spot.block } } ?? 0
        if isOther, places[section] == place { keepPlace() } else { self.place = place }
    }

    public var place: Int? {
        get { places[section] }
        set {
            guard let newValue, newValue != places[section] else { return }
            places[section] = newValue
            keepPlace()
        }
    }

    var store: ReadingStore? { connection.flatMap { $0.ended ? nil : $0.store } }

    /// The service hears of it once the text rests.
    @ObservationIgnored private var readingEnds: [Double]?

    private func progressEnds() -> [Double] {
        if let readingEnds { return readingEnds }
        func words(_ block: ArticleBlock) -> String {
            switch block.kind {
            case .heading(_, let s), .paragraph(let s), .item(let s, _, _), .footnote(_, let s): ArticleText.plain(s)
            case .code(let s), .formula(let s): s
            case .quote(let inner): inner.map(words).joined(separator: "\n")
            case .table(let header, let rows): (header + rows.flatMap { $0 }).map(ArticleText.plain).joined()
            case .rule, .image: ""
            }
        }
        // reader.js indexPositions counts each original once, in UTF-16 units.
        var total = 0
        let ends = (blocks[text] ?? []).map { block in
            if bilinguals[text]?.shows(block.id, in: .original) != false {
                total += max(24, words(block).trimmingCharacters(in: .whitespacesAndNewlines).utf16.count)
            }
            return total
        }
        let result = ends.map { Double($0) / Double(max(1, total)) }
        readingEnds = result
        return result
    }

    private func keepPlace() {
        guard let document, let store, let index = places[section], current.indices.contains(index) else { return }
        guard let kept = reading(current[index].paragraph, in: section) else { return }
        store.change(item.key, shows: false) {
            $0.places[section.rawValue] = kept
            $0.belongs(to: digest)
            ($0.section, $0.seen, $0.moved) = (section, (saved ?? document).version, Date())
            // The end of a summary is still the beginning of its text.
            $0.part = section == text ? Double(index + 1) / Double(current.count) : 0
            if canSync { $0.unsent = true }
            if connection?.isLocal == true, let part = $0.part, let moved = $0.moved {
                let prior = $0.personalReading.flatMap { $0.isValid ? $0.updated : nil } ?? 0
                let updated = max(Int64(moved.timeIntervalSince1970 * 1000), prior + 1)
                let fraction = section == text ? progressEnds()[index] : part
                $0.part = fraction
                $0.personalReading = .init(fraction: fraction, updated: updated)
                $0.pendingReading = true
            }
        }
        reportSoon()
    }

    func reading(_ paragraph: Int, in section: ReadingSection) -> ReadingPlace? {
        guard let texts = paragraphs[section], texts.indices.contains(paragraph) else { return nil }
        return ReadingPlace(paragraph: paragraph, paragraphCount: texts.count, seal: PassageSeal(texts[paragraph]))
    }

    /// The block of a place that may have been kept for an earlier text.
    func block(_ place: ReadingPlace, in section: ReadingSection) -> Int? {
        guard let texts = paragraphs[section], let blocks = blocks[section] else { return nil }
        let same = { (index: Int) in place.seal.matches(ArraySlice(SparkText.nfc(texts[index]).unicodeScalars)) }
        let paragraph = texts.indices.contains(place.paragraph) && same(place.paragraph) ? place.paragraph
            : texts.indices.filter(same).min { abs($0 - place.paragraph) < abs($1 - place.paragraph) } ?? place.paragraph
        return blocks.firstIndex { $0.paragraph >= paragraph } ?? (blocks.isEmpty ? nil : blocks.count - 1)
    }

    /// The same place, by its block.
    public var placeID: Int? { place.flatMap { current.indices.contains($0) ? current[$0].id : nil } }

    @ObservationIgnored private var following = false

    /// The person comes from another device, so its place counts and not the one of this phone.
    func followOtherDevice() {
        guard canSync else { return }
        following = true
        // A page that is on the screen reads nothing by itself.
        if document != nil { Task { await open() } }
    }

    /// Opens at a passage that a review quotes. The number helps only while the text is the same.
    public func jump(to source: ReviewSource) {
        (wanted, lostQuote) = (source, false)
        // The text that is already here may be older than the quote, so only `open` can say that it is lost.
        if document != nil { _ = find(source) }
    }

    /// Something of the search that stands beside the text and not in it.
    public enum Aside: Equatable {
        /// The notes of the article.
        case notes
        /// This part of what was said in the episode.
        case words(Int)
    }
    /// The screen opens it and then takes it away.
    public var aside: Aside?
    @ObservationIgnored private var sought: (words: SearchWords, hit: ShelfHit?)?

    /// Opens where the words of a search stand, also when the page was open before.
    public func seek(_ words: String, _ hit: ShelfHit?) {
        sought = (SearchWords(words), hit)
        if document != nil { followSought() }
    }

    private func followSought() {
        guard let (words, hit) = sought, !words.text.isEmpty else { return }
        sought = nil
        seeking?.cancel()
        switch hit?.place {
        case .transcript: aside = .words(hit?.part ?? 0)
        case .reflection: aside = .notes
        // The tags stand below the text, and the article opens where it was left.
        case .tag: break
        case .note, .quote:
            guard let id = hit?.mark, let highlight = record.highlights.first(where: { $0.id == id }), let spot = spots[id] else { return aside = .notes }
            go(to: highlight.section, block: spot.path[0])
        case .body, nil:
            // Only the title may have them, and then the article opens where it was left. To know that, all of it is read.
            let hidden = originLines?.hidden ?? [], text = text
            let parts = sections.map { part in (part, (blocks[part] ?? []).filter { part != text || !hidden.contains($0.id) }) }, rev = document?.rev, jumps = jumps, section = section
            seeking = Task {
                let found = await Task.detached { parts.lazy.compactMap { part in part.1.first { $0.holds(words) }.map { (part.0, $0.id) } }.first }.value
                // The person went elsewhere meanwhile, or the text is another one.
                guard let found, !Task.isCancelled, document?.rev == rev, self.jumps == jumps, self.section == section else { return }
                go(to: found.0, block: found.1)
            }
        }
    }

    @ObservationIgnored private(set) var seeking: Task<Void, Never>?
    @ObservationIgnored private var wanted: ReviewSource?
    /// The quoted words are no longer in the text.
    public private(set) var lostQuote = false

    private func followWanted() {
        defer { followSought() }
        guard let wanted else { return lostQuote = false }
        self.wanted = nil
        lostQuote = !find(wanted)
    }

    private func find(_ wanted: ReviewSource) -> Bool {
        guard document != nil else { return false }
        let paragraphs = (paragraphs[wanted.section] ?? []).map(SparkText.nfc)
        let quote = SparkText.nfc(wanted.quote)
        let found = paragraphs.indices.contains(wanted.paragraph) && paragraphs[wanted.paragraph] == quote
            ? wanted.paragraph : paragraphs.firstIndex(of: quote)
        guard let found, sections.contains(wanted.section) else { return false }
        section = wanted.section
        if let block = current.firstIndex(where: { $0.paragraph >= found }) { go(to: block) }
        return true
    }

    private func go(to block: Int) {
        place = block
        goal = current.indices.contains(block) ? Stand(section, current[block].id) : nil
        jumps += 1
        isAsked = true
    }

    /// Goes to a heading of the outline or to a note.
    public func go(to section: ReadingSection, block id: Int) {
        guard sections.contains(section), let index = blocks[section]?.firstIndex(where: { $0.id == id }) else { return }
        self.section = section
        go(to: index)
    }

    public func go(to mark: ReadingMark) {
        guard let block = blocks[mark.section]?.first(where: { $0.paragraph >= mark.paragraph }) else { return }
        go(to: mark.section, block: block.id)
    }

    /// The words that a note of another device belongs to.
    public func quote(of mark: ReadingMark) -> String? {
        paragraphs[mark.section].flatMap { $0.indices.contains(mark.paragraph) ? ArticleText.plain($0[mark.paragraph]) : nil }
    }

    public struct Heading: Sendable, Identifiable {
        public let id: Int
        public let level: Int
        public let title: String
    }

    private nonisolated static func headings(of blocks: [ArticleBlock]) -> [Heading] {
        blocks.compactMap {
            switch $0.kind {
            case .heading(let level, let text): Heading(id: $0.id, level: level, title: ArticleText.plain(text))
            case .paragraph(let text): subheading(text).map { [id = $0.id] title in Heading(id: id, level: 3, title: title) }
            default: nil
            }
        }
    }

    /// A short bold line that stands alone, as many writers mark their sections. One that ends in a colon names who speaks.
    nonisolated static func subheading(_ text: String) -> String? {
        guard text.count <= 48, let words = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: /\*\*([^*\n]+)\*\*/)?.1 else { return nil }
        let title = ArticleText.plain(String(words)).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, !title.hasSuffix("："), !title.hasSuffix(":") else { return nil }
        return title.hasSuffix("。") ? String(title.dropLast()) : title
    }

    /// The file stands right in front of the text that was taken from it, below what the person wrote and what is known of the paper.
    private nonisolated static func paper(_ body: [ArticleBlock], hasSummary: Bool) -> String? {
        guard let place = body.firstIndex(where: { if case .image = $0.kind { true } else { false } }), case .image(_, let source) = body[place].kind, place < body.count - 1,
              hasSummary || !body[..<place].contains(where: { if case .heading = $0.kind { true } else { false } }) else { return nil }
        return ArticleBlock.attachment(source).flatMap { $0.lowercased().hasSuffix(".pdf") ? $0 : nil }
    }

    /// The page or the video this text was made from, if it says so.
    public private(set) var original: URL?
    /// Where the article comes from, who wrote it, when it came out and how long it lasts.
    public private(set) var facts = [String]()

    /// The address in the header or in the first line, as the service reads it, or in the line that a phone writes
    /// below a clip, or in the forms that the Mac gives a captured page. Any other line may name a page that the text only talks about.
    nonisolated static func original(of document: ReaderDocument) -> URL? {
        if let video = document.video, video.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil { return URL(string: "https://www.youtube.com/watch?v=" + video) }
        let label = /(?i)(?:链接|原文链接|url|source_url|link)[:：]\s*["']?(https?:\/\/[^\s"'<>]+)["']?\s*/
        var lines = document.body.split(whereSeparator: \.isNewline), first = [Substring]()
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            first = Array(lines[1..<end])
            lines.removeFirst(end + 1)
        }
        let own = "原网页：", mac = /(?:- 原文链接[：:]\s*<?|\[(?:原文|阅读原文)\]\(<?)(https:\/\/[^\s>)]+)>?\)?\s*/
        let found = (first + lines.prefix(1)).lazy.compactMap { $0.wholeMatch(of: label)?.1 }.first
            // The first one. Spark writes it above the text, which may hold such a line itself.
            ?? lines.first { $0.hasPrefix(own) }?.dropFirst(own.count)
            ?? lines.lazy.filter { $0.hasPrefix("- 原文链接") || $0.hasPrefix("[") }.compactMap { $0.wholeMatch(of: mac)?.1 }.first
        return found.flatMap { ArticleBlock.webAddress(String($0)) }
    }

    /// The text of a footnote. The same number may stand in the summary and in the text.
    public func footnote(_ label: String, in section: ReadingSection) -> String? {
        for block in blocks[section] ?? [] { if case .footnote(let name, let text) = block.kind, name == label { return text } }
        return nil
    }

    func show(_ section: ReadingSection) {
        guard sections.contains(section) else { return }
        self.section = section
    }

    /// Also asks again for a page that was read before, because its owner may have changed or withdrawn it.
    /// A screen can appear twice while it opens, and the first one takes its task with it. So the page itself does the work.
    public func open() async { await Task { await load() }.value }

    private func load() async {
        await read()
        guard document != nil, problem == nil, offlineSince == nil else { return }
        // Not when only its notes are compared.
        connection?.joint?.wasOpened(item.key)
        await loadEarlier()
        let isReport = await loadOrigin()
        if let connection, !connection.ended, let document, let isReport {
            // What a report quotes may belong to others, who can take it back.
            if isReport { connection.offline.remove(item.key) } else { connection.offline.keep(saved ?? document, item: item) }
        }
        await connection?.sync.settle(item.key, on: self)
    }

    /// Whoever comes while the text is on its way waits for the same one.
    func read() async {
        if let arriving { return await arriving.value }
        guard let connection, !connection.ended else { return }
        loading = true
        (problem, failure) = (nil, nil)
        let task = Task {
            await fetch(connection)
            (loading, arriving) = (false, nil)
        }
        arriving = task
        await task.value
    }

    @ObservationIgnored private var arriving: Task<Void, Never>?

    @ObservationIgnored private var restoredReading: MacShare.Reading?

    private func restoreReading(_ record: ReadingRecord) {
        guard record.section == nil, let reading = record.personalReading, reading.isValid,
              restoredReading != reading, !(blocks[text] ?? []).isEmpty else { return }
        restoredReading = reading
        section = text
        places[section] = progressEnds().firstIndex { $0 >= reading.fraction } ?? current.count - 1
        jumps += 1
    }

    private func fetch(_ connection: Connection) async {
        let round = hidings
        do {
            let new: ReaderDocument
            do {
                new = try await connection.client.reader(kind: item.kind, id: item.id)
                offlineSince = nil
            } catch let error as ReadingProblem where [.unreachable, .lost].contains(error) {
                guard document == nil || offlineSince != nil, !connection.ended, let kept = connection.offline.document(item.key) else { throw error }
                new = kept.document
                offlineSince = kept.saved
            }
            // Another answer took the access away while this one was on its way.
            guard round == hidings, !connection.ended else { return }
            guard following || new != saved ?? document else {
                restoreReading(connection.store.record(item.key))
                return followWanted()
            }
            let texts = [ReadingSection.summary: new.summary, .body: new.body]
            let highlights = connection.store.record(item.key).highlights
            let (parsed, outlines, split, spots, digest, facts, summary, said, behind) = await Task.detached { [item] in
                let parsed = texts.mapValues { ArticleBlock.parse($0, title: new.title) }
                let summary = ArticleSummary(in: parsed)
                let written = Self.written(new), original = Self.original(of: new), body = parsed[.body] ?? []
                let said = ArticleSummary.said(body, summary, written, original)
                let opening = written.opening(body, isEpisode: ["播客", "会议"].contains(item.category ?? ""), source: item.source, original: original)
                // An article of facts alone would be an empty page.
                let hidden = said.union(opening.said).count < body.count ? said.union(opening.said) : said
                return (parsed, parsed.mapValues(Self.headings), texts.mapValues(SparkText.paragraphs), Self.locate(highlights, in: parsed),
                        SparkTransport.fingerprint(Data((new.summary + "\u{0}" + new.body).utf8)), Self.facts(of: new, item),
                        summary, hidden, opening.after)
            }.value
            guard !connection.ended, round == hidings else { return }
            let first = document == nil
            defer { following = false }
            let changed = document.map { $0.rev != new.rev } ?? false
            let record = connection.store.record(item.key)
            let later = await otherDeviceMovedLater(new, digest, record, connection), follows = following || later
            guard !connection.ended, round == hidings else { return }
            // The same words, wherever an edit moved them.
            let kept: [String: ReadingPlace] = first ? record.places : Dictionary(uniqueKeysWithValues: places.compactMap { section, index in
                blocks[section].flatMap { $0.indices.contains(index) ? reading($0[index].paragraph, in: section) : nil }.map { (section.rawValue, $0) }
            })
            // What the service said about a place holds as long as the text does.
            let known = self.spots.filter { id, _ in record.highlights.contains { $0.id == id && $0.isShared } }
            (document, saved, blocks, self.outlines, paragraphs, self.digest) = (new, nil, parsed, outlines, split, digest)
            connection.learned(item.key, title: new.title, rev: new.rev, updated: new.updated)
            // Only articles are kept on this phone.
            if offlineSince != nil { isReport = false }
            self.spots = changed || first ? spots : spots.merging(known) { $1 }
            if changed { (moved, stuck, confirming, earlier) = ([], [], [], nil) }
            original = Self.original(of: new)
            (self.facts, self.summary, self.said, self.behind, paper) = (facts, summary, said, behind, Self.paper(parsed[.body] ?? [], hasSummary: summary != nil) ?? new.paper)
            // One that was made while the text was being read again.
            if record.highlights != highlights { self.spots.merge(Self.locate(record.highlights, in: parsed)) { old, _ in old } }
            if changed { files = [:]; pictures = .none }
            places = [:]
            for section in sections { if let place = kept[section.rawValue] { places[section] = block(place, in: section) } }
            if first || follows {
                if !follows, let own = record.section, sections.contains(own) {
                    section = own
                } else {
                    // Start where another device stopped.
                    section = sections.contains(new.section) ? new.section : sections.first ?? .body
                    if new.paragraph > 0, let block = current.firstIndex(where: { $0.paragraph >= new.paragraph }) {
                        places[section] = block
                    } else if follows {
                        places[section] = nil
                    }
                    if !first { jumps += 1 }
                }
            } else if !sections.contains(section) {
                section = sections.first ?? .body
            }
            if !follows {
                if first || changed { restoredReading = nil }
                restoreReading(record)
            }
            followWanted()
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            failure = error as? ReadingProblem ?? .unreadable
            await failed(error, connection)
        }
    }

    /// The number of the service tells that another device moved, but not whether this phone went on after that.
    private func otherDeviceMovedLater(_ new: ReaderDocument, _ digest: String, _ record: ReadingRecord, _ connection: Connection) async -> Bool {
        // Every text has its own count.
        let isSame = record.text == nil || record.text == digest, shown = self.digest == digest ? (saved ?? document)?.version : nil
        guard new.version > max(isSame ? record.seen : 0, shown ?? 0) else { return false }
        // The place that this phone reported itself, although the reply was lost.
        if isSame, record.reported == SentPlace(section: new.section, paragraph: new.paragraph) {
            connection.store.change(item.key, shows: false) {
                $0.belongs(to: digest)
                ($0.own, $0.ownRev) = (new.version, new.rev)
            }
            return false
        }
        guard let moved = record.moved, connection.hasRecent, let recent = try? await connection.client.recent(.reading, limit: 20),
              let activity = recent.first(where: { $0.target == .resource(kind: item.kind, id: item.id) }) else { return true }
        return Double(activity.confirmedAt) > moved.timeIntervalSince1970
    }

    /// Nothing of it may stay readable.
    func hide() {
        reporting?.cancel()
        hidings += 1
        isReport = nil
        (document, blocks, outlines, files, pictures, places) = (nil, [:], [:], [:], .none, [:])
        (paragraphs, spots, original, facts, saved, offlineSince) = ([:], [:], nil, [], nil, nil)
        (moved, stuck, confirming, earlier, origin, writing, known) = ([], [], [], nil, nil, [:], nil)
        (summary, said, behind, paper, goal) = (nil, [], [], nil, nil)
    }

    func failed(_ error: Error, _ connection: Connection) async {
        // The next connection of the same account has the notes by now.
        guard !connection.ended else { return }
        if (error as? ReadingProblem)?.hidesContent == true {
            hide()
            // Thirty days are over, but the access to the article is not.
            if error as? ReadingProblem != .expired, !connection.isLocal {
                connection.store.dropQuotes(item.key)
                connection.offline.remove(item.key)
            }
            connection.forget(item.key)
        }
        problem = MobileSession.message(error)
        await connection.session?.check(error, from: connection)
    }

    // MARK: Highlights, notes and choices on this phone

    public var record: ReadingRecord { store?.record(item.key) ?? ReadingRecord() }

    /// Whether notes go to the person's other devices.
    public var canSync: Bool { connection?.sync.isOn == true }

    /// Why notes and places are not being kept, when that is so.
    public var notesProblem: String? { store?.problem }

    nonisolated static func locate(_ highlights: [Highlight], in blocks: [ReadingSection: [ArticleBlock]]) -> [UUID: Spot] {
        blocks.reduce(into: [:]) { result, part in
            result.merge(Highlight.locate(highlights.filter { $0.section == part.key }, in: part.value)) { $1 }
        }
    }

    /// The highlights inside one text on the screen.
    public func highlights(at path: [Int], in section: ReadingSection) -> [(highlight: Highlight, range: Range<Int>)] {
        record.highlights.compactMap { highlight in
            guard highlight.section == section, let spot = spots[highlight.id]?.all.first(where: { $0.path == path }) else { return nil }
            return (highlight, spot.range)
        }
    }

    /// In the order of the text. What was not found again comes last.
    public var highlightsInOrder: [Highlight] {
        func order(_ highlight: Highlight) -> [Int] {
            guard let spot = spots[highlight.id] else { return [2] }
            return [highlight.section == .summary ? 0 : 1] + spot.path + [spot.range.lowerBound]
        }
        return record.highlights.sorted { order($0).lexicographicallyPrecedes(order($1)) }
    }

    /// All notes of this article as Markdown, to copy or to give to another app. Empty when there are none.
    public var notesText: String {
        var parts = [String]()
        func add(_ quote: String?, _ note: String) {
            if let quote { parts.append("> " + quote.replacing("\n", with: "\n> ")) }
            if !note.isEmpty { parts.append(note) }
        }
        if !record.reflection.isEmpty { parts.append(record.reflection) }
        for marked in marked { add(marked.quote, marked.note) }
        for mark in document?.marks ?? [] { add(quote(of: mark), mark.note) }
        guard !parts.isEmpty else { return "" }
        return (["# " + (document?.title ?? item.title)] + parts + (original.map { ["原网页：\($0.absoluteString)"] } ?? [])).joined(separator: "\n\n") + "\n"
    }

    /// What the person marked in one go. Each paragraph has its own highlight, and those that follow each other read as one.
    public struct Marked: Identifiable {
        public let parts: [Highlight]
        /// The words as they stand now, or as they were kept.
        public let quote: String?

        public var id: UUID { parts[0].id }
        /// The last one carries the note, as in Spark 1.0.
        public var last: Highlight { parts[parts.count - 1] }
        public var note: String { last.note }
        public var ids: [UUID] { parts.map(\.id) }
    }

    /// What `marked` was made of. The notes panel asks for it at every letter that is typed.
    private struct Marks: Equatable {
        let highlights: [Highlight]
        let spots: [UUID: Spot]
        let moved: Set<UUID>
        let rev: Int?
    }
    @ObservationIgnored private var known: (of: Marks, marked: [Marked])?

    /// The highlights in the order of the text, joined where one goes on in the next paragraph.
    public var marked: [Marked] {
        let marks = Marks(highlights: record.highlights, spots: spots, moved: moved, rev: document?.rev)
        if let known, known.of == marks { return known.marked }
        let new = joined()
        known = (marks, new)
        return new
    }

    private func joined() -> [Marked] {
        var groups = [[Highlight]](), passages = [ReadingSection: [Passage]](), places = [ReadingSection: [[Int]: Int]](), order = [ReadingSection: [Int: Int]]()
        func goesOn(_ one: Highlight, _ next: Highlight) -> Bool {
            // A note ends what was marked in one go. What waits for an answer of the person stays alone.
            guard one.section == next.section, one.note.isEmpty, ![one, next].contains(where: { moved.contains($0.id) || $0.doubled == true }),
                  let from = spots[one.id]?.all.last, let to = spots[next.id], to.range.lowerBound == 0 else { return false }
            let blocks = blocks[one.section] ?? []
            if passages[one.section] == nil {
                let all = Passage.all(in: blocks)
                (passages[one.section], places[one.section]) = (all, Dictionary(all.enumerated().map { ($1.path, $0) }) { first, _ in first })
                order[one.section] = Dictionary(blocks.enumerated().map { ($1.id, $0) }) { first, _ in first }
            }
            guard let all = passages[one.section], let start = places[one.section]?[from.path], let end = places[one.section]?[to.path], start < end,
                  let low = order[one.section]?[from.path[0]], let high = order[one.section]?[to.path[0]],
                  // A selection ends at a heading and at a table, so nothing goes on from there.
                  ReadingRow.isText(blocks[low]), ReadingRow.isText(blocks[high]),
                  from.range.upperBound == ArticleText.plain(all[start].source).unicodeScalars.count else { return false }
            let between = all[(start + 1)..<end].filter { SparkText.hasVisibleText(ArticleText.plain($0.source)) }
            if between.contains(where: { $0.path[0] == from.path[0] || $0.path[0] == to.path[0] }) { return false }
            guard low < high else { return true }
            // Between two paragraphs may stand their translations, between two translations the originals, and an empty paragraph.
            let bilingual = bilinguals[one.section], full = Set(between.map { $0.path[0] })
            let gap = blocks[(low + 1)..<high].filter { !ReadingRow.isText($0) || full.contains($0.id) }
            return gap.isEmpty || [Bilingual.Language.original, .chinese].contains { language in gap.allSatisfy { bilingual?.shows($0.id, in: language) == false } }
        }
        for highlight in highlightsInOrder {
            // An older one may lie inside of the last paragraph, and does not end what goes on past it.
            let path = groups.last?.last.flatMap { spots[$0.id]?.all.last?.path }
            var place = groups.count - 1
            while place >= 0, !goesOn(groups[place][groups[place].count - 1], highlight) {
                place = spots[groups[place][0].id].map { $0.path == path } == true ? place - 1 : -1
            }
            if place >= 0 { groups[place].append(highlight) } else { groups.append([highlight]) }
        }
        return groups.map(read)
    }

    private func read(_ parts: [Highlight]) -> Marked {
        let words = parts.compactMap { spots[$0.id]?.words ?? $0.quote }
        return Marked(parts: parts, quote: words.isEmpty ? nil : words.joined(separator: "\n"))
    }

    /// The one that ends here. While its note is not written yet, one that was marked behind it earlier looks like a part of it.
    public func marked(endingWith id: UUID) -> Marked? {
        guard let marked = marked(with: id), let end = marked.parts.firstIndex(where: { $0.id == id }) else { return nil }
        return read(Array(marked.parts[...end]))
    }

    /// What was marked just now, without an older one that it goes on from.
    public func marked(madeAs ids: [UUID]) -> Marked? {
        let parts = highlightsInOrder.filter { ids.contains($0.id) }
        return parts.isEmpty ? nil : read(parts)
    }

    public func marked(with id: UUID) -> Marked? { marked.first { $0.ids.contains(id) } }

    /// Marks a range of the characters on the screen. The same range again gives the highlight that is there.
    @discardableResult public func highlight(_ range: Range<Int>, at path: [Int], in section: ReadingSection) -> UUID? { highlight([RunMap.Part(path: path, range: range)], in: section).last }

    /// Marks words in several texts at once, one highlight for each of them, so other devices need to know nothing new.
    /// Returns them in the order of the text. Empty when nothing was kept.
    @discardableResult public func highlight(_ parts: [RunMap.Part], in section: ReadingSection) -> [UUID] {
        guard let store, let document, let connection else { return [] }
        let own = keepsWords(document, connection), now = Date(), passages = Dictionary(Passage.all(in: blocks[section] ?? []).map { ($0.path, $0) }) { first, _ in first }
        var ids = [UUID](), new = [Highlight]()
        lazy var texts = passages.values.map { MarkedText.scalars($0.source) }
        for part in parts {
            if let same = highlights(at: part.path, in: section).first(where: { $0.range == part.range }) { ids.append(same.highlight.id); continue }
            guard let passage = passages[part.path] else { continue }
            let scalars = Array(ArticleText.plain(passage.source).unicodeScalars), range = part.range
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= scalars.count else { continue }
            var words = String.UnicodeScalarView()
            words.append(contentsOf: scalars[range])
            let quote = String(words)
            guard SparkText.hasVisibleText(quote) else { continue }
            var made = Highlight(id: UUID(), section: section, paragraph: passage.paragraph, leaf: passage.leaf, start: range.lowerBound,
                                 seal: PassageSeal(scalars[range]), quote: own ? quote : nil, note: "", created: now, updated: now)
            if own {
                let seal = made.seal
                made.occurrenceCount = texts.reduce(0) { $0 + seal.places(in: $1).count }
            }
            spots[made.id] = Spot(path: part.path, range: range, quote: quote)
            new.append(made)
            ids.append(made.id)
        }
        guard !new.isEmpty else { return ids }
        guard store.change(item.key, { $0.highlights += new }) else {
            for made in new { spots[made.id] = nil }
            return []
        }
        return ids
    }

    /// The words of other people never reach the disk. A report of this person may quote them.
    func keepsWords(_ document: ReaderDocument, _ connection: Connection) -> Bool {
        (connection.info.reports?.isSupported != true || item.kind != .doc || isReport == false)
            && OfflineCachePolicy.permitsPersistentCache(owner: document.owner, member: connection.info.member, role: connection.info.parsedRole ?? .guest)
    }

    public func beginNote(_ id: UUID) { writing[id] = record.highlights.first { $0.id == id } }

    public func setNote(_ id: UUID, _ text: String) {
        if let old = writing[id], !text.isEmpty, text != old.note, !record.highlights.contains(where: { $0.id == id }) {
            // Another device deleted it while the person was writing. The words count.
            var new = old
            (new.note, new.updated, new.agreed, new.sent) = (Highlight.fitting(text, after: old.note), Date(), nil, nil)
            store?.change(item.key) { $0.highlights.append(new) }
            spots.merge(Self.locate([new], in: blocks)) { $1 }
            return
        }
        store?.change(item.key) {
            guard let index = $0.highlights.firstIndex(where: { $0.id == id }), $0.highlights[index].note != text else { return }
            ($0.highlights[index].note, $0.highlights[index].updated) = (Highlight.fitting(text, after: $0.highlights[index].note), Date())
            // Whoever edits one of two copies has looked at them.
            $0.highlights[index].doubled = nil
        }
    }

    /// Returns what was taken away, so that the person can put it back.
    @discardableResult public func removeHighlight(_ id: UUID) -> Highlight? {
        writing[id] = nil
        let old = record.highlights.first { $0.id == id }
        let done = store?.change(item.key) {
            guard let index = $0.highlights.firstIndex(where: { $0.id == id }) else { return }
            let old = $0.highlights.remove(at: index), notes = [old.agreed, old.sent].compactMap { $0 }
            if !notes.isEmpty { $0.removed = ($0.removed ?? [:]).merging([old.key: notes]) { $1 } }
        }
        guard done == true else { return nil }
        spots[id] = nil
        return old
    }

    /// Takes away all that was marked in one go.
    @discardableResult public func removeHighlights(_ ids: [UUID]) -> [Highlight] { ids.compactMap(removeHighlight) }

    /// The removal may have reached the service or be on its way, so this counts as a new one.
    public func putBack(_ highlight: Highlight) {
        var new = highlight
        (new.agreed, new.sent) = (nil, nil)
        store?.change(item.key) { record in
            guard !record.highlights.contains(where: { $0.id == new.id }) else { return }
            record.highlights.append(new)
            record.removed?[new.key] = nil
            if record.removed?.isEmpty == true { record.removed = nil }
        }
        spots.merge(Self.locate([new], in: blocks)) { $1 }
    }

    public func setReflection(_ text: String) {
        store?.change(item.key) {
            $0.reflection = text
            // What is written after that is the person's own.
            if !SparkText.hasVisibleText(text) { $0.reflectionOrigin = nil }
        }
    }

    /// The item with the choices made on this phone.
    public var state: ShelfItem { connection?.shown(item) ?? item }

    public func set(_ flag: ReadingFlag, _ on: Bool) { connection?.set(flag, on, of: item) }

    /// So long in front of the person makes an article one that was read, for a report on that. After Spark 1.0 (`ReadLog.swift`).
    public nonisolated static let stay = Duration.seconds(20)

    public var isLocal: Bool { connection?.isLocal == true }
    /// The service that it came from was left. Nothing of it may stay on the screen.
    public var isOver: Bool { connection?.ended != false }
    public func stayed(_ now: Date = Date()) {
        guard document != nil else { return }
        store?.change(item.key, shows: false) { $0.stayed = now }
    }

    /// The person read on to the end of the text.
    public func reachedEnd() {
        guard document != nil, record.read == nil, state.read != true else { return }
        set(.read, true)
    }

    /// The page of a PDF at which this phone stopped.
    public func page(of name: String) -> Int { files[name].map { record.pages[SparkTransport.fingerprint($0)] ?? 0 } ?? 0 }

    /// Says nothing about the place in the text, where another device may have moved on.
    public func setPage(_ page: Int, of name: String) {
        guard let data = files[name] else { return }
        store?.change(item.key, shows: false) { $0.pages[SparkTransport.fingerprint(data)] = page }
    }

    public var showsPictures: Bool { hasPicture { ArticleBlock.attachment($0) != nil } }

    /// Whether the text names pictures that lie on the web.
    public var hasWebPictures: Bool { hasPicture { ArticleBlock.webAddress($0) != nil } }

    private func hasPicture(_ fits: (String) -> Bool) -> Bool {
        func has(_ blocks: [ArticleBlock]) -> Bool {
            blocks.contains {
                switch $0.kind {
                case .image(_, let source): fits(source)
                case .quote(let inner): has(inner)
                default: false
                }
            }
        }
        return item.kind == .doc && blocks.values.contains(where: has)
    }

    /// Attachments come with the whole document, up to about 14 MB, so only an article with pictures asks for them.
    public func loadPictures() async { if showsPictures { await loadFiles() } }

    /// Also for an article whose text names no attachment, when the person asks what comes with it.
    public func loadFiles() async {
        guard let connection, !connection.ended, let document, item.kind == .doc, [.none, .failed].contains(pictures) else { return }
        pictures = .loading
        do {
            let (found, _) = try await connection.client.attachments(of: document.id, revision: document.rev)
            guard !connection.ended, self.document?.rev == document.rev else { return }
            files = found
            pictures = .ready
        } catch {
            pictures = .failed
            guard !(error is CancellationError), !Task.isCancelled else { return }
            switch error {
            case ReadingProblem.refused(409, _): await open()
            case ReadingProblem.refused(403, _), ReadingProblem.refused(404, _): await failed(error, connection)
            default: await connection.session?.check(error, from: connection)
            }
        }
    }
}
