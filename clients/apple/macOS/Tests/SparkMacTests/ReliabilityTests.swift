import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor struct ReliabilityTests {
    @Test func focusAndLabels() async throws { try await checkWindow(checkAX:false) }
    @Test
    func accessibilityTree() async throws { try await checkWindow(checkAX:true) }

    private func checkWindow(checkAX:Bool) async throws {
        _=NSApplication.shared
        let ws=Workspace(local:try AcceptanceTests().sample())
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
            var visited=Set<ObjectIdentifier>()
            // SwiftUI nodes implement AX selectors without necessarily declaring
            // conformance to NSAccessibilityProtocol. Traverse both kinds of nodes.
            func walk(_ node:AnyObject, inSearch:Bool=false) {
                guard visited.insert(ObjectIdentifier(node)).inserted else {return}
                let id=node.accessibilityIdentifier?()
                let label=node.accessibilityLabel?()
                if let id,!id.isEmpty {ids.insert(id)}
                if let label,!label.isEmpty {labels.insert(label)}
                let search=inSearch || id=="library.search"
                if search, node.accessibilityRole?() == .textField {searchFields+=1}
                for child in node.accessibilityChildren?() ?? [] {
                    walk(child as AnyObject,inSearch:search)
                }
            }
            walk(window)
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
        let prefs=try #require(UserDefaults(suiteName:"Periodic."+UUID().uuidString))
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

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_SOAK_SECONDS"] != nil))
    func repeatedRefresh() async throws {
        let seconds=try #require(Int(ProcessInfo.processInfo.environment["SPARK_SOAK_SECONDS"] ?? ""))
        let loc=try LibraryLocation(WorkflowTests().root())
        let prefs=try #require(UserDefaults(suiteName:"soak."+UUID().uuidString))
        let feed=Subscription(title:"隔离源",kind:"信息",url:URL(string:"https://example.org/feed")!,automatic:true)
        let initial=LibraryJobs(loc,defaults:prefs)
        initial.subscriptions=[feed]
        prefs.set(try JSONEncoder().encode(loc),forKey:BackgroundRefresh.key)
        let start=ContinuousClock.now
        var lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        var cycle=0
        var peaks=[Int]()
        repeat {
            let ordinal=cycle
            await BackgroundRefresh.run(prefs) { source,library in
                if ordinal%10==0 {throw URLError(.notConnectedToInternet)}
                let entries=(0..<50).map {FeedParser.Entry(title:"第 \($0) 篇",body:"跨日测试",key:String($0))}
                return try LocalTasks.store(source,library:library,entries:entries)
            }
            let reopened=LibraryJobs(loc,defaults:prefs)
            #expect(reopened.unfinished.count==(cycle%10==0 ? 1:0))
            lib=try await LocalLibrary.load(LocalLibrary.scan(loc),replacing:lib)
            if cycle>0 {#expect(lib.articles.count==50)}
            if cycle%20==0 {
                var stats=rusage()
                getrusage(RUSAGE_SELF,&stats)
                peaks.append(Int(stats.ru_maxrss))
                print("SOAK",cycle,stats.ru_maxrss,lib.articles.count)
            }
            cycle+=1
            try await Task.sleep(for:.milliseconds(300))
        } while start.duration(to:.now) < .seconds(seconds)
        print("SOAK end",cycle,peaks.last ?? 0,start.duration(to:.now))
        try #require(cycle>=80 && peaks.count>=4)
        #expect(peaks[1]>0)
        #expect((peaks.last ?? 0)-peaks[1] < 96*1024*1024)
    }
}
