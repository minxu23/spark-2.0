import AppKit
import Darwin
import SwiftUI
import Testing
@testable import SparkMac

@MainActor struct ReliabilityTests {
    @Test func focusAndLabels() async throws { try await checkWindow(checkAX:false) }
    @Test
    func accessibilityTree() async throws { try await checkWindow(checkAX:true) }

    private func checkWindow(checkAX:Bool) async throws {
        _=NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: testSuite("ReliabilityWindowTests.\(UUID())")))
        let ws=Workspace(local:try AcceptanceTests().sample(), defaults: defaults)
        ws.go(.library)
        let root=WorkspaceView(workspace:ws).environment(ReaderPreferences(defaults:nil)).frame(width:1260,height:800)
        // The offscreen SwiftPM host has no active accessibility client.
        // Request SwiftUI's accessibility tree only in the AX fixture.
        let host=NSHostingView(rootView:root.transformEnvironment(\.accessibilityEnabled) { enabled in
            if checkAX { enabled=true }
        })
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1260,height:800),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=host
        defer {window.close()}
        window.displayIfNeeded()
        try await Task.sleep(for:.milliseconds(320))
        if checkAX {
            var ids=Set<String>()
            var labels=Set<String>()
            var searchFields=0
            for _ in 0..<60 {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                ids.removeAll()
                labels.removeAll()
                searchFields=0
                var visited=[ObjectIdentifier:AnyObject]()
                // SwiftUI can expose hosted controls through AppKit subviews
                // or scroll-area contents in addition to AXChildren.
                func walk(_ node:AnyObject, inSearch:Bool=false) {
                    guard visited.updateValue(node, forKey:ObjectIdentifier(node)) == nil else {return}
                    let id=node.accessibilityIdentifier?()
                    let label=node.accessibilityLabel?()
                    if let id,!id.isEmpty {ids.insert(id)}
                    if let label,!label.isEmpty {labels.insert(label)}
                    let search=inSearch || id=="library.search"
                    if search, node.accessibilityRole?() == .textField {searchFields+=1}
                    var children=(node.accessibilityChildren?() ?? []).map { $0 as AnyObject }
                    if node.accessibilityRole?() == .scrollArea, let object=node as? NSObject {
                        for name in ["accessibilityVisibleChildren", "accessibilityContents"] {
                            let selector=NSSelectorFromString(name)
                            if object.responds(to:selector),
                               let elements=object.perform(selector)?.takeUnretainedValue() as? [AnyObject] {
                                children.append(contentsOf:elements)
                            }
                        }
                    }
                    for child in children { walk(child,inSearch:search) }
                    if !search, let view=node as? NSView {
                        for subview in view.subviews { walk(subview) }
                    }
                }
                walk(window)
                walk(host)
                if ids.contains("library.search"), labels.contains(ShelfPage.prompt(ws.libraryScope)),
                   labels.contains("书架"), searchFields > 0 { break }
                try await Task.sleep(for:.milliseconds(50))
            }
            #expect(ids.contains("library.search"))
            #expect(labels.contains("书架"))
            #expect(labels.contains(ShelfPage.prompt(ws.libraryScope)))
            #expect(searchFields==1)
            return
        }
        let event=try #require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"k",charactersIgnoringModifiers:"k",isARepeat:false,keyCode:40))
        let handled=window.performKeyEquivalent(with:event)
        for _ in 0..<60 {
            if window.firstResponder is NSTextView {break}
            try await Task.sleep(for:.milliseconds(100))
        }
        #expect(handled && ws.shelfSearchRequest==1)
        let editor=try #require(window.firstResponder as? NSTextView)
        editor.insertText("检索词",replacementRange:NSRange(location:0,length:0))
        try await Task.sleep(for:.milliseconds(120))
        #expect(ws.shelfQuery=="检索词")
        let jump=try #require(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"j",charactersIgnoringModifiers:"j",isARepeat:false,keyCode:38))
        let jumped=window.performKeyEquivalent(with:jump)
        try await Task.sleep(for:.milliseconds(180))
        #expect(jumped && ws.route.space == .review)
    }

    @Test func scheduledRollover() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let prefs=try #require(UserDefaults(suiteName:testSuite("Periodic."+UUID().uuidString)))
        let jobs=LibraryJobs(loc,defaults:prefs)
        jobs.daily=true
        jobs.weekly=true
        prefs.set(try JSONEncoder().encode(loc),forKey:BackgroundRefresh.key)
        let calendar=Calendar.current
        let start=try #require(calendar.dateInterval(of:.weekOfYear,for:Date())?.start)
        for day in [5,6,7] {
            let date=try #require(calendar.date(byAdding:.day,value:day,to:start))
            let path="Spark/信息/day\(day).md"
            try LibraryWriter.write(loc,path:path,text:"# 第 \(day) 天\n\n本日内容")
            try FileManager.default.setAttributes([.modificationDate:date.addingTimeInterval(3600)],ofItemAtPath:loc.folder.appendingPathComponent(path).path)
            for hour in [19,20,21] {
                let tick=try #require(calendar.date(bySettingHour:hour,minute:0,second:0,of:date))
                await BackgroundRefresh.run(prefs,scheduledAt:tick)
                let result=try await LocalLibrary.load(LocalLibrary.scan(loc))
                #expect(result.articles.filter{$0.kind=="简报"}.count==day-5+(hour>=20 ? 1:0))
                #expect(result.articles.filter{$0.kind=="报告"}.count==(day>6 || (day==6 && hour>=20) ? 1:0))
            }
        }
    }

    @Test func hourlySamplingRejectsMissedWindows() throws {
        var stalled = HourlySampling()
        let beforeFirstHour = try stalled.sampleDue(at: .seconds(3599))
        #expect(!beforeFirstHour)
        #expect(throws: HourlySampling.Gap(missedHours: 1...1)) {
            _ = try stalled.sampleDue(at: .seconds(7201))
        }

        var regular = HourlySampling()
        let firstHour = try regular.sampleDue(at: .seconds(3600))
        let sameHour = try regular.sampleDue(at: .seconds(3601))
        let secondHour = try regular.sampleDue(at: .seconds(7200))
        #expect(firstHour)
        #expect(!sameHour)
        #expect(secondHour)
        #expect(throws: HourlySampling.Gap(missedHours: 3...4)) {
            _ = try regular.sampleDue(at: .seconds(18001))
        }
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_SOAK_SECONDS"] != nil))
    func repeatedRefresh() async throws {
        let seconds=try #require(Int(ProcessInfo.processInfo.environment["SPARK_SOAK_SECONDS"] ?? ""))
        let loc=try LibraryLocation(WorkflowTests().root())
        let prefs=try #require(UserDefaults(suiteName:testSuite("soak."+UUID().uuidString)))
        let feed=Subscription(title:"隔离源",kind:"信息",url:URL(string:"https://example.org/feed")!,automatic:true)
        let initial=LibraryJobs(loc,defaults:prefs)
        initial.subscriptions=[feed]
        prefs.set(try JSONEncoder().encode(loc),forKey:BackgroundRefresh.key)

        let start = RefreshSample()
        var windowStart = start
        var hourlySampling = HourlySampling()
        var cycle = 0
        var peakSamples = 0
        var peakAtCycle20 = 0
        var lastSampledPeak = 0
        var pending = 0
        var maxPending = 0
        var lastSuccess: Date?
        var offlineSince: ContinuousClock.Instant?
        var recoveryCount = 0
        var recoveryTotal = 0.0
        var recoveryMax = 0.0

        func report(_ phase: String, sample: RefreshSample) {
            let elapsed = Self.seconds(start.tick.duration(to: sample.tick))
            let interval = Self.seconds(windowStart.tick.duration(to: sample.tick))
            let intervalCPU = sample.cpuSeconds.flatMap { cpu in windowStart.cpuSeconds.map { cpu - $0 } }
            let cpuPercent = interval > 0 ? intervalCPU.map { 100 * $0 / interval } : nil
            let recoveryMean = recoveryCount > 0 ? recoveryTotal / Double(recoveryCount) : nil
            let pendingAge = offlineSince.map { Self.seconds($0.duration(to: sample.tick)) }
            func decimal(_ value: Double?) -> String { value.map { String(format: "%.3f", $0) } ?? "n/a" }

            print("SOAK \(phase)", "at=\(sample.date.ISO8601Format())", "target_s=\(seconds)",
                  "elapsed_s=\(decimal(elapsed))", "interval_s=\(decimal(interval))", "cycles=\(cycle)",
                  "process_cpu_s=\(decimal(sample.cpuSeconds))", "interval_cpu_pct=\(decimal(cpuPercent))",
                  "rss_bytes=\(sample.residentBytes.map { String($0) } ?? "n/a")",
                  "process_peak_rss_bytes=\(sample.peakBytes.map { String($0) } ?? "n/a")",
                  "peak_samples=\(peakSamples)", "cycle20_peak_rss_bytes=\(peakAtCycle20)",
                  "last_sampled_peak_rss_bytes=\(lastSampledPeak)", "pending=\(pending)", "max_pending=\(maxPending)",
                  "last_success=\(lastSuccess?.ISO8601Format() ?? "n/a")", "recoveries=\(recoveryCount)",
                  "recovery_mean_s=\(decimal(recoveryMean))", "recovery_max_s=\(decimal(recoveryCount > 0 ? recoveryMax : nil))",
                  "offline_pending_s=\(decimal(pendingAge))")
        }

        report("start", sample: start)
        defer { report("end", sample: RefreshSample()) }
        var lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        while true {
            let offline = cycle % 10 == 0
            await BackgroundRefresh.run(prefs) { source,library in
                if offline {throw URLError(.notConnectedToInternet)}
                let entries=(0..<50).map {FeedParser.Entry(title:"第 \($0) 篇",body:"跨日测试",key:String($0))}
                return try LocalTasks.store(source,library:library,entries:entries)
            }
            let reopened=LibraryJobs(loc,defaults:prefs)
            pending = reopened.unfinished.count
            maxPending = max(maxPending, pending)
            // Stop on a broken invariant so an overnight run records the first failure once.
            try #require(pending == (offline ? 1 : 0), "刷新轮次 \(cycle)")
            let observedAt = ContinuousClock.now
            if offline {
                offlineSince = observedAt
            } else {
                let outcome = try #require(reopened.subscriptions.first { $0.id == feed.id })
                let succeededAt = try #require(outcome.lastChecked)
                try #require(outcome.failed == false && succeededAt != lastSuccess, "刷新轮次 \(cycle)")
                lastSuccess = succeededAt
                // Time from observing a persisted pending item to observing a fresh success and empty queue.
                if let outageStart = offlineSince {
                    let delay = Self.seconds(outageStart.duration(to: observedAt))
                    recoveryCount += 1
                    recoveryTotal += delay
                    recoveryMax = max(recoveryMax, delay)
                    offlineSince = nil
                }
            }
            lib=try await LocalLibrary.load(LocalLibrary.scan(loc),replacing:lib)
            if cycle > 0 { try #require(lib.articles.count == 50, "刷新轮次 \(cycle)") }
            if cycle % 20 == 0 {
                let usage = try #require(Self.processUsage())
                lastSampledPeak = Int(usage.ru_maxrss)
                if cycle == 20 { peakAtCycle20 = lastSampledPeak }
                peakSamples += 1
            }
            cycle += 1
            try await Task.sleep(for: .milliseconds(300))
            let tick = ContinuousClock.now
            let elapsed = start.tick.duration(to: tick)
            if try hourlySampling.sampleDue(at: elapsed) {
                let sample = RefreshSample(tick: tick)
                report("hour", sample: sample)
                windowStart = sample
                maxPending = pending
                recoveryCount = 0
                recoveryTotal = 0
                recoveryMax = 0
            }
            if elapsed >= .seconds(seconds) { break }
        }
        try #require(cycle >= 80 && peakSamples >= 4)
        #expect(peakAtCycle20 > 0)
        #expect(lastSampledPeak - peakAtCycle20 < 96 * 1024 * 1024)
    }

    private struct HourlySampling {
        struct Gap: Error, Equatable, CustomStringConvertible {
            let missedHours: ClosedRange<Int64>

            var description: String { "长稳测试缺少每小时采样（漏采小时序号 \(missedHours)）" }
        }

        private var nextHour: Int64 = 1

        mutating func sampleDue(at elapsed: Duration) throws -> Bool {
            let hour = elapsed.components.seconds / 3600
            guard hour >= nextHour else { return false }
            guard hour == nextHour else {
                throw Gap(missedHours: nextHour...(hour - 1))
            }
            nextHour += 1
            return true
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private nonisolated static func processUsage() -> rusage? {
        var usage = rusage()
        return getrusage(RUSAGE_SELF, &usage) == 0 ? usage : nil
    }

    private struct RefreshSample {
        let tick: ContinuousClock.Instant
        let date = Date()
        let cpuSeconds: Double?
        let residentBytes: UInt64?
        let peakBytes: Int?

        init(tick: ContinuousClock.Instant = .now) {
            self.tick = tick
            let usage = ReliabilityTests.processUsage()
            cpuSeconds = usage.map {
                Double($0.ru_utime.tv_sec) + Double($0.ru_stime.tv_sec)
                    + (Double($0.ru_utime.tv_usec) + Double($0.ru_stime.tv_usec)) / 1e6
            }
            peakBytes = usage.map { Int($0.ru_maxrss) }

            var info = mach_task_basic_info()
            let capacity = MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size
            var count = mach_msg_type_number_t(capacity)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { buffer in
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), buffer, &count)
                }
            }
            residentBytes = result == KERN_SUCCESS ? info.resident_size : nil
        }
    }
}
