import Foundation
import Testing
@testable import SparkMac

@MainActor private final class ScheduleFixture {
    struct State: Equatable {
        let pending: [String]?
        let outcome: Data?
        let backlog: Data?
        let status: [String]?
    }

    let location: LibraryLocation
    let suiteName: String
    let defaults: UserDefaults
    let jobs: LibraryJobs
    let feed: Subscription
    private let key: String
    private(set) var requests: [UUID] = []

    init(systemSuite:Bool=false) throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let suiteName = "ScheduleIntegrity."+UUID().uuidString
        let defaults:UserDefaults = systemSuite ? UserDefaults(suiteName:testSuite(suiteName))! : WorkerPreferences(location.folder)
        let feed = Subscription(title:"隔离订阅",kind:"信息",url:URL(string:"https://example.invalid/feed")!,automatic:true)
        self.location = location
        self.suiteName = suiteName
        self.defaults = defaults
        self.feed = feed
        key = "spark2.subscriptions." + LibraryWriter.hash(location.storageID)
        jobs = LibraryJobs(location,defaults:defaults)
        jobs.subscriptions = [feed]
    }

    func configure(_ enabled:Bool,location:LibraryLocation?=nil) async throws {
        try await BackgroundRefresh.configure(enabled,library:location ?? self.location,defaults:defaults) { requested in
            #expect(requested == enabled)
            if !enabled {#expect(BackgroundRefresh.target(defaults) == nil)}
        }
    }

    func read(_ feed:Subscription) -> [FeedParser.Entry] {
        requests.append(feed.id)
        return [FeedParser.Entry(title:"隔离条目",body:"测试内容",key:"one")]
    }

    func state() -> State {
        State(pending:defaults.stringArray(forKey:key+".pending"),
              outcome:defaults.data(forKey:key+".outcome."+feed.id.uuidString),
              backlog:defaults.data(forKey:key+".backlog."+feed.id.uuidString),
              status:defaults.stringArray(forKey:key+".status"))
    }

    func collide(withTimer timer:Bool) async {
        let before = state()
        let count = requests.count
        let reader: @Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = { feed,_ in
            await self.read(feed)
        }
        if timer {
            await BackgroundRefresh.run(defaults,read:reader)
        } else {
            await LibraryJobs(location,defaults:defaults).perform([feed],media:nil,automatic:false,read:reader)
        }
        #expect(state() == before)
        #expect(requests.count == count)
    }

    func runPeriod(at tick:Date) async {
        await BackgroundRefresh.run(defaults,scheduledAt:tick,read:{ _,_ in
            Issue.record("期次测试不应读取订阅")
            return []
        })
    }
}

@MainActor struct ScheduleIntegrityTests {
    @Test func wakeBeforeGrantAndAfterRevocation() async throws {
        let fixture = try ScheduleFixture()
        let manual = Subscription(title:"手动订阅",kind:"信息",url:fixture.feed.url.appendingPathComponent("manual"))
        fixture.jobs.subscriptions.append(manual)
        let read: @Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = { feed,_ in
            await fixture.read(feed)
        }
        let before = fixture.state()
        await BackgroundRefresh.run(fixture.defaults,read:read)
        #expect(fixture.requests.isEmpty)
        #expect(fixture.state() == before)
        #expect(try await LocalLibrary.scan(fixture.location).files.isEmpty)

        try await fixture.configure(true)
        await BackgroundRefresh.run(fixture.defaults,read:read)
        let first = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(first.articles.isEmpty)
        #expect(fixture.state().outcome != nil)
        await BackgroundRefresh.run(fixture.defaults,read:read)
        let next = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(next.articles.map(\.id) == first.articles.map(\.id))

        let enabled = fixture.state()
        await #expect(throws: URLError.self) {
            try await BackgroundRefresh.configure(false,library:fixture.location,defaults:fixture.defaults) { requested in
                #expect(!requested)
                #expect(BackgroundRefresh.target(fixture.defaults) == nil)
                throw URLError(.unknown)
            }
        }
        await BackgroundRefresh.run(fixture.defaults,read:read)
        #expect(fixture.requests == [fixture.feed.id])
        #expect(fixture.state() == enabled)
        #expect(try await LocalLibrary.scan(fixture.location).files.isEmpty)
    }

    @Test(arguments:[false,true])
    func revocationWhileReadingSkipsFailureAndRetry(transient:Bool) async throws {
        let fixture = try ScheduleFixture()
        try await fixture.configure(true)
        await BackgroundRefresh.run(fixture.defaults,read:{ feed,_ in
            _ = await fixture.read(feed)
            try await fixture.configure(false)
            throw URLError(transient ? .timedOut : .notConnectedToInternet)
        })

        let state = fixture.state()
        #expect(fixture.requests == [fixture.feed.id])
        #expect(state.pending == [fixture.feed.id.uuidString])
        #expect(state.outcome == nil)
        #expect(state.backlog == nil)
        #expect(state.status == nil)
        #expect(try await LocalLibrary.scan(fixture.location).files.isEmpty)
    }

    @Test func revocationDuringMediaFailurePreservesThePublishedNote() async throws {
        let fixture = try ScheduleFixture()
        try await fixture.configure(true)
        let grant = try #require(BackgroundRefresh.authorization(fixture.defaults))
        let library = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        let feed = Subscription(title:"隔离播客",kind:"播客",url:fixture.feed.url,download:true)
        let entry = FeedParser.Entry(title:"附件测试",body:"测试内容",key:"audio",
                                     enclosure:"https://example.invalid/audio.wav")
        do {
            _ = try await LocalTasks.update(feed,library:library,
                authorized:{BackgroundRefresh.authorization(fixture.defaults) == grant},
                read:{ _,_ in [entry] },
                fetch:{ _,_,_ in
                    try await fixture.configure(false)
                    throw URLError(.notConnectedToInternet)
                })
            Issue.record("撤权后的附件请求应中止")
        } catch is CancellationError {}
        let preview = try await LocalLibrary.scan(fixture.location)
        #expect(preview.files.count == 1)
        #expect(preview.attachments == 0)
        let result = try await LocalLibrary.load(preview)
        #expect(result.articles.first?.meta.audio == "")
    }

    @Test(arguments:[false,true])
    func interruptedNoteBatchCheckpointsOnlyWithCurrentGrant(revoke:Bool) async throws {
        let fixture=try ScheduleFixture()
        try await fixture.configure(true)
        let grant=try #require(BackgroundRefresh.authorization(fixture.defaults))
        let lib=try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        let feed=fixture.feed
        let first=FeedParser.Entry(title:"A",body:"首篇正文",key:"a")
        let second=FeedParser.Entry(title:"B",body:"第二篇正文",key:"b")
        let path=first.path(in:lib,for:feed)
        let file=fixture.location.folder.appendingPathComponent(path)
        var interrupted=false
        let task=Task {
            try await LocalTasks.update(feed,library:lib,record:{ rows in
                fixture.jobs.results[feed.id]=rows
                fixture.jobs.persist(feed)
            },authorized:{
                if !interrupted && FileManager.default.fileExists(atPath:file.path) {
                    interrupted=true
                    if revoke {
                        fixture.defaults.removeObject(forKey:BackgroundRefresh.key)
                        _ = fixture.defaults.synchronize()
                    } else {
                        withUnsafeCurrentTask {$0?.cancel()}
                    }
                }
                return BackgroundRefresh.isCurrent(grant,defaults:fixture.defaults)
            },read:{_,_ in [first,second]})
        }
        do {
            _=try await task.value
            Issue.record("发布 A 后应中止当前批次")
        } catch is CancellationError {}
        #expect(interrupted)
        let saved=try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(saved.articles.map(\.title)==["A"])
        let reopened=LibraryJobs(fixture.location,defaults:fixture.defaults)
        if revoke {
            #expect(fixture.state().outcome == nil)
        } else {
            #expect(reopened.results[feed.id]?.map(\.path)==[path])
        }
    }

    @Test func retryIncludesPreviouslyPublishedRowsWithTheNewRows() async throws {
        let fixture=try ScheduleFixture()
        try await fixture.configure(true)
        let feed=fixture.feed
        let first=FeedParser.Entry(title:"A",body:"首篇正文",key:"a")
        let second=FeedParser.Entry(title:"B",body:"第二篇正文",key:"b")
        await BackgroundRefresh.run(fixture.defaults,read:{_,_ in
            throw FeedSource.IncompleteArticles(entries:[first],failures:1)
        })
        #expect(fixture.state().pending == [feed.id.uuidString])
        #expect(LibraryJobs(fixture.location,defaults:fixture.defaults).results[feed.id]?.map(\.title)==["A"])

        await BackgroundRefresh.run(fixture.defaults,scheduledAt:Date().addingTimeInterval(3601),read:{_,_ in [first,second]})
        let reopened=LibraryJobs(fixture.location,defaults:fixture.defaults)
        #expect(reopened.results[feed.id]?.map(\.title)==["A","B"])
        #expect(fixture.state().pending == [])
        #expect(try await LocalLibrary.scan(fixture.location).files.isEmpty)
    }

    @Test func returningToAInvalidatesInFlightAndReplayedGrants() async throws {
        let fixture = try ScheduleFixture()
        let b = try LibraryLocation(WorkflowTests().root())
        try await fixture.configure(true)
        let original = try #require(BackgroundRefresh.authorization(fixture.defaults))
        await BackgroundRefresh.run(fixture.defaults,read:{ feed,_ in
            try await fixture.configure(true,location:b)
            try await fixture.configure(true)
            return await fixture.read(feed)
        })
        let current = try #require(BackgroundRefresh.authorization(fixture.defaults))
        #expect(current.location == original.location)
        #expect(current != original)
        let interrupted = fixture.state()
        #expect(interrupted.pending == [fixture.feed.id.uuidString])
        #expect(interrupted.outcome == nil && interrupted.backlog == nil && interrupted.status == nil)
        #expect(try await LocalLibrary.scan(fixture.location).files.isEmpty)

        let read: @Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = { feed,_ in
            await fixture.read(feed)
        }
        await fixture.jobs.perform([fixture.feed],media:nil,automatic:true,grant:original,read:read)
        #expect(fixture.requests == [fixture.feed.id])
        #expect(fixture.state() == interrupted)

        await BackgroundRefresh.run(fixture.defaults,read:read)
        #expect(fixture.requests == [fixture.feed.id,fixture.feed.id])
        #expect(fixture.state().pending == [])
        #expect(try await LocalLibrary.scan(fixture.location).files.isEmpty)
        #expect(try await LocalLibrary.scan(b).files.isEmpty)
    }

    @Test(arguments:[false,true])
    func manualAndTimerShareTheLibraryLock(timerFirst:Bool) async throws {
        let fixture = try ScheduleFixture()
        try await fixture.configure(true)
        let read: @Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = { feed,_ in
            await fixture.collide(withTimer:!timerFirst)
            return await fixture.read(feed)
        }
        if timerFirst {
            await BackgroundRefresh.run(fixture.defaults,read:read)
        } else {
            await fixture.jobs.perform([fixture.feed],media:nil,automatic:false,read:read)
        }
        #expect(fixture.requests == [fixture.feed.id])
        #expect(fixture.state().pending == [])
        #expect(fixture.state().outcome != nil)
        #expect(try await LocalLibrary.scan(fixture.location).files.count == (timerFirst ? 0:1))
    }

    @Test func scheduledSettingsAreCapturedBeforeReading() async throws {
        let fixture = try ScheduleFixture()
        let calendar = Calendar.current
        let reference = try #require(calendar.date(from:DateComponents(year:2025,month:12,day:31)))
        let week = try #require(calendar.dateInterval(of:.weekOfYear,for:reference))
        let last = try #require(calendar.date(byAdding:.day,value:-1,to:week.end))
        let evening = try #require(calendar.date(bySettingHour:20,minute:0,second:0,of:last))
        try seed(fixture.location,day:6,date:last)
        fixture.jobs.daily = true
        await fixture.jobs.perform([fixture.feed],media:nil,automatic:false,scheduled:true,scheduledAt:evening,read:{ feed,_ in
            await MainActor.run {
                fixture.jobs.daily = false
                fixture.jobs.weekly = true
                return fixture.read(feed)
            }
        })
        let result = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(result.articles.filter{$0.kind == "简报"}.count == 1)
        #expect(result.articles.allSatisfy{$0.kind != "报告"})
    }

    @Test func issuesFollowLocalDayAndWeekBoundaries() async throws {
        let fixture = try ScheduleFixture()
        fixture.jobs.subscriptions = []
        fixture.jobs.daily = true
        fixture.jobs.weekly = true
        try await fixture.configure(true)
        let calendar = Calendar.current
        let reference = try #require(calendar.date(from:DateComponents(year:2025,month:12,day:31)))
        let start = try #require(calendar.dateInterval(of:.weekOfYear,for:reference)?.start)
        var weeklyText: [String:String]?
        for day in 5...7 {
            let date = try #require(calendar.date(byAdding:.day,value:day,to:start))
            try seed(fixture.location,day:day,date:date)
            for hour in 19...21 {
                let tick = try #require(calendar.date(bySettingHour:hour,minute:0,second:0,of:date))
                await BackgroundRefresh.run(fixture.defaults,scheduledAt:tick,read:{ _,_ in
                    Issue.record("期次测试不应读取订阅")
                    return []
                })
                let result = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
                let reports = result.articles.filter{$0.kind == "报告"}
                #expect(result.articles.filter{$0.kind == "简报"}.count == day-5+(hour >= 20 ? 1:0))
                #expect(reports.count == (day == 7 || (day == 6 && hour >= 20) ? 1:0))
                if day == 6 && hour == 20 {
                    weeklyText = try #require(reports.first?.originals)
                }
                #expect(reports.first?.originals == weeklyText)
            }
        }
    }

    @Test(arguments:[false,true])
    func lastWeeklyWakeBlockedByManualRefresh(replaceGrant:Bool) async throws {
        let fixture = try ScheduleFixture()
        fixture.jobs.subscriptions = []
        fixture.jobs.weekly = true
        try await fixture.configure(true)
        let calendar = Calendar.current
        let reference = try #require(calendar.date(from:DateComponents(year:2025,month:12,day:31)))
        let week = try #require(calendar.dateInterval(of:.weekOfYear,for:reference))
        let lastDay = try #require(calendar.date(byAdding:.day,value:-1,to:week.end))
        let lastWake = try #require(calendar.date(bySettingHour:23,minute:0,second:0,of:lastDay))
        try seed(fixture.location,day:6,date:lastDay)

        await fixture.jobs.perform([fixture.feed],media:nil,automatic:false,update:{ _,_ in
            await fixture.runPeriod(at:lastWake)
            return 0
        })
        let afterCollision = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(afterCollision.articles.allSatisfy{$0.kind != "报告"})

        if replaceGrant {
            try await fixture.configure(false)
            try await fixture.configure(true)
        }
        try seed(fixture.location,day:7,date:week.end)
        let nextWake = week.end.addingTimeInterval(2*3600)
        await fixture.runPeriod(at:nextWake)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        let reports = reopened.articles.filter{$0.kind == "报告"}
        if replaceGrant {
            #expect(reports.isEmpty)
            return
        }

        #expect(reports.count == 1)
        let report = try #require(reports.first)
        let parts = calendar.dateComponents([.year,.month,.day],from:week.start)
        let stamp = String(format:"%04d-%02d-%02d",parts.year ?? 0,parts.month ?? 0,parts.day ?? 0)
        #expect(report.title == PeriodicReview.editionTitle(weekly: true, stamp: stamp) && report.title.hasPrefix("周复盘："))
        let text = try #require(report.originals.values.first)
        #expect(text.contains("第 6 天"))
        #expect(!text.contains("第 7 天"))
        #expect(text.contains("spark_period_through: \(lastWake.timeIntervalSince1970)"))
        #expect(text.contains(nextWake.ISO8601Format()))

        await fixture.runPeriod(at:nextWake.addingTimeInterval(3600))
        let repeated = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(repeated.articles.filter{$0.kind == "报告"}.map(\.originals) == [report.originals])
    }

    @Test func foregroundWeeklyScheduleDoesNotReplayAnAuthorizedMissedWeek() async throws {
        let fixture=try ScheduleFixture()
        fixture.jobs.subscriptions=[]
        fixture.jobs.weekly=true
        try await fixture.configure(true)
        let calendar=Calendar.current
        let reference=try #require(calendar.date(from:DateComponents(year:2025,month:12,day:31)))
        let week=try #require(calendar.dateInterval(of:.weekOfYear,for:reference))
        let lastDay=try #require(calendar.date(byAdding:.day,value:-1,to:week.end))
        let beforeCutoff=try #require(calendar.date(bySettingHour:19,minute:59,second:0,of:lastDay))
        try seed(fixture.location,day:6,date:lastDay)
        await fixture.runPeriod(at:beforeCutoff)
        let nextWake=week.end.addingTimeInterval(3600)
        await fixture.jobs.perform([],media:nil,automatic:false,scheduled:true,scheduledAt:nextWake)
        let foreground=try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(foreground.articles.allSatisfy{$0.kind != "报告"})

        await fixture.runPeriod(at:nextWake)
        let background=try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(background.articles.filter{$0.kind == "报告"}.count == 1)
    }

    @Test func ungrantedForegroundWeeklyScheduleRunsAtCutoffWithoutReplay() async throws {
        let fixture=try ScheduleFixture()
        fixture.jobs.subscriptions=[]
        fixture.jobs.weekly=true
        let calendar=Calendar.current
        let reference=try #require(calendar.date(from:DateComponents(year:2025,month:12,day:31)))
        let week=try #require(calendar.dateInterval(of:.weekOfYear,for:reference))
        let lastDay=try #require(calendar.date(byAdding:.day,value:-1,to:week.end))
        let cutoff=try #require(calendar.date(bySettingHour:20,minute:0,second:0,of:lastDay))
        try seed(fixture.location,day:6,date:lastDay)

        await fixture.jobs.perform([fixture.feed],media:nil,automatic:false,update:{_,_ in
            await fixture.jobs.perform([],media:nil,automatic:false,scheduled:true,scheduledAt:cutoff)
            return 0
        })
        await fixture.jobs.perform([],media:nil,automatic:false,scheduled:true,scheduledAt:week.end)
        let afterCollision=try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(afterCollision.articles.allSatisfy{$0.kind != "报告"})

        await fixture.jobs.perform([],media:nil,automatic:false,scheduled:true,scheduledAt:cutoff)
        let atCutoff=try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(atCutoff.articles.filter{$0.kind == "报告"}.count == 1)
    }

    @Test func anotherProcessCanRevokeBeforePeriodPublication() async throws {
        let fixture = try ScheduleFixture(systemSuite:true)
        try await fixture.configure(true)
        let grant = try #require(BackgroundRefresh.authorization(fixture.defaults))
        let now = Date()
        let day = Calendar.current.startOfDay(for:now)
        try seed(fixture.location,day:0,date:day.addingTimeInterval(-3600))
        let library = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        let reportFolder = fixture.location.folder.appendingPathComponent("Spark/报告/简报",isDirectory:true)
        var checks = 0
        do {
            _ = try PeriodicReview.generate(library,weekly:false,now:now,checkAuthorization:{
                checks += 1
                if checks == 2 {
                    let staged = try FileManager.default.contentsOfDirectory(atPath:reportFolder.path)
                    try #require(staged.contains{$0.hasPrefix(".spark2-") && $0.hasSuffix(".bak")})
                    let other = Process()
                    other.executableURL = URL(fileURLWithPath:"/usr/bin/defaults")
                    other.arguments = ["write",testSuite(fixture.suiteName),BackgroundRefresh.key,"-data","00"]
                    try other.run()
                    other.waitUntilExit()
                    try #require(other.terminationStatus == 0)
                }
                guard BackgroundRefresh.isCurrent(grant,defaults:fixture.defaults) else {throw CancellationError()}
            })
            Issue.record("撤权后仍发布周期摘录")
        } catch is CancellationError {}
        #expect(checks == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath:reportFolder.path).isEmpty)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(fixture.location))
        #expect(reopened.articles.map(\.title) == ["第 0 天"])
    }

    private func seed(_ location:LibraryLocation,day:Int,date:Date) throws {
        let path = "Spark/信息/day\(day).md"
        try LibraryWriter.write(location,path:path,text:"# 第 \(day) 天\n\n本日资料")
        try FileManager.default.setAttributes([.modificationDate:date.addingTimeInterval(3600)],
                                              ofItemAtPath:location.folder.appendingPathComponent(path).path)
    }
}
