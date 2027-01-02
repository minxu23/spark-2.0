import Foundation
import Testing
@testable import SparkMac

private final class WeeklyReplayPreferences: UserDefaults {
    private var values: [String: Any] = [:]

    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func synchronize() -> Bool { true }
}

@MainActor struct WeeklyReviewReplayTests {
    @MainActor private struct Fixture {
        let location: LibraryLocation
        let calendar = Calendar.current
        let start: Date
        let end: Date
        let stamp: String
        let path: String
        let title: String
        let defaults = WeeklyReplayPreferences(suiteName: nil)!

        var wake: Date { end.addingTimeInterval(3600) }
        var tick: Date { end.addingTimeInterval(-1) }
        var pending: [Date]? {
            struct State: Decodable { let ticks: [Date] }
            let key = "spark2.subscriptions." + LibraryWriter.hash(location.storageID) + ".deferredWeeks"
            return defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0).ticks }
        }

        init() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Spark"), withIntermediateDirectories: true)
            location = try LibraryLocation(root)
            let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 20)))
            let week = try #require(calendar.dateInterval(of: .weekOfYear, for: day))
            start = week.start
            end = week.end
            let dayParts = calendar.dateComponents([.year, .month, .day], from: start)
            stamp = String(format: "%04d-%02d-%02d", dayParts.year!, dayParts.month!, dayParts.day!)
            path = "Spark/报告/复盘/" + stamp.replacingOccurrences(of: "-", with: "") + "_周复盘.md"
            title = PeriodicReview.editionTitle(weekly: true, stamp: stamp)
        }

        /// The names of an edition in the order in which they are tried: 2 is the one with the time of day.
        func numbered(_ number: Int, at time: Date? = nil) -> String {
            DistinctName.candidates(String(path.dropLast(3)), time: time ?? wake, identity: "")[number - 1]
        }

        func library() async throws -> LocalLibrary {
            try await LocalLibrary.load(LocalLibrary.scan(location))
        }

        func write(_ path: String, _ text: String) throws {
            try LibraryWriter.write(location, path: path, text: text)
        }

        func addSource(_ name: String, at date: Date? = nil) throws {
            try write("Spark/信息/\(name).md", LibraryWriter.document(
                name, kind: "信息", source: "合成", body: "合成正文",
                published: (date ?? start.addingTimeInterval(3600)).ISO8601Format()))
        }

        func firstWake() async throws {
            defaults.set(true, forKey: "spark2.subscriptions." + LibraryWriter.hash(location.storageID) + ".weekly")
            try await BackgroundRefresh.configure(true, library: location, defaults: defaults) { _ in }
            await run(at: start.addingTimeInterval(7200))
        }

        func run(at time: Date? = nil) async {
            await BackgroundRefresh.run(defaults, scheduledAt: time ?? wake, read: { _, _ in
                Issue.record("合成周报不读取订阅")
                return []
            })
        }

        func generated(_ through: Date, items: String) -> String {
            "---\nspark_period_through: \(through.timeIntervalSince1970)\nspark_period_items: \(items)\n"
                + LibraryWriter.document(title, kind: "报告", source: "本机摘录", body: "合成周报").dropFirst(4)
        }
    }

    // A week that was written under the old name is not written again, listed or not.
    @Test func editionUnderTheOldNameCounts() async throws {
        let f = try Fixture()
        let empty = try await f.library()
        let old = "Spark/报告/复盘/本周复盘_" + f.stamp.replacingOccurrences(of: "-", with: "") + ".md"
        try f.write(old, "---\nspark_period_through: \(f.tick.timeIntervalSince1970)\nspark_period_items: x\n"
            + LibraryWriter.document("本周复盘 " + f.stamp, kind: "报告", source: "本机摘录", body: "旧周报").dropFirst(4))
        try f.addSource("本周来源")
        #expect(try !PeriodicReview.generate(empty, weekly: true, now: f.wake, through: f.tick, calendar: f.calendar))
        let listed = try await f.library()
        #expect(try !PeriodicReview.generate(listed, weekly: true, now: f.wake, through: f.tick, calendar: f.calendar))
        #expect(!(try await f.library()).records.keys.contains(f.path))
    }

    @Test func occupiedByDirectoryAndHardLink() async throws {
        let f = try Fixture()
        try f.addSource("本周来源")
        let url = f.location.folder.appendingPathComponent(f.path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try f.write("Spark/笔记/保留.md", "已有正文")
        let existing = f.location.folder.appendingPathComponent("Spark/笔记/保留.md")
        let hardLink = f.location.folder.appendingPathComponent(f.numbered(2))
        try FileManager.default.linkItem(at: existing, to: hardLink)
        let library = try await f.library()
        #expect(try PeriodicReview.generate(library, weekly: true, now: f.wake, through: f.tick, calendar: f.calendar))
        #expect(try LibraryWriter.latest(f.location, path: f.numbered(3)).contains("本周来源"))
        #expect(try String(contentsOf: hardLink, encoding: .utf8) == "已有正文")
    }

    @Test func dailyBriefAlsoProtectsHandWrittenCopies() async throws {
        let f = try Fixture()
        let now = f.start.addingTimeInterval(7200)
        try f.addSource("当天信息")
        let path = "Spark/报告/简报/" + f.stamp.replacingOccurrences(of: "-", with: "") + "_今日简报.md"
        let handwritten = LibraryWriter.document(PeriodicReview.editionTitle(weekly: false, stamp: f.stamp), kind: "简报", source: "本机摘录", body: "手稿")
        try f.write(path, handwritten)
        let library = try await f.library()
        #expect(try PeriodicReview.generate(library, weekly: false, now: now))
        #expect(try LibraryWriter.latest(f.location, path: path) == handwritten)
        let suffix = DistinctName.candidates(String(path.dropLast(3)), time: now, identity: "")[1]
        #expect(try LibraryWriter.latest(f.location, path: suffix).contains("当天信息"))
        #expect(try !PeriodicReview.generate(library, weekly: false, now: now))
        let fresh = try await f.library()
        #expect(try !PeriodicReview.generate(fresh, weekly: false, now: now))
    }

    @Test func handWrittenAndWrongWeekOccupantsProduceNumberedEdition() async throws {
        let f = try Fixture()
        let manual = LibraryWriter.document(f.title, kind: "报告", source: "本机摘录", body: "手写周报")
        let wrongWeek = f.generated(f.wake, items: LibraryWriter.hash("other"))
        try f.write(f.path, manual)
        try f.write(f.numbered(2), wrongWeek)
        try f.addSource("本周来源")
        try await f.firstWake()

        await f.run()
        #expect(f.pending == [])
        #expect(try LibraryWriter.latest(f.location, path: f.path) == manual)
        #expect(try LibraryWriter.latest(f.location, path: f.numbered(2)) == wrongWeek)
        let generated = try LibraryWriter.latest(f.location, path: f.numbered(3))
        #expect(generated.contains("spark_period_through: \(f.tick.timeIntervalSince1970)"))
        #expect(generated.contains("本周来源"))

        // A second generation attempt must recognize the numbered edition.
        let snapshot = try await f.library()
        #expect(try !PeriodicReview.generate(snapshot, weekly: true, now: f.wake, through: f.tick, calendar: f.calendar))
        #expect(!(try await f.library()).records.keys.contains(f.numbered(4)))

        // The numbered edition must also supply coverage for the next week.
        try f.addSource("下周来源", at: f.wake)
        let next = try await f.library()
        #expect(try PeriodicReview.generate(next, weekly: true, now: f.wake, calendar: f.calendar))
        let nextReport = try #require((try await f.library()).articles.first {
            $0.kind == "报告" && $0.originals.values.contains { $0.contains("下周来源") }
        })
        #expect(!nextReport.originals.values.contains { $0.contains("本周来源") })
    }

    @Test func emptyReplayRetainsTickUntilSourceArrives() async throws {
        let f = try Fixture()
        try f.write(f.path, LibraryWriter.document(f.title, kind: "报告", source: "手写", body: "先写的周报"))
        try await f.firstWake()
        await f.run()
        #expect(f.pending == [f.tick])
        #expect(!(try await f.library()).records.keys.contains(f.numbered(2)))

        try f.addSource("迟到的供稿")
        await f.run()
        #expect(f.pending == [])
        #expect(try LibraryWriter.latest(f.location, path: f.numbered(2)).contains("迟到的供稿"))
    }

    @Test func failedWriteKeepsPendingTick() async throws {
        let f = try Fixture()
        try f.addSource("本周来源")
        let blocker = f.location.folder.appendingPathComponent("Spark/报告/复盘")
        try FileManager.default.createDirectory(at: blocker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("合成阻挡文件".utf8).write(to: blocker)
        try await f.firstWake()
        await f.run()

        #expect(f.pending == [f.tick])
        #expect(try String(contentsOf: blocker, encoding: .utf8) == "合成阻挡文件")
        #expect(!(try await f.library()).records.keys.contains(f.path))
    }

    @Test(arguments: [false, true]) func existingEditionClearsPending(legacy: Bool) async throws {
        let f = try Fixture()
        let library = try await f.library()
        // An edition of that age carries the title of that age.
        let old = "本周复盘 " + f.stamp
        let path = legacy ? LibraryWriter.priorPeriodPath(library, weekly: true, title: old) : f.numbered(3)
        let text = legacy
            ? LibraryWriter.document(old, kind: "报告", source: "本机摘录",
                                     body: "本期共 1 篇，每类列出最近 30 篇。\n\n## 信息\n\n### 合成旧稿")
            : f.generated(f.tick, items: LibraryWriter.hash("covered"))
        if !legacy {
            // The lower-numbered filenames are free, while this edition still exists.
            try f.addSource("等待发布的来源")
        }
        try f.write(path, text)
        try await f.firstWake()
        await f.run()

        #expect(f.pending == [])
        #expect(try LibraryWriter.latest(f.location, path: path) == text)
        #expect(!(try await f.library()).records.keys.contains(f.path))
    }

    @Test func anEditionWrittenWithANumberByAnEarlierBuildStillCounts() async throws {
        let f = try Fixture()
        try f.addSource("本周来源")
        let old = String(f.path.dropLast(3)) + "_2.md"
        try f.write(old, f.generated(f.tick, items: LibraryWriter.hash("covered")))
        let library = try await f.library()
        #expect(try !PeriodicReview.generate(library, weekly: true, now: f.wake, through: f.tick, calendar: f.calendar))
        #expect(!(try await f.library()).records.keys.contains(f.path))
    }

    @Test func contestedPublicationChecksOccupantAndRetries() async throws {
        let f = try Fixture()
        try f.addSource("本周来源")
        let snapshot = try await f.library()
        let manual = LibraryWriter.document(f.title, kind: "报告", source: "手写", body: "并发写入")
        var checks = 0
        #expect(try PeriodicReview.generate(snapshot, weekly: true, now: f.wake, through: f.tick, calendar: f.calendar,
                                            checkAuthorization: {
            checks += 1
            if checks == 2 { try f.write(f.path, manual) }
        }))
        #expect(try LibraryWriter.latest(f.location, path: f.path) == manual)
        #expect(try LibraryWriter.latest(f.location, path: f.numbered(2)).contains("本周来源"))
        #expect(try !PeriodicReview.generate(snapshot, weekly: true, now: f.wake, through: f.tick, calendar: f.calendar))
    }
}
