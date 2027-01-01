import Foundation
import SparkMobile

/// The step from a library to the one that the migration tool made of it. That tool knows which file became which article, and
/// `spark_delta links` writes this down. Whoever makes the step lays the list into the folder of `PersonalStore`.
///
/// With it the new library begins with everything that Spark keeps beside the files: what was read and marked, subscriptions,
/// the order of the shelf, and what the phones have. Without it a phone would get every article a second time. The old library
/// and everything that belongs to it stay as they are, so the way back is to open it again.
struct LibraryMove: Codable {
    static let file = "library-links.json", done = "library-links-done.json", kept = "library-move.json"
    /// So many files without an article are rather a list that was made too early.
    static let most = 10

    let version: Int
    /// The folders of both libraries. The paths below go from them.
    let from, to: String
    /// The number of the article that each text of the old library became.
    let numbers: [String: String]
    /// Where the other files went.
    let files: [String: [String]]
    /// Texts that the tool knows and that have no article, because it was deleted in the new library or the text waits for a decision.
    let skipped: [String]

    struct Report: Codable, Equatable {
        var articles = 0, rows = 0
        /// Texts of the old library that no article was made of.
        var left = [String]()
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ words: String) { errorDescription = words }
    }

    /// Nil when there is no list for this library. Throws before anything is written when the list does not fit.
    @MainActor @discardableResult
    static func carry(to library: LocalLibrary, from open: LibraryLocation?, defaults: UserDefaults, store: PersonalStore) throws -> Report? {
        let new = library.location
        let place = store.folder.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: place.path) else { return nil }
        let saved = defaults.data(forKey: LibrarySession.key).flatMap { try? JSONDecoder().decode(LibraryLocation.self, from: $0) }
        // Only a step from one library to another is held up. The library that is in use always opens.
        guard let current = open ?? saved, current != new else { return nil }
        struct Head: Decodable { let version: Int, to: String }
        guard let data = try? Data(contentsOf: place), let head = try? JSONDecoder().decode(Head.self, from: data) else { throw Failure("新旧对照表读不出来，没有切换。请重新生成，或把它移走。") }
        guard real(head.to) == new.folder.path else { return nil }
        guard head.version == 1 else { throw Failure("这份新旧对照表来自更新的迁移工具，请先更新 Spark。") }
        guard let move = try? JSONDecoder().decode(Self.self, from: data) else { throw Failure("新旧对照表读不出来，没有切换。请重新生成，或把它移走。") }
        let base = real(move.from)
        guard let old = [open, saved].compactMap({ $0 }).first(where: { $0 != new && ($0.folder.path == base || $0.folder.path.hasPrefix(base + "/")) }),
              try LibraryLocation(old.folder) == old else { throw Failure("请先打开旧资料库，再切换到新库，这样阅读记录和手机同步才能接上。") }

        // The paths as Spark has them, which go from the folder that was open.
        let inside = old.folder.path == base ? "" : old.folder.path.dropFirst(base.count + 1) + "/"
        func relative<Value>(_ all: [String: Value]) -> [String: Value] {
            Dictionary(uniqueKeysWithValues: all.compactMap { path, value in path.hasPrefix(inside) ? (String(path.dropFirst(inside.count)), value) : nil })
        }
        let numbers = relative(move.numbers), files = relative(move.files), skipped = Set(relative(Dictionary(move.skipped.map { ($0, true) }) { one, _ in one }).keys)
        let there = Set(library.articles.compactMap(\.sparkID)), wanted = Set(numbers.values)
        guard !wanted.isEmpty, wanted.intersection(there).count * 10 >= wanted.count * 9 else { throw Failure("新旧对照表和这个资料库对不上，没有切换。请重新生成对照表。") }

        // An earlier attempt may have been cut short. What it wrote is written again.
        let mark = mark(new), token = LibraryWriter.hash(old.readingStorageID)
        let isAgain = defaults.string(forKey: mark) == token
        let ledgerName = PersonalCatalog.name(new)
        let ledger = try store.read(PersonalLedger.self, PersonalCatalog.name(old))
        if !isAgain {
            guard !ReadingJournal.isUsed(new, defaults: defaults) else { throw Failure("新库里已经有阅读记录，没有自动合并。旧库照常可用。") }
            let known = try store.read(PersonalLedger.self, ledgerName)
            guard known == nil || known?.rows.isEmpty == true else { throw Failure("新库已经和手机同步过，没有自动合并。旧库照常可用。") }
            let feeds = defaults.data(forKey: areas[0] + LibraryWriter.hash(new.storageID)).flatMap { try? JSONDecoder().decode([Subscription].self, from: $0) }
            guard feeds == nil || feeds?.isEmpty == true else { throw Failure("新库里已经有订阅，没有自动合并。旧库照常可用。") }
        }
        let trial = try ReadingJournal.carry(old, to: new, numbers: numbers, files: files, defaults: defaults, isTrial: true)
        let left = trial.left.filter { !skipped.contains($0) && FileManager.default.fileExists(atPath: old.folder.appendingPathComponent($0).path) }
        guard left.count <= most else { throw Failure("旧库还有\(left.count)篇没有补进新库，没有切换。请先用迁移工具补齐，再重新生成对照表。") }

        defaults.set(token, forKey: mark)
        // The phones last. Should it end before, they find no record and nothing is compared with half of one.
        _ = try ReadingJournal.carry(old, to: new, numbers: numbers, files: files, defaults: defaults, isTrial: false)
        for area in areas {
            let source = area + LibraryWriter.hash(old.storageID), target = area + LibraryWriter.hash(new.storageID)
            for (name, value) in defaults.dictionaryRepresentation() where name == source || name.hasPrefix(source + ".") {
                defaults.set(value, forKey: target + name.dropFirst(source.count))
            }
        }
        SyncReceipts.follow(old, to: new, defaults: defaults)
        try SubscriptionHistory.bring(old, to: new, store: store)
        // The vault is not part of a migration and stays where it is.
        let vault = "spark2.vault."
        if defaults.object(forKey: vault + new.storageID) == nil {
            let place = defaults.string(forKey: vault + old.storageID) ?? old.folder.path
            if VaultBox(near: URL(fileURLWithPath: place, isDirectory: true)) != nil { defaults.set(place, forKey: vault + new.storageID) }
        }
        if let ledger { try store.write(ledger.moved(numbers, primary: trial.primary), ledgerName) }
        let report = Report(articles: trial.primary.count, rows: ledger?.rows.count ?? 0, left: left)
        try store.write(report, kept)
        guard rename(store.folder.appendingPathComponent(file).path, store.folder.appendingPathComponent(done).path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        // From now on the new library has records of its own, and nothing may write over them.
        defaults.removeObject(forKey: mark)
        return report
    }

    private static let areas = ["spark2.subscriptions.", "spark2.shelf."]

    /// There while a step is being made.
    static func mark(_ new: LibraryLocation) -> String { "spark2.move." + LibraryWriter.hash(new.readingStorageID) }

    private static func real(_ path: String) -> String {
        guard let place = realpath(path, nil) else { return path }
        defer { free(place) }
        return String(cString: place)
    }
}
