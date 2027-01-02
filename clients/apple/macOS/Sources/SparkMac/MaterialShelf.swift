import CryptoKit
import Foundation
import SparkCore

/// The open library as 复盘 sees it, beside the directory of its material and the second copy of the reading records.
struct MaterialShelf: MaterialLibrary {
    let library: LocalLibrary
    let directory: MaterialDirectory

    init(_ library: LocalLibrary, root: URL = Self.own) {
        self.library = library
        directory = MaterialDirectory(Self.file("Materials", library.location, root))
    }

    /// Each copy of the app has its own, so that a test copy never writes into the files of the real one. Outside of the library,
    /// where iCloud would copy a database in the middle of a change.
    static let own = URL.applicationSupportDirectory.appendingPathComponent("SparkMac", isDirectory: true)

    static func file(_ area: String, _ location: LibraryLocation, _ root: URL) -> URL {
        root.appendingPathComponent(area, isDirectory: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true)
            .appendingPathComponent(LibraryWriter.hash(location.readingStorageID) + ".sqlite3")
    }

    // MARK: The directory

    /// The names that research knows the articles by. Two files with the same number have none in common.
    static func identities(_ articles: [Article]) -> [String: Article] {
        let shared = Dictionary(grouping: articles, by: { $0.sparkID ?? $0.id })
        return shared.reduce(into: [:]) { result, one in
            if one.value.count == 1 { result[one.key] = one.value[0] } else { for article in one.value { result[article.id] = article } }
        }
    }

    private static func material(_ id: String, _ article: Article) -> Material {
        let scope = ReviewScope.Material(article, localLibrary: true)
        let permission: MaterialPermission = switch scope.permission { case .modelAllowed: .cloudModel; case .localOnly: .localOnly; case .readOnly: .readOnly }
        return Material(id: id, local: article.id, title: article.title, kind: article.kind, materialClass: article.meta.materialClass, paths: scope.paths,
                        permission: permission,
                        health: scope.withheld ? .withheld : scope.restricted ? .limited : .normal, revision: scope.evidenceSource.revision)
    }

    /// Everything that `material` depends on, without working through the text.
    private func stamp(_ id: String, _ article: Article) -> String {
        // Goes up when `material` answers something else for the same file.
        var hash = SHA256()
        func add(_ text: String) { hash.update(data: Data((text + "\u{0}").utf8)) }
        for part in ["1", id, article.id, article.title, article.kind, article.meta.materialClass ?? "", String(article.sections.count)] { add(part) }
        for document in article.documents {
            add(document.path)
            if let digest = library.records[document.path]?.digest { hash.update(data: Data(digest)) } else { add(document.markdown) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Brings the directory up to the library. Only what is new or different is worked through.
    @discardableResult func update() throws -> [MaterialChange] {
        let known = try directory.entries()
        let entries = try Self.identities(library.articles).map { id, article in
            try Task.checkCancellation()
            let stamp = stamp(id, article)
            if let entry = known[article.id], entry.stamp == stamp { return entry }
            return MaterialDirectory.Entry(Self.material(id, article), stamp: stamp)
        }
        try Task.checkCancellation()
        return try directory.update(entries)
    }

    // MARK: What research may ask

    func paragraphs(of material: String, revision: String) async throws -> [String]? {
        guard let article = Self.identities(library.articles)[material] else { return nil }
        let now = Self.material(material, article)
        guard now.isOpen, now.revision == revision, !article.documents.isEmpty else { return nil }
        // The library was read a while ago. What lies on the disk has to be the same still.
        for document in article.documents {
            guard let record = library.records[document.path], let text = try? LibraryWriter.latest(library.location, path: document.path),
                  Array(SHA256.hash(data: Data(text.utf8))) == Array(record.digest) else { return nil }
        }
        return article.sections
    }

    func changes(after cursor: MaterialCursor?, limit: Int) async throws -> MaterialChanges { try directory.changes(after: cursor, limit: limit) }

    /// Puts the result on the shelf as a file of its own. A second attempt finds the first one.
    func add(_ result: MaterialResult) async throws -> String {
        let id = result.id.uuidString.lowercased()
        if library.articles.contains(where: { $0.sparkID == id }) { return id }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func line(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        let date = Date(timeIntervalSince1970: Double(result.at))
        let title = result.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        let text = """
            ---
            spark_id: \(id)
            title: \(try line(title))
            kind: "报告"
            source: "Spark Brain"
            资料分类: "专题研究"
            model: \(try line(result.model))
            spark_sources: \(try line(result.sources))
            ---

            # \(title)

            \(result.markdown)

            """
        let stem = LibraryWriter.datedArchiveStem(title, day: LibraryWriter.dayStamp(date), category: "报告")
        let folder = library.prefix + "报告/专题研究/"
        // One written by an earlier build, with a piece of its number in the name.
        let former = folder + Subscription.fitArchiveName(stem, bytes: 243) + "_" + id.prefix(8) + ".md"
        if (try? MarkdownIdentity(LibraryWriter.latest(library.location, path: former)).id) == id { return id }
        for path in DistinctName.candidates(folder + stem, time: date, identity: id) {
            if try LibraryWriter.write(library.location, path: path, text: text, deduplicate: true) { return id }
            // The first attempt got through, or somebody else's file has the name.
            if (try? MarkdownIdentity(LibraryWriter.latest(library.location, path: path)).id) == id { return id }
        }
        throw DistinctName.taken()
    }
}

extension ReadingJournal {
    /// Everything that is kept about one library, as bytes by name.
    static func records(_ location: LibraryLocation, defaults: UserDefaults) throws -> [String: Data] {
        let key = ReadingJournal(location, defaults: nil).key
        var records = [String: Data]()
        for (name, value) in defaults.dictionaryRepresentation() where name == key || name.hasPrefix(key + ".") {
            let suffix = String(name.dropFirst(key.count))
            if let bytes = value as? Data { records[suffix] = bytes } else {
                // The same bytes for the same values, whatever the order of a dictionary.
                records[suffix] = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])
            }
        }
        records[".bindings"] = try BindingFiles(defaults).read(key)
        return records
    }
}

extension Workspace {
    /// Runs beside the window after a library was opened or read again. Nothing waits for it, and the app goes on without it when it fails.
    func recordMaterial(root: URL? = nil) {
        guard let local, let defaults = journal?.preferences, root != nil || defaults === UserDefaults.standard && !MediaWindowCheck.requested else { return }
        let before = recording
        before?.cancel()
        recording = Task {
            // Two at once would answer each other's list with changes.
            await before?.value
            // Spark often reads the library several times in a row.
            if root == nil { try? await Task.sleep(for: .seconds(3)) }
            guard !Task.isCancelled else { return }
            let place = root ?? MaterialShelf.own, records = try? ReadingJournal.records(local.location, defaults: defaults)
            let work = Task.detached(priority: .utility) { () -> Bool in
                var isCurrent = false
                do { try MaterialShelf(local, root: place).update(); isCurrent = true } catch is CancellationError {} catch { NSLog("Spark material directory: %@", "\(error)") }
                guard let records else { return isCurrent }
                do { try RecordMirror(MaterialShelf.file("Records", local.location, place)).follow(records) } catch { NSLog("Spark record mirror: %@", "\(error)") }
                return isCurrent
            }
            let isCurrent = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if isCurrent, !Task.isCancelled { await watchChanges(MaterialShelf(local, root: place)) }
        }
    }
}
