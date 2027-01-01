import Foundation
import Testing
@testable import SparkMac

@MainActor struct LocalAutomationTests {
    @Test func discoverOnce() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let prefs=WorkerPreferences(location.folder)
        let jobs=LibraryJobs(location,defaults:prefs)
        let feed=Subscription(title:"隔离",kind:"信息",url:URL(string:"https://example.invalid")!,automatic:true,download:true,interval:360)
        jobs.subscriptions=[feed]
        #expect(prefs.synchronize())
        #expect(jobs.stillScheduled(feed))
        let now=Date()
        await jobs.perform([feed],media:nil,automatic:false,scheduled:true,scheduledAt:now,read:{_,_ in
            [.init(title:"发现",body:"正文",key:"one")]
        })
        // What a check newly finds goes to the shelf at once.
        #expect(jobs.results[feed.id]?.first?.status == .stored)
        #expect(jobs.subscriptions.first?.nextCheck == now.addingTimeInterval(21600))
        let other=LibraryJobs(location,defaults:prefs)
        for tick in [0,21599,21600] {
            await other.perform([feed],media:nil,automatic:false,scheduled:true,scheduledAt:now.addingTimeInterval(Double(tick)),read:{_,_ in []})
            #expect(other.completed == (tick==21600 ? 1:0))
        }
        // It is saved and no longer listed by the source, so nothing of it stays in the results.
        #expect(other.results[feed.id]?.count==0)
        jobs.subscriptions[0].automatic=false
        #expect(!other.stillScheduled(feed))
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(library.records.count==1)
    }

    @Test func futureOnly() {
        let now=Date()
        var feed=Subscription(title:"隔离",kind:"播客",url:URL(string:"https://example.invalid")!,automatic:true,format:"youtube")
        var row=FeedResult(.init(title:"节目",published:now.addingTimeInterval(-60).ISO8601Format()),path:"a",video:"abcdefghijk",status:.pending)
        #expect(feed.minutes==60)
        #expect(!feed.eligible(row,now:now))
        feed.captionsSince=now
        #expect(!feed.eligible(row,now:now))
        feed.captionsSince=now.addingTimeInterval(-120)
        #expect(feed.eligible(row,now:now))
        row.ignored=true
        #expect(!feed.eligible(row,now:now))
        row.ignored=false
        feed.kind="会议"
        #expect(!feed.eligible(row,now:now))
    }
}

extension LocalAutomationTests {
    @Test func pauseResumeAndCancel() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let workspace=Workspace(local:library,defaults:WorkerPreferences(location.folder))
        let jobs=try #require(workspace.jobs)
        let feeds=(0...100).map { Subscription(title:"来源\($0)",kind:"信息",url:URL(string:"https://example.invalid/\($0)")!) }
        jobs.subscriptions=feeds
        jobs.checkSubscriptions(feeds,workspace:workspace,read:{_,_ in []})
        jobs.checksPaused=true
        await Task.yield()
        #expect(jobs.completed==0 && jobs.checkingBatch)
        jobs.checksPaused=false
        await jobs.task?.value
        #expect(jobs.completed==101 && !jobs.busy)
        jobs.checkSubscriptions(jobs.subscriptions,workspace:workspace,read:{_,_ in []})
        jobs.checksPaused=true
        jobs.task?.cancel()
        await jobs.task?.value
        #expect(jobs.completed==0 && !jobs.checksPaused && !jobs.busy)
    }
}
