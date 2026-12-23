import Foundation
import Testing
@testable import SparkMac

@Suite(.serialized) struct SubscriptionPlanTests {
    private func isolatedSample()throws -> LibraryLocation {
        let path=try #require(ProcessInfo.processInfo.environment["SUB_SAMPLE"])
        try #require(path.wholeMatch(of:/\/private\/tmp\/sub\.[A-Za-z0-9]+\/sample/) != nil)
        let location=try LibraryLocation(URL(fileURLWithPath:path))
        try #require(location.folder.path==path)
        return location
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["SUB_SAMPLE"] != nil)) func discoveryAndScope() async throws {
        let location=try isolatedSample()
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"隔离样例",kind:"播客",url:URL(string:"https://www.youtube.com/@fixture")!,format:"youtube")
        let entries=["https://youtu.be/ZZZZZZZZZZ1","https://www.youtube.com/watch?v=ZZZZZZZZZZ1&list=f"].map{FeedParser.Entry(title:"节目",link:$0)}
        let rows=try FeedResult.discover(entries,feed:feed,library:library,previous:[],index:EpisodeIndex(library))
        #expect(rows.count==1)
        #expect(rows.first?.older==true)
        #expect(rows.pendingIDs.isEmpty)
    }
}

extension SubscriptionPlanTests {
    @Test func hundredSourcesKeepScopedChanges() throws {
        let feeds=(0..<100).map{Subscription(title:"组\($0)",kind:"播客",url:URL(string:"https://example.org/\($0)")!,format:"youtube",ignored:["保留","https://youtu.be/ZZZZZZZZZZ1?t=2"])}
        var row=FeedResult(.init(title:"节目"),path:"a",video:"ZZZZZZZZZZ1",status:.pending)
        row.ignored=true
        let second=FeedResult(.init(title:"另一集"),path:"b",video:"ZZZZZZZZZZ2",status:.pending)
        let plan=SubscriptionPlan(feeds:feeds,rows:Dictionary(uniqueKeysWithValues:feeds.map{($0.id,[row,second])}),
            selected:[row.choice(feeds[0])],scope:[second.choice(feeds[99])],mode:.link,target:.init(provider:.local,model:""))
        #expect(plan.applying(to:feeds[0]).ignored==["保留"])
        #expect(plan.applying(to:feeds[99]).ignored?.last=="ZZZZZZZZZZ2")
        #expect(feeds[1..<99].allSatisfy{plan.applying(to:$0)==$0})
        #expect(plan.preview.split(separator:"\n").count==2)
    }

    @MainActor @Test(.enabled(if:ProcessInfo.processInfo.environment["SUB_SAMPLE"] != nil)) func offlineCheckSaveAndConfirm() async throws {
        let location=try isolatedSample()
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let defaults=UserDefaults(suiteName:testSuite("isolated.subscription."+UUID().uuidString))
        let workspace=Workspace(local:library,defaults:defaults)
        let jobs=try #require(workspace.jobs)
        let feed=Subscription(title:"隔离检查"+UUID().uuidString,kind:"信息",url:URL(string:"https://example.invalid/rss")!)
        let entries=["甲","乙"].map{FeedParser.Entry(title:$0,body:"隔离正文",key:UUID().uuidString)}
        jobs.subscriptions=[feed]
        jobs.checkSubscriptions([feed],workspace:workspace,read:{_,_ in entries})
        await jobs.task?.value
        let rows=try #require(jobs.results[feed.id])
        try #require(rows.count==2)
        jobs.checkSubscriptions([feed],workspace:workspace,retry:true,read:{_,_ in throw URLError(.timedOut)})
        await jobs.task?.value
        #expect(jobs.results[feed.id]==rows)
        #expect(jobs.subscriptions.first?.failed==true)
        jobs.checkSubscriptions(jobs.subscriptions,workspace:workspace,retry:true,read:{_,_ in entries})
        await jobs.task?.value
        #expect(jobs.subscriptions.first?.failed==false)
        let selected:Set<String>=[rows[0].choice(feed)]
        func snapshot()->SubscriptionPlan {
            SubscriptionPlan(feeds:jobs.subscriptions,rows:jobs.results,selected:selected,scope:Set(rows.map{$0.choice(feed)}),mode:.link,target:jobs.episodeTarget)
        }
        jobs.savePlan(snapshot(),workspace:workspace)
        #expect(jobs.subscriptions.first?.ignored==[entries[1].key])
        #expect(jobs.task==nil)
        #expect(jobs.results[feed.id]?.last?.ignored==true)
        jobs.collect(selected,mode:.link,workspace:workspace,plan:snapshot(),read:{_,_ in []})
        await jobs.task?.value
        #expect(jobs.results[feed.id]?.first?.status == .pending)
        #expect(jobs.importSummary.contains("重新检查"))
        jobs.collect(selected,mode:.link,workspace:workspace,plan:snapshot(),read:{_,_ in entries})
        await jobs.task?.value
        #expect(jobs.results[feed.id]?.first?.status == .stored)
        #expect(jobs.results[feed.id]?.last?.status == .pending)
        #expect(workspace.local?.articles.count==library.articles.count+1)
    }
}

extension SubscriptionPlanTests {
    @Test func crossGroupVideoHistoryWins() {
        let feeds=(1...4).map{Subscription(title:"来源\($0)",kind:"播客",url:URL(string:"https://example.invalid/\($0)")!,format:"youtube")}
        var row=FeedResult(.init(title:"节目"),path:"a",video:"ZZZZZZZZZZ1",status:.pending)
        var results=[feeds[0].id:[row]]
        row.ignored=true
        results[feeds[1].id]=[row]
        row.ignored=nil
        row.error="上次失败"
        results[feeds[0].id]=[row]
        let hidden=FeedResult.uniqueRows(feeds,results:results)
        #expect(hidden.values.flatMap{$0}.count==1)
        #expect(hidden[feeds[1].id]?.first?.ignored==true)
        row.error=nil
        row.awaitingTranscription=true
        results[feeds[2].id]=[row]
        let pending=FeedResult.uniqueRows(feeds,results:results)
        #expect(pending.values.flatMap{$0}.count==1)
        #expect(pending[feeds[2].id]?.first?.selectable==false)
        row.awaitingTranscription=nil
        row.status = .known
        results[feeds[3].id]=[row]
        let saved=FeedResult.uniqueRows(feeds,results:results)
        #expect(saved.values.flatMap{$0}==[row])
    }
}

extension SubscriptionPlanTests {
    @Test(.enabled(if:ProcessInfo.processInfo.environment["SUB_SAMPLE"] != nil))
    func legacyVideoManifest() async throws {
        let location=try isolatedSample()
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"隔离历史"+UUID().uuidString,kind:"播客",url:URL(string:"https://www.youtube.com/@fixture")!,format:"youtube")
        let folder=location.folder.appendingPathComponent(library.prefix+feed.archiveFolder)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let manifest:[String:Any]=["queued_ids":["https://youtu.be/ZZZZZZZZZZ3?t=1"],"entries":[
            "old":["ok":true,"entry":["url":"https://youtu.be/ZZZZZZZZZZ1","publish_date":"2026-02-01"]],
            "wait":["ok":false,"entry":["url":"https://www.youtube.com/shorts/ZZZZZZZZZZ2"],"awaiting_transcription":["do_summary":true]]
        ]]
        try JSONSerialization.data(withJSONObject:manifest).write(to:folder.appendingPathComponent(".manifest.json"),options:.withoutOverwriting)
        let entries=(1...4).map{FeedParser.Entry(title:"第\($0)期",link:"https://www.youtube.com/watch?v=ZZZZZZZZZZ\($0)&list=demo",published:"2026-02-0\($0)")}
        let refreshed=try VideoRefresh(feed:feed,entries:entries,previous:[],library:library,index:EpisodeIndex(library))
        #expect(refreshed.existing==1)
        #expect(refreshed.added==1)
        #expect(refreshed.rows.pendingIDs==["ZZZZZZZZZZ4"])
        #expect(refreshed.rows.first{$0.id=="ZZZZZZZZZZ2"}?.awaitingTranscription==true)
        #expect(refreshed.rows.first{$0.id=="ZZZZZZZZZZ3"}?.error != nil)
    }
}
