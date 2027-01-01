import Foundation
import Observation

/// Small, device-local preferences. No excerpts, prompts or credentials.
public struct MorningPreferences: Codable, Equatable, Sendable {
    public var seen = Set<UUID>()
    public var paused = Set<UUID>()
    public var dates = [String: Date]()
    public var trackedQuestions = Set<String>()
    public var less = Set<String>()
    public var subjects = [String]()
    public var disabled = Set<String>()
    public var frequency = "每日"
    public var starred = false
    public var personal = false
    // The legacy "reminder" key only enabled a preview. Never decode it as consent.
    private var localNotificationOptIn: Bool?
    public var reminder: Bool {
        get { localNotificationOptIn == true }
        set { localNotificationOptIn = newValue ? true : nil }
    }
    private var checkMinute = 450
    private var quietStart = 1320
    private var quietEnd = 420

    public init() {}

    /// Floating local wall time. Quiet hours include the start and exclude the end.
    /// Equal endpoints mean no quiet interval, as in the original preview.
    public var reminderTime: DateComponents? {
        guard reminder, frequency == "每日" || frequency == "每周",
              [checkMinute, quietStart, quietEnd].allSatisfy({ (0..<1440).contains($0) }) else { return nil }
        let quiet = quietStart <= quietEnd
            ? checkMinute >= quietStart && checkMinute < quietEnd
            : checkMinute >= quietStart || checkMinute < quietEnd
        guard !quiet else { return nil }
        var time = DateComponents()
        time.hour = checkMinute / 60
        time.minute = checkMinute % 60
        if frequency == "每周" { time.weekday = 2 } // Monday
        return time
    }

    /// When a reminder would come, or why none would.
    public var reminderWords: String {
        var settings = self
        settings.reminder = true
        if frequency == "手动" { return "手动检查期间不发送提醒。" }
        guard let at = settings.reminderTime, let hour = at.hour, let minute = at.minute else { return "检查时刻在免打扰时段内，不发送提醒。" }
        return (frequency == "每周" ? "每周一 " : "每日 ") + String(format: "%02d:%02d", hour, minute) + " 提醒。"
    }

    // Preserve the local time of day across travel and daylight saving changes.
    private func clock(_ minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now) ?? .now
    }
    private func minutes(_ time: Date) -> Int {
        Calendar.current.component(.hour, from: time) * 60 + Calendar.current.component(.minute, from: time)
    }
    public var time: Date {
        get { clock(checkMinute) }
        set { checkMinute = minutes(newValue) }
    }
    public var startQuiet: Date {
        get { clock(quietStart) }
        set { quietStart = minutes(newValue) }
    }
    public var endQuiet: Date {
        get { clock(quietEnd) }
        set { quietEnd = minutes(newValue) }
    }
}

@MainActor @Observable public final class MorningStore {
    private static let stores = NSMapTable<NSURL, MorningStore>.strongToWeakObjects()
    private let file: URL
    private var saved = MorningPreferences()
    public private(set) var problem: String?
    public private(set) var loaded = false

    private init(file: URL) {
        self.file = file
        reload()
    }

    public static func open(in session: MobileSession, for connection: Connection) -> MorningStore? {
        guard let library = session.library, connection.isLocal, session.current === connection else { return nil }
        let identity = session.connection?.identity ?? connection.identity
        let file = library.root.appending(path: "Brain/Following").appending(path: identity.file)
        if let store = stores.object(forKey: file as NSURL) { return store }
        let store = MorningStore(file: file)
        stores.setObject(store, forKey: file as NSURL)
        return store
    }

    public func reload() {
        do {
            saved = try JSONDecoder().decode(MorningPreferences.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            saved = MorningPreferences()
        } catch {
            saved = MorningPreferences()
            loaded = false
            problem = "无法读取跟踪设置。原记录未覆盖，请解锁后重试。"
            return
        }
        loaded = true
        problem = nil
    }

    public var value: MorningPreferences {
        get { saved }
        set {
            guard loaded, newValue != saved else { return }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(newValue).write(to: file, options: LocalLibrary.options)
                saved = newValue
                problem = nil
            } catch {
                problem = "跟踪设置未保存，已保留上次的设置。请重试。"
            }
        }
    }
}
