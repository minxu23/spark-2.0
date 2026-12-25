import CryptoKit
import Foundation
import Observation
import SparkCore

/// 「保险箱」: articles that the person locked away in Spark 1.0, on this device for reading only.
///
/// The files stay encrypted as 1.0 wrote them. The key and the opened texts are only in memory and go when the vault is
/// locked. Nothing of it reaches the library, the search, a model or a service.
@MainActor @Observable public final class Vault {
    /// Words for the person.
    public struct Problem: LocalizedError, Equatable {
        let words: String
        init(_ words: String) { self.words = words }
        public var errorDescription: String? { words }
    }

    public struct Item: Sendable, Identifiable, Hashable {
        /// The name of its file.
        public let id: String
        public let title, source, date, kind: String
        /// Another copy, which synchronizing in 1.0 left.
        public let isCopy: Bool
        /// Why it cannot be opened.
        public let problem: String?
        let added: String
    }

    /// How long Spark may be out of sight before the vault is locked, and how long it stays open with none of its pages in front.
    static let away = Duration.seconds(60), idle = Duration.seconds(600)
    static let mostFiles = 5_000, mostBytes = 4_000_000_000

    /// False until the folder was looked at.
    public private(set) var isLoaded = false
    /// How many articles it holds. Nil without a vault on this device.
    public private(set) var count: Int?
    public private(set) var isOpen = false
    /// Nil until all titles were read.
    public private(set) var items: [Item]?
    /// How many files were brought or titles were read so far.
    public private(set) var progress = (done: 0, all: 0)
    public private(set) var isBringing = false
    public private(set) var isUnlocking = false
    public private(set) var isRemoving = false
    public var isBusy: Bool { isBringing || isUnlocking || isRemoving }
    /// Why the last step did not work.
    public private(set) var problem: String?
    /// Spark is not in front, so its pages hide what they show.
    public private(set) var isCovered = false

    @ObservationIgnored private let folder: VaultFolder
    @ObservationIgnored private let weakest: Int
    @ObservationIgnored private let now: () -> Date
    /// Goes on while the device sleeps, and nobody can turn it back.
    @ObservationIgnored private let clock: () -> ContinuousClock.Instant
    @ObservationIgnored private var key: SymmetricKey?
    @ObservationIgnored private var left: ContinuousClock.Instant?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var mending: Task<Void, Never>?
    @ObservationIgnored private var source: (any VaultSource)?
    /// The pages in front that show it.
    @ObservationIgnored private var viewers = Set<UUID>()
    /// Counts how often it was locked, so that an answer from before cannot open it again.
    @ObservationIgnored private var round = 0

    public convenience init(_ root: URL) { self.init(root, weakest: VaultFormat.weakest) }

    init(_ root: URL, weakest: Int, now: @escaping () -> Date = { Date() }, clock: @escaping () -> ContinuousClock.Instant = { .now }) {
        (folder, self.weakest, self.now, self.clock) = (VaultFolder(root: root), weakest, now, clock)
    }

    private static func disk<T: Sendable>(_ run: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try autoreleasepool { try run() } }.value
    }

    /// Once, before anything else is written there.
    private func mend() async {
        let task = mending ?? Task { [folder] in _ = try? await Self.disk { folder.mend() } }
        mending = task
        await task.value
    }

    public func look() async {
        await mend()
        let found = try? await Self.disk { [folder] in folder.names()?.count }
        (count, isLoaded) = (found ?? nil, true)
        if count == nil, isOpen { lock() }
    }

    // MARK: Bringing it here

    /// Copies the encrypted files. What was there before is replaced only when all of the new ones are here.
    @discardableResult public func bring(_ source: any VaultSource) async -> Bool {
        guard !isBusy, !isOpen else { return false }
        (isBringing, self.source, problem, progress) = (true, source, nil, (0, 0))
        defer { (isBringing, self.source) = (false, nil) }
        await mend()
        let folder = folder, weakest = weakest
        do {
            let making = try await Self.disk { try folder.begin() }
            do {
                let names = try await Self.disk { try source.names() }.filter { $0 == VaultFormat.header || VaultFormat.id(of: $0) != nil }
                guard names.count <= Self.mostFiles else { throw Problem("文件太多，最多 \(Self.mostFiles) 个。") }
                guard names.count > 1 else { throw Problem("这个保险箱里没有文章。") }
                progress.all = names.count
                var bytes = 0
                // The header first, so that a vault that can never be opened costs no waiting.
                for name in names.sorted(by: { ($0 == VaultFormat.header ? 0 : 1, $0) < ($1 == VaultFormat.header ? 0 : 1, $1) }) {
                    try goOn()
                    bytes += try await Self.disk { try folder.copy(name, from: source, into: making, weakest: weakest) }
                    guard bytes <= Self.mostBytes else { throw Problem("这些文件合计太大，没有放进来。") }
                    progress.done += 1
                }
                try goOn()
                try await Self.disk { try folder.take(making) }
            } catch {
                _ = try? await Self.disk { folder.drop(making) }
                throw error
            }
        } catch {
            if self.source == nil { return false }
            problem = switch error {
            case let known as Problem: known.words
            case let known as VaultIssue: known == .newer ? "这个保险箱由更新版本的 Spark 写入，当前版本打不开，没有放进来。" : "保险箱的 .vault.json 已损坏，没有放进来。"
            default: "没有放进来。放的时候请不要锁屏，并检查剩余空间；文件在 iCloud 里的，请联网后再试一次。"
            }
            return false
        }
        await look()
        return true
    }

    private func goOn() throws { if source == nil { throw CancellationError() } }

    /// Ends the copying. What was there before stays.
    public func stopBringing() {
        source?.cancel()
        source = nil
    }

    /// Takes the copy from this device. The vault of 1.0 stays as it is.
    public func remove() async {
        guard !isBusy else { return }
        lock()
        (isRemoving, problem) = (true, nil)
        defer { isRemoving = false }
        await mend()
        do { try await Self.disk { [folder] in try folder.remove() } } catch { problem = "没有移除，请再试一次。" }
        await look()
    }

    // MARK: Opening

    /// Seconds that wrong passwords in a row cost: nothing at first, then half a minute, doubled up to ten. As in 1.0.
    static func cost(_ wrong: Int) -> Int { wrong < 5 ? 0 : min(600, 30 << min(wrong - 5, 5)) }
    private static func words(_ seconds: Int) -> String { "请 \(seconds >= 60 ? "\((seconds + 59) / 60) 分钟" : "\(seconds) 秒")后再试。" }

    // A clock that was turned back makes nobody wait longer than this number of tries costs.
    private func wait(_ tries: VaultFolder.Tries) -> Int { min(max(0, tries.until - Int(now().timeIntervalSince1970)), Self.cost(tries.wrong)) }

    @discardableResult public func unlock(_ password: String) async -> Bool {
        // Set before anything waits, so that two taps are one try.
        guard count != nil, !isOpen, !isBusy, !password.isEmpty else { return false }
        (isUnlocking, problem) = (true, nil)
        defer { isUnlocking = false }
        let mine = round, folder = folder, weakest = weakest
        let tries = (try? await Self.disk { folder.tries() }) ?? .init(), waits = wait(tries)
        guard waits == 0 else {
            problem = "输错次数太多，" + Self.words(waits)
            return false
        }
        do {
            let found = try await Self.disk { try VaultFormat.unlock(folder.header(), password, weakest: weakest) }
            _ = try? await Self.disk { folder.keep(.init()) }
            // It was locked meanwhile.
            guard mine == round else { return false }
            open(found)
            return true
        } catch VaultIssue.wrongPassword {
            let wrong = min(tries.wrong + 1, 1000), cost = Self.cost(wrong)
            let new = VaultFolder.Tries(wrong: wrong, until: Int(now().timeIntervalSince1970) + cost)
            _ = try? await Self.disk { folder.keep(new) }
            if mine == round { problem = cost > 0 ? "密码不对。" + Self.words(cost) : "密码不对。可以点眼睛图标，看看输入的是什么。" }
        } catch {
            if mine == round { problem = error is VaultIssue ? error.localizedDescription : "保险箱的文件读不出来。" }
        }
        return false
    }

    public enum Fit: Sendable { case opened, wrong, untried }

    /// Opens it with the key that the device kept behind a face or a finger.
    @discardableResult public func unlock(key data: Data) async -> Fit {
        guard count != nil, !isOpen, !isBusy else { return .untried }
        (isUnlocking, problem) = (true, nil)
        defer { isUnlocking = false }
        let mine = round, folder = folder, key = SymmetricKey(data: data)
        let fit = (try? await Self.disk { folder.fit(key) }) ?? .untried
        guard mine == round else { return .untried }
        if fit == .opened { open(key) }
        return fit
    }

    /// For keeping behind a face or a finger. Nil while it is locked.
    public var copyOfKey: Data? { key.map { $0.withUnsafeBytes { Data($0) } } }

    private func open(_ new: SymmetricKey) {
        (key, isOpen, problem, items, progress) = (new, true, nil, nil, (0, count ?? 0))
        rest()
        let mine = round, folder = folder
        reading = Task {
            let names = ((try? await Self.disk { folder.names() }) ?? nil) ?? []
            var found = [Item]()
            // One at a time: a package may take 36 MB, and only its title is kept.
            for name in names {
                guard mine == round else { return }
                guard let item = try? await Self.disk({ folder.item(name, key: new) }) else { continue }
                found.append(item)
                if mine == round { progress = (found.count, names.count) }
            }
            guard mine == round else { return }
            // The latest first, as in 1.0. Those that cannot be opened come last.
            items = found.sorted { one, other in
                if (one.problem == nil) != (other.problem == nil) { return one.problem == nil }
                return one.added != other.added ? one.added > other.added : one.id < other.id
            }
        }
    }

    /// Nil when it was locked meanwhile.
    public func article(_ id: String) async throws -> VaultItem? {
        guard let key else { return nil }
        let mine = round, folder = folder
        do {
            let found = try await Self.disk { try folder.article(id, key: key) }
            return mine == round ? found : nil
        } catch {
            if mine != round { return nil }
            throw error is VaultIssue ? error : Problem("文件读不出来，请返回后再试一次。")
        }
    }

    public func lock() {
        round += 1
        reading?.cancel()
        resting?.cancel()
        // While it was not open, both speak of the copying or of the last password.
        if isOpen { (problem, progress) = (nil, (0, 0)) }
        (key, isOpen, items) = (nil, false, nil)
    }

    // MARK: Out of sight

    /// Spark is no longer in front, such as under the overview of all apps, which shows its last picture.
    public func cover() { isCovered = true }

    /// Spark went out of sight. A minute later the vault is locked.
    public func leave() {
        isCovered = true
        guard left == nil else { return }
        left = clock()
        closing = Task {
            guard (try? await Task.sleep(for: Self.away, clock: .continuous)) != nil else { return }
            lock()
        }
    }

    /// Spark is seen again. The system held it still meanwhile, so the time is counted once more, before anything is uncovered.
    public func back() {
        closing?.cancel()
        if let left, clock() - left >= Self.away { lock() }
        (left, isCovered) = (nil, false)
    }

    /// A page of the vault came to the front, or left it. Each has a name, because the system may say either twice.
    public func show(_ page: UUID, _ on: Bool) {
        if on { viewers.insert(page) } else { viewers.remove(page) }
        rest()
    }

    /// It may stay open while the person reads something else, but not for long.
    private func rest() {
        resting?.cancel()
        guard isOpen, viewers.isEmpty else { return }
        resting = Task {
            guard (try? await Task.sleep(for: Self.idle, clock: .continuous)) != nil else { return }
            lock()
        }
    }
}

/// The files on this device. Everything here is slow.
struct VaultFolder: Sendable {
    struct Tries: Codable, Equatable {
        var wrong = 0
        /// Unix seconds until which no password is tried. It has to go on when Spark is ended.
        var until = 0
    }

    let root: URL
    var files: URL { root.appending(path: "Files", directoryHint: .isDirectory) }
    private var record: URL { root.appending(path: "tries.json") }
    private var manager: FileManager { .default }
    private var hasFiles: Bool { manager.fileExists(atPath: files.path(percentEncoded: false)) }

    /// What was left when Spark was ended while it brought files in.
    func mend() {
        let left = ((try? manager.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []).map { root.appending(path: $0) }
        for place in left where place.lastPathComponent.hasPrefix(".new-") { try? manager.removeItem(at: place) }
        let olds = left.filter { $0.lastPathComponent.hasPrefix(".old-") }
        // The old files had made room for the new ones, which did not come.
        if !hasFiles, let old = olds.first { try? manager.moveItem(at: old, to: files) }
        // While they are not back in their place, they may be the only ones.
        if hasFiles { for old in olds { try? manager.removeItem(at: old) } }
    }

    /// The files of articles. Nil without a vault.
    func names() -> [String]? {
        guard let names = try? manager.contentsOfDirectory(atPath: files.path(percentEncoded: false)), names.contains(VaultFormat.header) else { return nil }
        return names.filter { VaultFormat.id(of: $0) != nil }.sorted()
    }

    func begin() throws -> URL {
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues(), place = root
        values.isExcludedFromBackup = true
        try place.setResourceValues(values)
        let making = root.appending(path: ".new-" + UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: making, withIntermediateDirectories: false)
        return making
    }

    func copy(_ name: String, from source: any VaultSource, into making: URL, weakest: Int) throws -> Int {
        let isHeader = name == VaultFormat.header
        let data = try source.read(name, limit: isHeader ? VaultFormat.headerLimit : VaultFormat.articleLimit)
        if isHeader { try VaultFormat.check(data, weakest: weakest) }
        try data.write(to: making.appending(path: name), options: Self.protected(.withoutOverwriting))
        return data.count
    }

    func take(_ making: URL) throws {
        let old = root.appending(path: ".old-" + UUID().uuidString, directoryHint: .isDirectory)
        let hadFiles = hasFiles
        if hadFiles { try manager.moveItem(at: files, to: old) }
        do { try manager.moveItem(at: making, to: files) } catch {
            if hadFiles { try? manager.moveItem(at: old, to: files) }
            throw error
        }
        try? manager.removeItem(at: old)
    }

    func drop(_ making: URL) { try? manager.removeItem(at: making) }

    func remove() throws {
        guard manager.fileExists(atPath: root.path(percentEncoded: false)) else { return }
        // Named as what `mend` deletes, so that nothing stays or comes back when Spark is ended meanwhile.
        for name in try manager.contentsOfDirectory(atPath: root.path(percentEncoded: false)) where name == files.lastPathComponent || name.hasPrefix(".old-") {
            let gone = root.appending(path: ".new-" + UUID().uuidString)
            try manager.moveItem(at: root.appending(path: name), to: gone)
            drop(gone)
        }
    }

    func tries() -> Tries { (try? JSONDecoder().decode(Tries.self, from: Data(contentsOf: record))) ?? .init() }
    func keep(_ tries: Tries) {
        if tries == .init() { try? manager.removeItem(at: record) } else if let data = try? JSONEncoder().encode(tries) { try? data.write(to: record, options: Self.protected(.atomic)) }
    }

    /// Unreadable while the device is locked. A Mac, where only the tests run this, refuses the option.
    private static func protected(_ options: Data.WritingOptions) -> Data.WritingOptions {
        #if os(iOS)
        options.union(.completeFileProtection)
        #else
        options
        #endif
    }

    func header() throws -> Data { try Data(contentsOf: files.appending(path: VaultFormat.header)) }

    func decrypt(_ name: String, key: SymmetricKey) throws -> Data {
        guard let id = VaultFormat.id(of: name) else { throw VaultIssue.damaged }
        return try VaultFormat.decrypt(Data(contentsOf: files.appending(path: name)), id: id, key: key)
    }

    /// Wrong only when files were read and none of them takes the key.
    func fit(_ key: SymmetricKey) -> Vault.Fit {
        var wasRead = false
        for name in names() ?? [] {
            do {
                _ = try decrypt(name, key: key)
                return .opened
            } catch { if error is VaultIssue { wasRead = true } }
        }
        return wasRead ? .wrong : .untried
    }

    func article(_ name: String, key: SymmetricKey) throws -> VaultItem {
        try VaultItem(id: VaultFormat.id(of: name) ?? "", package: decrypt(name, key: key))
    }

    func item(_ name: String, key: SymmetricKey) -> Vault.Item {
        let isCopy = VaultFormat.isConflict(name)
        do {
            let found = try article(name, key: key).summary
            // A line of a list has no room for more, and a damaged package may bring any length.
            return .init(id: name, title: String(found.title.prefix(500)), source: String(found.source.prefix(200)), date: String(found.date.prefix(40)), kind: found.kind, isCopy: isCopy, problem: nil, added: found.added)
        } catch {
            // What only could not be read just now, as while the device was locked, may be opened later.
            return .init(id: name, title: VaultFormat.id(of: name) ?? name, source: error is VaultIssue ? "" : "标题没有读出来", date: "", kind: "", isCopy: isCopy,
                         problem: (error as? VaultIssue)?.localizedDescription, added: "")
        }
    }
}

/// One text of an opened article: the article itself, or what the person wrote about it.
public struct VaultText: Identifiable {
    public let id: Int
    /// Nil above the article, which has its title.
    public let heading: String?
    /// It is known to nobody else, so nothing about the reading is kept.
    public let page: ReaderPage
}

extension VaultItem {
    /// Each excerpt is a text of its own, so that a footnote or an open code block in one leaves the others alone.
    @MainActor public var texts: [VaultText] {
        let own = [(remark.map { [$0] } ?? [], "读后感"), (excerpts, "摘录")].flatMap { all, heading in
            all.enumerated().map { (heading: $0.offset == 0 ? heading : nil, text: $0.element) }
        }
        return ([(heading: nil, text: body)] + own).enumerated().map { index, one in
            let page = ReaderPage(glance: .init(title: summary.title, text: one.text), of: ShelfItem(kind: .doc, id: "vault", title: summary.title, rev: 1, updated: 0), files: [:])
            page.files = Dictionary(page.sections.flatMap { Self.pictures(in: page.blocks[$0] ?? []) }.compactMap { name in attachment(name).map { (name, $0.bytes) } }) { first, _ in first }
            // What the text only links to opens by its own name.
            for file in files.dropFirst() where page.files[file.name] == nil { page.files[file.name] = file.bytes }
            return VaultText(id: index, heading: one.heading, page: page)
        }
    }

    /// The names of the files that the texts do not show, in their order.
    @MainActor public func others(than texts: [VaultText]) -> [String] {
        let shown = Set(texts.flatMap { text in text.page.sections.flatMap { Self.pictures(in: text.page.blocks[$0] ?? []) } }.compactMap { attachment($0)?.name })
        var seen = shown
        return files.dropFirst().map(\.name).filter { seen.insert($0).inserted }
    }

    private static func pictures(in blocks: [ArticleBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block.kind {
            case .image(_, let source): ArticleBlock.attachment(source).map { [$0] } ?? []
            case .quote(let inner): pictures(in: inner)
            default: []
            }
        }
    }
}
