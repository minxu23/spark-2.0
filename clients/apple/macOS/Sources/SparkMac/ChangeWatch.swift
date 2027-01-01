import Foundation
import SparkCore

/// Looks at new material when the directory tells of it, whether or not a page is open. It calls no model and no network.
@MainActor @Observable final class ChangeWatch {
    struct Judgement: Identifiable, Sendable {
        let source: String
        let proposal: SparkBrain.Proposal
        var id: String { proposal.id }
    }

    /// What is new for a followed name.
    private(set) var state = Noteworthy()
    /// What may change a judgement of the person's own research.
    private(set) var judgements = [Judgement]()
    private(set) var problem = ""

    let location: LibraryLocation
    private let defaults: UserDefaults
    private let file: URL
    private var running: Task<Void, Never>?

    init(_ location: LibraryLocation, defaults: UserDefaults, root: URL = MaterialShelf.own) {
        (self.location, self.defaults) = (location, defaults)
        file = MaterialShelf.file("Noteworthy", location, root).deletingPathExtension().appendingPathExtension("json")
        if let bytes = try? Data(contentsOf: file), let known = try? JSONDecoder().decode(Noteworthy.self, from: bytes) { state = known }
    }

    var scope: SparkBrain.Scope { BrainSubjectSettings.personal(location) }
    private func tracking(_ name: String) -> SparkBrain.Tracking? {
        defaults.data(forKey: name + scope.space).flatMap { try? JSONDecoder().decode(SparkBrain.Tracking.self, from: $0) }.flatMap { $0.scope == scope ? $0 : nil }
    }
    /// The names a person follows, as `BrainWatchList` keeps them.
    private var watches: SparkBrain.Tracking? { tracking("Spark.Brain.Watches.") }
    private var decided: SparkBrain.Tracking { tracking("Spark.Brain.Today.") ?? .init(scope: scope) }
    private var follows: Set<String> { watches.map { $0.follows.subtracting($0.paused) } ?? [] }

    // MARK: What is shown

    func items(hidden: Set<String>, at now: Date = .now) -> [Noteworthy.Item] { state.due(at: now, follows: follows).filter { !hidden.contains($0.local) } }
    func openJudgements(hidden: Set<String>, at now: Date = .now) -> [Judgement] {
        let decided = decided
        return judgements.filter { !hidden.contains($0.source) && !decided.read.contains($0.id) && !decided.confirmed.contains($0.id) && (decided.later[$0.id] ?? .distantPast) <= now }
    }
    /// The names whose day to look at them again has come.
    func due(at now: Date = .now) -> [String] {
        guard let watches else { return [] }
        return watches.deadlines.filter { $0.value <= now && watches.follows.contains($0.key) && !watches.paused.contains($0.key) }.keys.sorted()
    }

    // MARK: What a person decides

    func finish(_ item: Noteworthy.Item) { state.finish(item.id); save() }
    func postpone(_ item: Noteworthy.Item, until date: Date) { state.postpone(item.id, until: date); save() }
    func decide(_ judgement: Judgement, postpone date: Date? = nil) {
        var decided = decided
        decided.acknowledge(judgement.id, postpone: date)
        guard let bytes = try? JSONEncoder().encode(decided) else { return }
        defaults.set(bytes, forKey: "Spark.Brain.Today." + scope.space)
        // The list itself did not change, only what of it is shown.
        judgements = judgements
    }
    func finish(due topic: String) {
        guard var watches else { return }
        watches.deadlines[topic] = nil
        guard let bytes = try? JSONEncoder().encode(watches) else { return }
        defaults.set(bytes, forKey: "Spark.Brain.Watches." + scope.space)
        judgements = judgements
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(state).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            problem = ""
        } catch { problem = "关注记录没有保存，请检查磁盘空间。" }
    }

    // MARK: Looking

    /// `recent` are the latest articles, which are looked at when it is not known what changed.
    func check(_ shelf: MaterialShelf, recent: [String], hidden: Set<String>) async {
        let before = running
        before?.cancel()
        let task = Task {
            await before?.value
            guard !Task.isCancelled else { return }
            await look(shelf, recent: recent, hidden: hidden)
        }
        running = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func look(_ shelf: MaterialShelf, recent: [String], hidden: Set<String>) async {
        let cursor = state.cursor, names = follows, subjects = try? BrainSubjectSettings(scope: scope, defaults: defaults).load(), location = location, space = scope.space
        let work = Task.detached(priority: .utility) { () throws -> (changes: [MaterialChange], next: MaterialCursor, found: [String: Noteworthy.Candidate], judgements: [Judgement]) in
            var changes = [MaterialChange](), place = cursor, next: MaterialCursor
            repeat {
                let page = try shelf.directory.changes(after: place)
                changes += page.changes
                (next, place) = (page.next, page.hasMore ? page.next : nil)
                try Task.checkCancellation()
            } while place != nil
            let articles = MaterialShelf.identities(shelf.library.articles)
            var found = [String: Noteworthy.Candidate]()
            for id in Set(changes.filter { $0.kind == .added }.map(\.material)) {
                guard let article = articles[id], !hidden.contains(article.id) else { continue }
                let material = ReviewScope.Material(article, localLibrary: true)
                guard material.permission != .readOnly, !material.withheld else { continue }
                found[id] = .init(id: id, local: article.id, title: article.title, revision: material.evidenceSource.revision, origin: ResearchCarrier.identity(article),
                                  topics: Self.topics(article, names: names, subjects: subjects))
            }
            try Task.checkCancellation()
            let touched = changes.filter { $0.kind != .removed }.compactMap { articles[$0.material]?.id }
            return (changes, next, found, try await Self.judge(location, space: space, ids: Set(touched).union(recent), hidden: hidden))
        }
        do {
            let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            judgements = result.judgements
            // With the place in one file: a change that was looked at is never looked at again, and none is passed over.
            guard result.next != cursor else { return }
            state.take(result.changes) { result.found[$0] }
            state.cursor = result.next
            save()
        } catch is CancellationError {} catch { problem = "核对没有完成，请检查本机资料库和研究档案。" }
    }

    nonisolated private static func topics(_ article: Article, names: Set<String>, subjects: SparkBrain.Subjects?) -> Set<String> {
        guard !names.isEmpty else { return [] }
        let known = names.union(subjects?.aliases.map(\.name) ?? [])
        let terms = known.filter { name in
            article.title.localizedCaseInsensitiveContains(name) || article.sections.contains { $0.localizedCaseInsensitiveContains(name) }
        }
        let key = ResearchArchive.fingerprint("watch", [article.id])
        guard let subjects else { return terms.intersection(names) }
        let given = subjects.topics(for: key, terms: Array(terms), on: .now)
        return (subjects.corrections[key] == nil ? given.union(terms) : given).intersection(names)
    }

    /// The same questions that the page asked until now, for all that changed instead of the latest forty.
    nonisolated private static func judge(_ location: LibraryLocation, space: String, ids: Set<String>, hidden: Set<String>) async throws -> [Judgement] {
        let folder = try ResearchFiles.folder(location)
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let tracked = try BrainEditions.baselines(ResearchArchive.load(in: folder), folder: folder)
        guard !tracked.isEmpty else { return [] }
        let index = BrainPersistentIndex(folder: folder)
        let window = try await ids.union(index.pendingDocuments(scopeSpace: space, archiveIDs: Set(tracked.map(\.id)))).subtracting(hidden)
        func read(_ ids: Set<String>) -> [Article] { ids.sorted().compactMap { LocalLibrary.researchNote($0, at: location) } }
        let recent = read(window), needed = Set(tracked.flatMap { $0.inputs?.ids ?? [] }).subtracting(window).subtracting(hidden), originals = read(needed)
        let report = try await BrainAutoMonitor.run(scopeSpace: space, articles: recent, hidden: hidden, baselines: tracked, index: index, originals: originals,
                                                    missing: window.union(needed).subtracting((recent + originals).map(\.id)))
        return report.proposals.map { one in
            Judgement(source: one.sourceID, proposal: .init(id: one.id, document: one.document, revision: one.revision, report: one.report, direct: Set(one.direct),
                                                            dependent: Set(one.dependent), reason: one.reason, changedCitation: one.changedCitation))
        }
    }
}

extension Workspace {
    /// Articles that the person folded away.
    var foldedIDs: Set<String> { Set(jobs?.organization.entries.compactMap { $0.value.folded ? $0.key : nil } ?? []) }

    func watchChanges(_ shelf: MaterialShelf) async {
        guard let watch, watch.location == shelf.library.location else { return }
        let recent = shelf.library.articles.filter { !["报告", "随手记", "简报"].contains($0.kind) && !$0.isAbout }
            .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }.prefix(40).map(\.id)
        await watch.check(shelf, recent: recent, hidden: foldedIDs)
    }
}
