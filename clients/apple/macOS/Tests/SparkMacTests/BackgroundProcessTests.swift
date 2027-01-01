import AppKit
import Darwin
import Foundation
import Testing
@testable import SparkMac

// Store synthetic preferences in the fixture so parent and worker share durable state
// without using the system preference daemon or creating a user preference domain.
final class WorkerPreferences: UserDefaults, @unchecked Sendable {
    private let file: URL
    private var values: [String: Any]
    private var dirty = false

    init(_ root: URL) {
        file = root.appendingPathComponent("worker.plist")
        if let bytes = try? Data(contentsOf: file),
           let stored = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] {
            values = stored
        } else {
            values = [:]
        }
        super.init(suiteName: nil)!
    }

    override func set(_ value: Any?, forKey key: String) {
        values[key] = value
        dirty = true
    }

    override func removeObject(forKey key: String) { set(nil, forKey: key) }
    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }

    override func synchronize() -> Bool {
        guard dirty else { return true }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            try data.write(to: file, options: .atomic)
            dirty = false
            return true
        } catch {
            return false
        }
    }
}

private enum IsolatedWorker {
    static let operationKey = "SPARK_TEST_BACKGROUND_OPERATION"
    static let rootKey = "SPARK_TEST_BACKGROUND_ROOT"

    static func launch(_ root: URL, operation: String) throws -> Process {
        let bundle = try #require(Bundle(for: WorkerPreferences.self).executableURL)
        let runner = URL(fileURLWithPath: CommandLine.arguments[0])
        let process = Process()
        var arguments = ["--testing-library", "swift-testing", "--filter", "isolatedBackgroundWorkerProbe"]
        if runner.lastPathComponent == "swiftpm-testing-helper" {
            arguments.insert(contentsOf: ["--test-bundle-path", bundle.path], at: 0)
        } else {
            try #require(runner.resolvingSymlinksInPath() == bundle.resolvingSymlinksInPath())
        }
        process.executableURL = runner
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging([
            operationKey: operation, rootKey: root.path, "SPARK_NO_BROWSER": "1"
        ]) { _, new in new }
        let log = root.appendingPathComponent("worker.log")
        if !FileManager.default.fileExists(atPath: log.path) { try Data().write(to: log) }
        let output = try FileHandle(forWritingTo: log)
        try output.seekToEnd()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        return process
    }

    @MainActor static func wait(_ message: String, until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while !condition(), clock.now < deadline {
            try await clock.sleep(for: .milliseconds(25))
        }
        try #require(condition(), Comment(rawValue: message))
    }

    static func stopIfRunning(_ process: Process) {
        if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment[IsolatedWorker.operationKey] != nil))
@MainActor func isolatedBackgroundWorkerProbe() async throws {
    let environment = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: try #require(environment[IsolatedWorker.rootKey]))
    let operation = try #require(environment[IsolatedWorker.operationKey])
    let preferences = WorkerPreferences(root)
    var wake=Date()
    if operation.hasPrefix("soak") {
        let last=LibraryJobs(try LibraryLocation(root.appendingPathComponent("Library")),defaults:preferences)
        wake=last.subscriptions.compactMap(\.nextCheck).max() ?? wake
    }
    let tick=wake
    let ready = root.appendingPathComponent("ready")
    let stopped = root.appendingPathComponent("stopped")
    await BackgroundRefresh.runUntilStopped {
        await BackgroundRefresh.run(preferences, scheduledAt:tick, read: { feed, _ in
            if feed.title == "二号" {
                if operation == "hold" {
                    try Data().write(to: ready)
                    defer { try? Data().write(to: stopped) }
                    try await Task.sleep(for: .seconds(45))
                }
                if operation == "offline" || operation == "soakOffline" { throw URLError(.notConnectedToInternet) }
            }
            let count = operation.hasPrefix("soak") ? 10 : 1
            return (1...count).map { number in
                let title = "\(feed.title) \(number)"
                return FeedParser.Entry(title: title, body: "合成资料", key: title)
            }
        })
    }
    try #require(preferences.synchronize())
    var usage = rusage()
    try #require(getrusage(RUSAGE_SELF, &usage) == 0)
    let micros = (usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1_000_000
        + Int(usage.ru_utime.tv_usec) + Int(usage.ru_stime.tv_usec)
    try Data("\(usage.ru_maxrss) \(micros)".utf8).write(to: root.appendingPathComponent("sample"), options: .atomic)
}

@MainActor struct BackgroundProcessTests {
    private struct Fixture {
        let root: URL
        let location: LibraryLocation
        let feeds: [Subscription]

        @MainActor init(soak: Bool = false) throws {
            let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            root = base.appendingPathComponent("spark-stage10-" + UUID().uuidString, isDirectory: true)
            let library = root.appendingPathComponent("Library", isDirectory: true)
            try FileManager.default.createDirectory(at: library.appendingPathComponent("Spark"), withIntermediateDirectories: true)
            location = try LibraryLocation(library)
            let address = URL(string: "https://example.invalid/synthetic")!
            let names = soak ? ["一号", "二号", "三号", "四号", "五号"] : ["一号", "二号"]
            feeds = names.map {
                Subscription(title: $0, kind: "信息", url: address.appendingPathComponent($0), automatic: true)
            }
        }

        @MainActor func grant() async throws {
            let prefs = WorkerPreferences(root)
            let jobs = LibraryJobs(location, defaults: prefs)
            jobs.subscriptions = feeds
            try await BackgroundRefresh.configure(true, library: location, defaults: prefs) { enabled in
                try #require(enabled)
                try #require(BackgroundRefresh.target(WorkerPreferences(root)) == location)
            }
        }

        @MainActor var unfinished: [UUID] {
            LibraryJobs(location, defaults: WorkerPreferences(root)).unfinished.map(\.id)
        }

        @MainActor var discovered:[String] {
            let jobs=LibraryJobs(location,defaults:WorkerPreferences(root))
            return jobs.results.values.flatMap{$0}.filter{$0.status != .pending}.map(\.id).sorted()
        }

        func content() async throws -> [String: String] {
            try await LocalLibrary.load(LocalLibrary.scan(location)).articles
                .reduce(into: [:]) { $0.merge($1.originals) { first, _ in first } }
        }

        func has(_ marker: String) -> Bool {
            FileManager.default.fileExists(atPath: root.appendingPathComponent(marker).path)
        }

        @MainActor func wake(_ operation: String = "ready") async throws -> (rss: Int, micros: Int) {
            let process = try IsolatedWorker.launch(root, operation: operation)
            defer { IsolatedWorker.stopIfRunning(process) }
            try await IsolatedWorker.wait("后台进程退出") { !process.isRunning }
            try #require(process.terminationReason == .exit && process.terminationStatus == 0)
            let data = try String(contentsOf: root.appendingPathComponent("sample"), encoding: .utf8)
            let sample = data.split(separator: " ").compactMap { Int($0) }
            try #require(sample.count == 2 && sample[0] > 0 && sample[1] > 0)
            return (sample[0], sample[1])
        }
    }

    @Test func backgroundScheduleConfiguration() throws {
        let config = BackgroundRefresh.job.configuration(executable: "/x/Spark 2.0.app/Contents/MacOS/SparkMac", bundle: "a")
        #expect(PropertyListSerialization.propertyList(config, isValidFor: .xml))
        #expect((config["Label"] as? String)?.hasSuffix(".refresh") == true)
        #expect(config["Label"] as? String != "local.spark2.refresh")
        #expect(config["Program"] as? String == "/x/Spark 2.0.app/Contents/MacOS/SparkMac")
        #expect(config["ProgramArguments"] as? [String] == ["SparkMac", "--refresh-subscriptions"])
        #expect(config["ProcessType"] as? String == "Background")
        #expect(config["RunAtLoad"] as? Bool == true)
        #expect(config["StartCalendarInterval"] as? [String: Int] == ["Minute": 0])
        #expect(config["StartInterval"] == nil && config["KeepAlive"] == nil)
        #expect(config["ExitTimeOut"] as? Int == 30)
        // Without this file macOS could not remove a registration of an earlier build.
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #expect(FileManager.default.fileExists(atPath: package.appendingPathComponent("LaunchAgents/local.spark2.refresh.plist").path))
    }

    @Test func registrationRollbackAndQuit() async throws {
        let fixture = try Fixture()
        let other = try Fixture()
        try await fixture.grant()
        let initial = try #require(BackgroundRefresh.authorization(WorkerPreferences(fixture.root)))
        let exit = ServiceExit()
        var didQuit = false
        let reply = exit.terminationReply(currentJobs: { [] }, confirmPause: {
            Issue.record("前台空闲时无需退出确认")
            return false
        }, willQuit: { didQuit = true }, reply: { Issue.record("空闲退出无需延迟回执") })
        #expect(reply == .terminateNow && didQuit)
        #expect(BackgroundRefresh.authorization(WorkerPreferences(fixture.root)) == initial)

        // Reopen the stored grant before testing rollback with the same preference cache.
        let current = WorkerPreferences(fixture.root)
        await #expect(throws: URLError.self) {
            try await BackgroundRefresh.configure(true, library: other.location, defaults: current) { _ in
                #expect(BackgroundRefresh.target(WorkerPreferences(fixture.root)) == other.location)
                throw URLError(.unknown)
            }
        }
        #expect(BackgroundRefresh.authorization(WorkerPreferences(fixture.root)) == initial)
    }

    @Test(arguments: [false, true])
    func weeklyWakeAfterMidnight(interrupted: Bool) async throws {
        let fixture = try Fixture()
        let prefs = WorkerPreferences(fixture.root)
        let jobs = LibraryJobs(fixture.location, defaults: prefs)
        jobs.weekly = true
        if interrupted { jobs.subscriptions = [fixture.feeds[0]] }
        try await BackgroundRefresh.configure(true, library: fixture.location, defaults: prefs) { _ in }

        let calendar = Calendar.current
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 8)))
        let week = try #require(calendar.dateInterval(of: .weekOfYear, for: date))
        let lastDay = try #require(calendar.date(byAdding: .day, value: -1, to: week.end))
        let evening = try #require(calendar.date(bySettingHour: 20, minute: 0, second: 0, of: lastDay))
        let path = "Spark/信息/fixture.md"
        try LibraryWriter.write(fixture.location, path: path, text: "# 昨日资料")
        try FileManager.default.setAttributes([.modificationDate: lastDay.addingTimeInterval(3600)],
                                               ofItemAtPath: fixture.location.folder.appendingPathComponent(path).path)
        let firstWake = interrupted ? evening : evening.addingTimeInterval(-3600)
        await BackgroundRefresh.run(prefs, scheduledAt: firstWake, read: { _, _ in throw CancellationError() })
        #expect(try await fixture.content().count == 1)

        let nextWake = week.end.addingTimeInterval(3600)
        let reopened = WorkerPreferences(fixture.root)
        await BackgroundRefresh.run(reopened, scheduledAt: nextWake, read: { _, _ in [] })
        let content = try await fixture.content()
        let report = try #require(content.values.first { $0.contains("周复盘：") })
        let cutoff = interrupted ? firstWake : week.end.addingTimeInterval(-1)
        #expect(report.contains("spark_period_through: \(cutoff.timeIntervalSince1970)"))
        #expect(report.contains("昨日资料"))
        await BackgroundRefresh.run(reopened, scheduledAt: nextWake.addingTimeInterval(3600), read: { _, _ in [] })
        #expect(try await fixture.content() == content)
    }

    // Simulate both a normal unload and a hard stop during the second job.
    @Test(arguments: [SIGTERM, SIGKILL])
    func independentWorkerRestartsAfterSignal(_ stop: Int32) async throws {
        let fixture = try Fixture()
        _ = try await fixture.wake("offline")
        #expect(try await fixture.content().isEmpty && fixture.unfinished.isEmpty)
        try await fixture.grant()
        let child = try IsolatedWorker.launch(fixture.root, operation: "hold")
        defer { IsolatedWorker.stopIfRunning(child) }
        try await IsolatedWorker.wait("等待第二项进入中断点") { fixture.has("ready") || !child.isRunning }
        try #require(fixture.has("ready") && child.isRunning)
        let before = try await fixture.content()
        try #require(before.count == 1 && fixture.discovered.count == 1)
        #expect(fixture.unfinished == [fixture.feeds[1].id])
        try #require(kill(child.processIdentifier, stop) == 0)
        try await IsolatedWorker.wait("等待被中断的进程退出") { !child.isRunning }
        if stop == SIGTERM {
            #expect(child.terminationReason == .exit)
            #expect(child.terminationStatus == 0)
            #expect(fixture.has("stopped"))
        } else {
            #expect(child.terminationReason == .uncaughtSignal && child.terminationStatus == stop)
            #expect(!fixture.has("stopped"))
        }
        #expect(try await fixture.content() == before)
        #expect(fixture.unfinished == [fixture.feeds[1].id])

        _ = try await fixture.wake()
        let recovered = try await fixture.content()
        #expect(recovered.count == 2 && fixture.discovered.count == 2)
        #expect(before.allSatisfy { recovered[$0.key] == $0.value })
        #expect(fixture.unfinished.isEmpty)

        let prefs = WorkerPreferences(fixture.root)
        try await BackgroundRefresh.configure(false, library: fixture.location, defaults: prefs) { enabled in
            #expect(!enabled && BackgroundRefresh.target(WorkerPreferences(fixture.root)) == nil)
        }
        _ = try await fixture.wake("offline")
        #expect(try await fixture.content() == recovered)
        #expect(fixture.unfinished.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_BACKGROUND_SOAK_SECONDS"] != nil))
    func independentWorkerSoak() async throws {
        let value = ProcessInfo.processInfo.environment["SPARK_BACKGROUND_SOAK_SECONDS"] ?? ""
        let seconds = try #require(Int(value))
        try #require(seconds > 0)
        let fixture = try Fixture(soak: true)
        try await fixture.grant()
        _ = try await fixture.wake("soak")
        let baseline = try await fixture.content()
        let initial=fixture.discovered
        try #require(baseline.count == 50 && initial.count == 50)

        let clock = ContinuousClock()
        let start = clock.now
        var nextReport = start + .seconds(60)
        var cycle = 0
        var outages = 0
        var recoveries = 0
        var longestRecovery: Duration = .zero
        var pendingSince: ContinuousClock.Instant?
        var peakRSS = 0
        var cpuMicros = 0
        var lastSuccess = Date()

        repeat {
            let offline = cycle % 10 == 0
            let usage = try await fixture.wake(offline ? "soakOffline" : "soak")
            peakRSS = max(peakRSS, usage.rss)
            cpuMicros += usage.micros
            if offline {
                try #require(fixture.unfinished == [fixture.feeds[1].id])
                pendingSince = clock.now
                outages += 1
            } else {
                try #require(fixture.unfinished.isEmpty)
                lastSuccess = Date()
                if let began = pendingSince {
                    recoveries += 1
                    longestRecovery = max(longestRecovery, began.duration(to: clock.now))
                    pendingSince = nil
                }
            }
            try #require(try await fixture.content() == baseline, "轮次 \(cycle) 内容变化")
            try #require(fixture.discovered == initial)
            cycle += 1
            if clock.now >= nextReport {
                print("BACKGROUND SOAK elapsed=\(start.duration(to: clock.now)) wakes=\(cycle) recoveries=\(recoveries) pending=\(fixture.unfinished.count) last_success=\(lastSuccess.ISO8601Format()) peak_rss_bytes=\(peakRSS) cpu_us=\(cpuMicros)")
                nextReport = clock.now + .seconds(60)
            }
            if clock.now < start + .seconds(seconds) { try await clock.sleep(for: .seconds(1)) }
        } while clock.now < start + .seconds(seconds) || pendingSince != nil
        try #require(recoveries == outages && recoveries > 0)
        print("BACKGROUND SOAK complete elapsed=\(start.duration(to: clock.now)) wakes=\(cycle) recoveries=\(recoveries) max_recovery=\(longestRecovery) peak_rss_bytes=\(peakRSS) cpu_us=\(cpuMicros)")
    }
}
