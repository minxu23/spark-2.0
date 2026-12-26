import Foundation
import Observation
import SparkCore

/// What can be done with the rows of a list, one or many at a time.
extension Connection {
    /// Whether the person may put this one into the trash.
    public func canArchive(_ item: ShelfItem) -> Bool {
        switch item.away {
        case nil: canWrite && item.kind == .doc && item.owner == info.member
        // The one of this phone goes too.
        case .version: canWrite
        case .own, .report: guests?.service.canArchive(item.there) == true
        case .shared: false
        }
    }

    /// Moves several articles into the trash and then reads the lists once. Returns what stayed and why.
    public func archive(_ items: [ShelfItem]) async -> String? {
        var left = 0, row = 0, reason: String?
        for item in items {
            // After three in a row the service is hardly there, and every other one would wait for it as long.
            guard !ended, row < 3 else { left += 1; continue }
            if let problem = await moveAll(item) { (left, row, reason) = (left + 1, row + 1, reason ?? problem) } else { row = 0 }
        }
        await refreshLists()
        guard left > 0 else { return nil }
        let why = reason ?? "连接已经断开。"
        return items.count == 1 ? why : "有\(left)篇没有移动。" + why
    }

    /// The article of this phone, and the one of the service where the row shows that.
    private func moveAll(_ item: ShelfItem) async -> String? {
        if item.away == nil { return await move(true, id: item.id, rev: listed(item).rev) }
        let id = localID(of: item)
        guard let service = guests?.service else { return "连接已经断开。" }
        // First there. If only the older one of this phone were gone, no list would show the other any more.
        if service.canArchive(item.there), let problem = await service.move(true, id: item.id, rev: service.listed(item.there).rev) { return problem }
        guard let id else { return nil }
        // It may have been changed since the row was drawn.
        guard let entry = try? await session?.library?.entry(id) else { return "本机资料库暂时读不出来。解锁后再试。" }
        return entry.archived ? nil : await move(true, id: id, rev: entry.rev)
    }

    /// What went into the trash, on this phone and on the service.
    public struct Discarded: Sendable, Equatable {
        let here, there: [String]
        public let count: Int
    }

    /// To be asked before they go, because afterwards nobody knows which belong together.
    public func discarding(_ items: [ShelfItem]) -> Discarded {
        Discarded(here: items.compactMap { $0.away == nil ? $0.id : localID(of: $0) }, there: items.compactMap { $0.away == nil ? nil : $0.id }, count: items.count)
    }

    /// Takes them out of the trash again. Returns what went wrong.
    public func putBack(_ items: Discarded) async -> String? {
        var problem: String?
        func back(_ ids: [String], _ host: Connection?) async {
            for id in ids {
                guard let host, !host.ended else { problem = problem ?? "连接已经断开。"; return }
                do {
                    let content = try await host.client.content(id)
                    // One that did not go has nothing to come back from.
                    if content.archived, let failure = await host.move(false, id: id, rev: content.rev) { problem = problem ?? failure }
                } catch { problem = problem ?? MobileSession.message(error) }
            }
        }
        await back(items.here, self)
        await back(items.there, guests?.service)
        guests?.welcomeBack(items.there)
        await refreshLists()
        if !items.there.isEmpty { await refreshGuests(anew: true) }
        return problem
    }

    /// Whether it left the lists of this phone.
    public func isGone(_ item: ShelfItem) -> Bool { item.away == nil ? !knows(item.key) : guests?.row(item.key) == nil }

    public enum Shared: Sendable, Equatable {
        case page(URL)
        case text(String)
        case problem(String)
    }

    /// What another app gets. The page of the article where there is one, as in Spark 1.0. Without one only the person's own text goes out.
    public func share(_ item: ShelfItem) async -> Shared {
        if item.away != nil { return await guests?.service.share(item.there) ?? .problem("连接已经断开。") }
        if let url = item.link.flatMap(ArticleBlock.webAddress) { return .page(url) }
        do {
            let document = try await client.reader(kind: item.kind, id: item.id)
            guard !ended else { return .problem("连接已经断开。") }
            if let url = ReaderPage.original(of: document) { return .page(url) }
            // The words of a publisher are not the person's own either.
            guard isLocal, try await session?.library?.isPublished(item.id) == false else { return .problem("这篇没有原网页，不能分享。") }
            let text = document.body.trimmingCharacters(in: .whitespacesAndNewlines)
            return .text(document.title + "\n\n" + (text.count > 20_000 ? text.prefix(20_000) + "…" : text))
        } catch {
            await session?.check(error, from: self)
            return .problem(MobileSession.message(error))
        }
    }

    /// Away from the screen, because years of notes take a while.
    private nonisolated static func look(for words: SearchWords, in records: [ShelfItem.Key: ReadingRecord]) async -> [ShelfItem.Key: ShelfHit] {
        var hits = [ShelfItem.Key: ShelfHit]()
        for (key, record) in records {
            guard !Task.isCancelled else { break }
            let state = record.state
            if let hit = state.written(words, in: key.id) ?? state.quote(words, in: key.id) { hits[key] = hit }
        }
        return hits
    }

    /// The articles whose notes on this phone hold the words, and where.
    func notes(with words: SearchWords) async -> (hits: [ShelfItem.Key: ShelfHit], items: [ShelfItem], left: Int)? {
        guard !words.text.isEmpty else { return nil }
        var items = [ShelfItem](), hits = await Self.look(for: words, in: store.all.filter { $0.value.hasNotes || !$0.value.tags.isEmpty })
        // One that no list has shown yet is read once, those that were read last first.
        let all = hits.keys.sorted { (store.record($0).moved ?? .distantPast, $0.name) > (store.record($1).moved ?? .distantPast, $1.name) }
        var asked = 0, left = 0
        for key in all {
            guard !Task.isCancelled, !ended else { return nil }
            if !knows(key) { asked += 1 }
            if asked > 20, !knows(key) { left += 1 } else if let item = await item(key) { items.append(item) } else { hits[key] = nil }
        }
        return (hits, items.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }, left)
    }
}

extension ReadingRecord {
    var state: LocalLibrary.State {
        .init(read: read?.value == true, starred: starred?.value == true, later: later?.value == true,
              marks: highlights.map { .init(id: $0.id, quote: $0.quote ?? "", note: $0.note) }, reflection: reflection, opened: [stayed, moved].compactMap { $0 }.max(),
              accounts: Set(highlights.compactMap(\.origin) + [reflectionOrigin].compactMap { $0 } + (tagged?.sources ?? [:]).values), tags: tags)
    }
}

/// Which articles stand together as one row: those of a source, and those that a rule names.
public struct Folding: Sendable, Equatable {
    public var names = Set<String>(), rules = [FoldRule]()
    public init(names: Set<String> = [], rules: [FoldRule] = []) { (self.names, self.rules) = (names, rules) }

    public var isEmpty: Bool { names.isEmpty && rules.isEmpty }
    /// No source has a name with a line in it.
    static func name(of rule: FoldRule) -> String { "rule\n" + rule.id }

    func groups() -> (ShelfItem) -> String? {
        let names = names, rules = rules.map { (Self.name(of: $0), $0.place.matcher()) }
        return { item in
            if !rules.isEmpty, case let subject = Where.Subject(item), let rule = rules.first(where: { $0.1(subject) }) { return rule.0 }
            return item.source.flatMap { names.contains($0) ? $0 : nil }
        }
    }
}

extension Where.Subject {
    init(_ item: ShelfItem) { self.init(id: item.id, title: item.title, category: item.category ?? "", source: item.source ?? "", link: item.link) }
    /// For the rules of groups, which look at neither tags nor days.
    init(_ entry: LocalLibrary.Entry) { self.init(id: entry.id, title: entry.title, category: entry.category, source: entry.source, link: entry.link) }
    init(_ entry: LocalLibrary.Entry, _ state: LocalLibrary.State?) {
        self.init(id: entry.id, title: entry.title, category: entry.category, source: entry.source, link: entry.link, tags: state?.tags ?? [],
                  day: LibraryText.day(Date(timeIntervalSince1970: Double(entry.published ?? entry.updated))))
    }
}

/// Sources that a list shows as one row each, as the groups of Spark 1.0. The person chooses them on this phone.
@MainActor @Observable public final class FoldedSources {
    public private(set) var names = Set<String>()
    /// What the person asked for in words. Only the library of this phone has any.
    public private(set) var rules = [FoldRule]() { didSet { (matchers, known) = (rules.map { ($0, $0.place.matcher()) }, [:]) } }
    public internal(set) var tallies = [String: LocalLibrary.Tally]()
    public nonisolated static let mostRules = 100
    @ObservationIgnored private var matchers = [(rule: FoldRule, fits: @Sendable (Where.Subject) -> Bool)]()
    /// A long list asks for every row whenever it is drawn.
    @ObservationIgnored private var known = [ShelfItem.Key: (facts: [String?], rule: FoldRule?)]()
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let rulesFile: URL?
    /// False while a locked phone keeps the file closed, so that it is never written over.
    @ObservationIgnored private var isLoaded = false

    init(folder: URL?, name: String) {
        file = folder?.appending(path: "Folded").appending(path: name)
        rulesFile = folder?.appending(path: "Folded").appending(path: "rules-" + name)
        load()
    }

    func load() {
        guard !isLoaded, let file, let rulesFile else { return }
        do {
            let data = try Data(contentsOf: file)
            names = (try? JSONDecoder().decode(Set<String>.self, from: data)) ?? []
        } catch CocoaError.fileReadNoSuchFile {} catch { return }
        do {
            let data = try Data(contentsOf: rulesFile)
            rules = (try? JSONDecoder().decode([FoldRule].self, from: data)) ?? []
        } catch CocoaError.fileReadNoSuchFile {} catch { return }
        isLoaded = true
    }

    /// The first rule that this one fits.
    func rule(of item: ShelfItem) -> FoldRule? {
        guard !rules.isEmpty else { return nil }
        let facts = [item.title, item.category, item.source, item.link]
        if let known = known[item.key], known.facts == facts { return known.rule }
        let subject = Where.Subject(item), rule = matchers.first { $0.fits(subject) }?.rule
        known[item.key] = (facts, rule)
        return rule
    }

    /// False when it could not be written down, and then nothing has changed.
    func add(_ rule: FoldRule, at place: Int? = nil) -> Bool {
        load()
        var new = rules.filter { $0.id != rule.id }
        new.insert(rule, at: min(max(0, place ?? new.count), new.count))
        return put(new)
    }

    @discardableResult public func remove(rule id: String) -> Bool {
        load()
        return put(rules.filter { $0.id != id })
    }

    private func put(_ new: [FoldRule]) -> Bool {
        if let rulesFile {
            guard isLoaded else { return false }
            do {
                try FileManager.default.createDirectory(at: rulesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(new).write(to: rulesFile, options: LocalLibrary.options)
            } catch { return false }
        }
        rules = new
        return true
    }

    /// The names of a service that was given up.
    static func erase(in folder: URL?, except identity: ReadingStore.Identity? = nil) {
        guard let folder = folder?.appending(path: "Folded") else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name != identity?.file {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    public func set(_ name: String, _ on: Bool) {
        load()
        guard !name.isEmpty, isLoaded || file == nil else { return }
        if on { names.insert(name) } else { names.remove(name) }
        guard let file, let data = try? JSONEncoder().encode(names) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Only how a list looks, so its loss costs nothing.
        try? data.write(to: file, options: LocalLibrary.options)
    }
}
