import Foundation
import Observation
import SparkCore

/// Where one draft was left.
struct ReadingPlace: Codable, Sendable, Equatable {
    let paragraph: Int
    // Older positions have no reliable denominator.
    var paragraphCount: Int? = nil
    /// Finds the paragraph again after an edit.
    let seal: PassageSeal
}

/// A choice made on this phone and what the service said at that moment.
struct LocalFlag: Codable, Sendable, Equatable {
    let value, was: Bool
    /// When the service took it over. A list that was asked for later knows better.
    var agreed: Date?
    /// It was sent, and perhaps arrived.
    var tried: Bool?
}

/// Words that this phone and the service had in common, and those whose reply may have been lost.
struct Agreement: Codable, Sendable, Equatable {
    var agreed = ""
    var sent: String?

    func knows(_ text: String) -> Bool { agreed == text || sent == text }
}

struct SentPlace: Codable, Sendable, Equatable {
    let section: ReadingSection
    let paragraph: Int
}

public enum ReadingFlag: Sendable { case read, starred, later }

/// What this phone knows about one article.
public struct ReadingRecord: Codable, Sendable, Equatable {
    // Preserve exact milliseconds across disk round trips.
    var personalReading: MacShare.Reading?
    var pendingReading: Bool?
    var readingForMac: MacShare.Reading? {
        if let personalReading, personalReading.isValid { return personalReading }
        guard let part, let moved, moved.timeIntervalSince1970 > 0,
              moved.timeIntervalSinceNow <= 300 else { return nil }
        let legacy = MacShare.Reading(fraction: part, updated: Int64((moved.timeIntervalSince1970 * 1000).rounded()))
        return legacy.isValid ? legacy : nil
    }
    var places = [String: ReadingPlace]()
    public internal(set) var section: ReadingSection?
    /// The number of the service's own reading state when this phone last moved. A higher one means that another device moved later.
    var seen = 0
    public internal(set) var moved: Date?
    /// When the article was last on the screen of this phone long enough to be read. Only this phone knows.
    var stayed: Date?
    var read, starred, later: LocalFlag?
    /// The page of each PDF, by the digest of the file.
    var pages = [String: Int]()
    public internal(set) var highlights = [Highlight]()
    /// Thoughts about the whole article.
    public internal(set) var reflection = ""
    // Older copies of the file have none of these.
    var remark: Agreement?
    /// Highlights taken away here that the service may still have, with the notes it may have for them.
    var removed: [String: [String]]?
    /// The number of the service's personal state when it was last read.
    var version: Int?
    /// The restore of the service that `version` belongs to, if there ever was one.
    var restored: String?
    /// The digest of the text that `seen`, `own` and `reported` belong to. The service counts anew for every text,
    /// but not when an article is only shared.
    var text: String?
    /// The place has not reached the service.
    var unsent: Bool?
    /// The number of the reading state that this phone wrote last.
    var own: Int?
    /// The revision that the article had at that moment.
    var ownRev: Int?
    /// The place this phone reported last.
    var reported: SentPlace?
    /// The places of the drafts and the pages of the files that the service has from this phone.
    var filed: [String: Int]?
    /// The account whose words the thoughts have, in the library of this phone.
    var reflectionOrigin: String?
    /// Notes of paragraphs that are being written and are not on the service yet, by their places.
    var typed: [String: TypedNote]?
    var tagged: ArticleTags?
    /// How much of the text lies above the place where it was left, from 0 to 1.
    public internal(set) var part: Double?

    subscript(flag: ReadingFlag) -> LocalFlag? {
        get { switch flag { case .read: read; case .starred: starred; case .later: later } }
        set { switch flag { case .read: read = newValue; case .starred: starred = newValue; case .later: later = newValue } }
    }

    var flagsWait: Bool { [read, starred, later].contains { $0 != nil && $0?.agreed == nil } }
    var remarkWaits: Bool { reflection != (remark?.agreed ?? "") }
    /// Whether the service has yet to hear of something that a person did here on purpose.
    public var waits: Bool { flagsWait || remarkWaits || tagged?.waits == true || removed?.isEmpty == false || highlights.contains(where: \.waits) }
    /// Also what a person did not do on purpose, such as reading on.
    var isPending: Bool { waits || unsent == true }

    /// Numbers of another text say nothing about this one.
    mutating func belongs(to text: String) {
        guard text != self.text else { return }
        (self.text, seen, own, ownRev, reported) = (text, 0, nil, nil, nil)
    }

    /// The service was set back to an older copy, so what it had taken over may be missing there.
    mutating func startOver() {
        for flag in [ReadingFlag.read, .starred, .later] { self[flag]?.agreed = nil }
        remark = nil
        tagged?.startOver()
        for index in highlights.indices { highlights[index].agreed = nil }
        filed = nil
    }

    /// Notes that no other device can show yet.
    var hasOwnNotes: Bool { remarkWaits || highlights.contains { !$0.isShared } }

    /// Whether the service has some of these notes, also while syncing is off.
    public var isShared: Bool { remark?.agreed.isEmpty == false || highlights.contains(where: \.isShared) }

    public var hasNotes: Bool { !highlights.isEmpty || !reflection.isEmpty }
}

/// The reading state of one person in one space, kept in one file on this phone.
@MainActor @Observable public final class ReadingStore {
    struct Identity: Codable, Equatable {
        let service, workspace, member: String

        /// The address is left out, because a computer changes it with its network.
        var file: String { SparkTransport.fingerprint(Data([service, workspace, member].joined(separator: "\n").utf8)) + ".json" }
    }

    private struct Contents: Codable {
        var version = 1
        let identity: Identity
        var records: [String: ReadingRecord]
        /// Nil until the person was asked, or had nothing to be asked about.
        var syncs: Bool?
        /// The service that all this was agreed with. The names above are only what a service says about itself.
        var place: String?
        /// Another one after every time the person erased everything here.
        var erasure: String?
    }

    /// Set while the file cannot be read or written. What was changed stays in memory and is tried again.
    public private(set) var problem: String?
    /// Moves on with every change that a screen shows. Scrolling does not count.
    public private(set) var stamp = 0

    /// Something beside the records changed what the pages show.
    func touch() { stamp += 1 }

    /// Whether notes and places go to the service. Nil while notes from before syncing wait for an answer.
    public private(set) var syncs: Bool?
    /// Told about every change that a person made on purpose.
    @ObservationIgnored var changed: ((ShelfItem.Key) -> Void)?

    /// Told after the person erased everything here.
    @ObservationIgnored var erased: (() -> Void)?

    /// The library of this phone reads its marks here and has no others, so none may go because a service says the same.
    @ObservationIgnored var standsAlone = false
    @ObservationIgnored private var records = [ShelfItem.Key: ReadingRecord]()
    /// Counts erasures. An answer that was asked for before one must not bring anything back or take anything away.
    @ObservationIgnored private(set) var erasures = 0
    @ObservationIgnored let identity: Identity
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var saving: Task<Void, Never>?

    @ObservationIgnored private var place: String?
    /// Whoever compared the notes with others learns from this that they were erased, also when that was long ago.
    @ObservationIgnored private(set) var erasure: String?
    /// The service that is connected now, and whether this phone was connected with it before this version of Spark.
    @ObservationIgnored private var present: (place: String, isKnown: Bool)?

    /// Another service that calls itself the same gets nothing without a new question, and cannot take anything away.
    func meet(_ place: String, isKnown: Bool) {
        present = (place, isKnown)
        if loaded { compare() }
    }

    private func compare() {
        guard let present, place != present.place else { return }
        if place != nil || !present.isKnown, !records.isEmpty || syncs == true {
            for key in records.keys { records[key]?.startOver() }
            if syncs == true { syncs = nil }
        }
        place = present.place
        dirty = true
        // A start in between must not take the new service for the old one.
        flush()
    }

    init(folder: URL?, identity: Identity) {
        self.identity = identity
        file = folder?.appending(path: identity.file)
        load()
    }

    /// Never writes over a file it could not read: the phone may still be locked, or a newer Spark wrote it.
    @discardableResult private func load() -> Bool {
        guard !loaded else { return true }
        guard let file else { loaded = true; return true }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            loaded = true
            return true
        } catch {
            problem = "这台手机上的笔记和进度暂时读不出来。解锁手机后再试。"
            return false
        }
        guard let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.version == 1, contents.identity == identity else {
            problem = "这台手机上的笔记和进度读不出来，文件已原样保留。请更新 Spark 后再试。"
            return false
        }
        (syncs, place, erasure) = (contents.syncs, contents.place, contents.erasure)
        for (name, record) in contents.records { if let key = ShelfItem.Key(name: name) { records[key] = record } }
        loaded = true
        problem = nil
        stamp += 1
        compare()
        return true
    }

    public func record(_ key: ShelfItem.Key) -> ReadingRecord {
        _ = stamp
        return records[key] ?? ReadingRecord()
    }

    var all: [ShelfItem.Key: ReadingRecord] {
        _ = stamp
        return records
    }

    /// Tries again what failed while the phone was locked.
    public func refresh() {
        load()
        if dirty { flush() }
    }

    public var isEmpty: Bool { all.isEmpty }
    public var noted: Int { all.values.filter(\.hasNotes).count }

    /// False when nothing was changed because the earlier state could not be read.
    /// `tells` is false for what the service said itself.
    @discardableResult func change(_ key: ShelfItem.Key, shows: Bool = true, tells: Bool = true, _ edit: (inout ReadingRecord) -> Void) -> Bool {
        // What a list of this phone shows of a service has its notes and choices in the store of that service.
        guard !key.isAway, load() else { return false }
        let old = records[key] ?? ReadingRecord()
        var new = old
        edit(&new)
        guard new != old else { return true }
        records[key] = new == ReadingRecord() ? nil : new
        dirty = true
        if shows { stamp += 1 }
        saveSoon()
        // In the library of this phone nothing waits once the last tag or the thoughts are gone, and a service still has them.
        if shows, tells, new.waits || new.tags != old.tags || new.reflection != old.reflection { changed?(key) }
        return true
    }

    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.flush()
        }
    }

    public func setSyncs(_ on: Bool) {
        guard load(), syncs != on else { return }
        syncs = on
        dirty = true
        saveSoon()
    }

    func set(_ flag: ReadingFlag, _ on: Bool, of item: ShelfItem) {
        let service = switch flag { case .read: item.read; case .starred: item.starred; case .later: item.later }
        change(item.key) {
            // What the service took over is what it says now.
            let was = $0[flag].map { $0.agreed == nil ? $0.was : $0.value } ?? service ?? false
            // Taking back 已读 is remembered, or the end of the text would set it again.
            // So is what may have reached the service.
            let tried = $0[flag]?.agreed == nil ? $0[flag]?.tried : nil
            $0[flag] = on == was && flag != .read && tried != true && !(standsAlone && on) ? nil : LocalFlag(value: on, was: was, tried: tried)
        }
    }

    /// Writes at once, before the phone is locked or the app is put away.
    public func flush() {
        saving?.cancel()
        saving = nil
        guard load(), dirty else { return }
        guard let file else { dirty = false; return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let named = Dictionary(uniqueKeysWithValues: records.map { ($0.key.name, $0.value) })
            try JSONEncoder().encode(Contents(identity: identity, records: named, syncs: syncs, place: place, erasure: erasure)).write(to: file, options: Self.options)
            dirty = false
            problem = nil
        } catch {
            problem = "笔记和进度没有存进这台手机。请检查剩余空间，先不要关闭 Spark。"
        }
    }

    /// The quoted words leave with the access to the text. The person's own notes stay.
    func dropQuotes(_ key: ShelfItem.Key? = nil) {
        for (each, record) in records where (key == nil || key == each) && record.highlights.contains(where: { $0.quote != nil }) {
            change(each) { for index in $0.highlights.indices { $0.highlights[index].quote = nil } }
        }
    }

    /// The same for everyone whose access ended while nobody was connected, which leaves only their files.
    static func dropQuotes(in folder: URL?, except current: Identity? = nil) {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files {
            guard let data = try? Data(contentsOf: file), let contents = try? JSONDecoder().decode(Contents.self, from: data),
                  contents.identity != current, file.lastPathComponent == contents.identity.file else { continue }
            let store = ReadingStore(folder: folder, identity: contents.identity)
            store.dropQuotes()
            store.flush()
        }
    }

    private static var options: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        .atomic
        #endif
    }

    /// Everything this phone knows about this person's reading here.
    public func erase() {
        saving?.cancel()
        saving = nil
        let mark = UUID().uuidString
        if let file, FileManager.default.fileExists(atPath: file.path) {
            // In one step, so that nobody can take the empty list for notes that were taken away one by one.
            do {
                try JSONEncoder().encode(Contents(identity: identity, records: [:], syncs: syncs, place: place, erasure: mark)).write(to: file, options: Self.options)
            } catch {
                problem = "没有删掉这台手机上的笔记和进度，请重试。"
                return
            }
        }
        (records, loaded, dirty, problem, erasure) = ([:], true, false, nil, mark)
        erasures += 1
        stamp += 1
        dirty = true
        saveSoon()
        erased?()
    }
}

extension ShelfItem.Key {
    /// The same article in the lists of this phone, and as the service itself names it.
    public var away: Self { .init(kind: kind, id: id, isAway: true) }
    public var there: Self { .init(kind: kind, id: id) }

    private static let prefix = "away/"
    /// No article of this phone has a stroke in its name.
    var name: String { (isAway ? Self.prefix : "") + kind.rawValue + "/" + id }

    /// From the names that the library gives to its rows, which are those of its articles and of what lies away.
    init(listed name: String) {
        if name.hasPrefix(Self.prefix), let key = Self(name: String(name.dropFirst(Self.prefix.count))) { self = key.away } else { self.init(kind: .doc, id: name) }
    }


    init?(name: String) {
        let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = ResourceKind(rawValue: parts[0]) else { return nil }
        self.init(kind: kind, id: parts[1])
    }
}

extension ReadingRecord {
    /// A missing or obsolete paragraph count is not evidence that a book was finished.
    public var readingFraction: Double? {
        guard let section, let saved = places[section.rawValue], saved.paragraph > 0,
              let count = saved.paragraphCount, count > saved.paragraph else { return nil }
        return min(0.99, max(0.01, Double(saved.paragraph) / Double(count)))
    }
}
