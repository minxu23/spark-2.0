import AppKit
import CryptoKit
import SparkMobile
import Observation

/// Waiting time after wrong passwords, the same as in 1.0. Closing the panel does not reset it.
struct VaultThrottle {
    private(set) var failures = 0
    private(set) var until: ContinuousClock.Instant?

    mutating func fail(at now: ContinuousClock.Instant) {
        failures += 1
        guard failures >= 5 else { return }
        until = now + .seconds(min(30 * pow(2, Double(min(failures - 5, 10))), 600))
    }

    mutating func reset() { self = .init() }

    func wait(at now: ContinuousClock.Instant) -> Int {
        guard let until, until > now else { return 0 }
        let left = (until - now).components
        return Int(left.seconds) + (left.attoseconds > 0 ? 1 : 0)
    }
}

/// An open vault. The key and the texts live in memory only, and go when it locks.
@MainActor @Observable
final class VaultSession {
    static let idle = Duration.seconds(600)
    private static var throttles = [String: VaultThrottle]()

    private(set) var box: VaultBox?
    private(set) var items = [VaultItem.Summary]()
    private(set) var item: VaultItem?
    private(set) var damaged = 0
    private(set) var waiting = 0
    private(set) var busy = false
    private(set) var unlocked = false
    var message = ""

    @ObservationIgnored private var key: SymmetricKey?
    /// The article asked for last. A slower one before it may not take its place.
    @ObservationIgnored private var wanted: String?
    @ObservationIgnored private var used = ContinuousClock.now
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let now: () -> ContinuousClock.Instant
    @ObservationIgnored private let weakest: Int
    /// Where the folder chosen for a library is remembered. Only its path, nothing of the vault.
    @ObservationIgnored private let memory: (defaults: UserDefaults, key: String)?

    init(near folder: URL?, weakest: Int = 100_000, memory: (defaults: UserDefaults, key: String)? = nil,
         now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.now = now
        self.weakest = weakest
        self.memory = memory
        look(near: folder)
    }

    /// The vault may come later than the library, from iCloud or because 1.0 has just made it.
    func look(near folder: URL?) {
        guard box == nil else { return }
        // The folder a person chose goes before the library's own.
        box = memory.flatMap { $0.defaults.string(forKey: $0.key) }.flatMap { VaultBox(near: URL(fileURLWithPath: $0, isDirectory: true)) }
            ?? folder.flatMap(VaultBox.init)
    }

    func choose(_ folder: URL) {
        lock()
        guard let found = VaultBox(near: folder) else {
            message = "所选文件夹里没有 1.0 的保险箱。请选包含「Spark」的资料库文件夹。"
            return
        }
        message = ""
        box = found
        if let memory { memory.defaults.set(found.folder.path, forKey: memory.key) }
    }

    func unlock(_ password: String) async {
        guard let box, !busy, !unlocked else { return }
        let place = box.folder.path
        let delay = Self.throttles[place]?.wait(at: now()) ?? 0
        guard delay == 0 else {
            message = "输错次数太多，请 \(delay) 秒后再试。"
            return
        }
        message = ""
        damaged = 0
        busy = true
        let weakest = weakest
        let task = Task {
            defer { busy = false }
            do {
                let key = try await Task.detached(priority: .userInitiated) { try box.unlock(password, weakest: weakest) }.value
                guard !Task.isCancelled else { return }
                Self.throttles[place] = nil
                self.key = key
                unlocked = true
                touch()
                let found = try await Task.detached(priority: .userInitiated) { try box.list() }.value
                guard !Task.isCancelled else { return }
                waiting = found.waiting
                // One at a time: a package may take 36 MB, and only its title is kept.
                for id in found.ids {
                    let summary = await Task.detached(priority: .userInitiated) {
                        autoreleasepool { try? box.open(id, key: key).summary }
                    }.value
                    guard !Task.isCancelled else { return }
                    if let summary { items.append(summary) } else { damaged += 1 }
                }
                items.sort { ($0.added, $0.title) > ($1.added, $1.title) }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? VaultBox.Issue == .wrongPassword {
                    var throttle = Self.throttles[place] ?? .init()
                    throttle.fail(at: now())
                    Self.throttles[place] = throttle
                    let delay = throttle.wait(at: now())
                    message = delay > 0 ? "密码不对。输错次数太多，请 \(delay) 秒后再试。" : "密码不对。可以点眼睛图标，看看输入的是什么。"
                } else { message = error.localizedDescription }
            }
        }
        work = task
        await task.value
    }

    func open(_ id: String) async {
        guard let box, let key else { return }
        touch()
        message = ""
        wanted = id
        do {
            let opened = try await Task.detached(priority: .userInitiated) { try box.open(id, key: key) }.value
            guard self.key != nil, self.box == box, wanted == id else { return }
            item = opened
        } catch {
            guard self.key != nil, wanted == id else { return }
            item = nil
            message = error.localizedDescription
        }
    }

    /// Back to the list.
    func close() {
        touch()
        wanted = nil
        item = nil
        message = ""
    }

    private static func isRoman(_ mark: Unicode.Scalar) -> Bool { (0x20...0x7E).contains(mark.value) }
    static func foreign(_ text: String) -> Int { text.unicodeScalars.count { !isRoman($0) } }

    /// What can be said about a hidden password without showing it. 1.0 takes new ones from an English keyboard only, but older
    /// ones may hold other characters, so these are only pointed out.
    static func describe(_ password: String) -> String {
        let marks = password.unicodeScalars
        var parts = ["已输入 \(marks.count) 个字符"]
        if let first = marks.first, let last = marks.last,
           [first, last].contains(where: CharacterSet.whitespacesAndNewlines.contains) { parts.append("开头或结尾有空格") }
        let foreign = Self.foreign(password)
        if foreign > 0 { parts.append("有 \(foreign) 个不是英文键盘的字符。如果不是有意输入的，请切到英文输入法") }
        return parts.joined(separator: "，")
    }

    func touch() { used = now() }

    func isQuiet(for time: Duration) -> Bool { now() - used >= time }

    func lockIfIdle() {
        guard unlocked, now() - used >= Self.idle else { return }
        lock()
        message = "10 分钟没有操作，已自动锁定。"
    }

    func lock() {
        work?.cancel()
        work = nil
        key = nil
        wanted = nil
        unlocked = false
        items = []
        item = nil
        damaged = 0
        waiting = 0
    }
}
