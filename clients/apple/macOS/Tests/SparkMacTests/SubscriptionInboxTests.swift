import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor struct SubscriptionInboxTests {
    private let feed=Subscription(title:"研究访谈",kind:"播客",url:URL(string:"https://www.youtube.com/@example")!,format:"youtube")
    private func sample()throws -> [FeedParser.Entry] {
        let titles=["从芯片到系统，推理成本如何下降？","Designing for a world of intelligent agents","模型之外，研究团队如何组织实验？","算力、电力与下一代数据中心"]
        let xml=(0..<15).map { n in
            let id=String(format:"V%010d",n)
            return """
            <entry><id>yt:video:\(id)</id><yt:videoId>\(id)</yt:videoId><title>\(titles[n%4]) · 第 \(15-n) 期</title>
            <link rel="alternate" href="https://www.youtube.com/watch?v=\(id)"/><published>2026-12-\(String(format:"%02d",16-n))T00:00:00Z</published></entry>
            """
        }.joined()
        return try FeedParser().parse(Data(("<feed xmlns:yt=\"urn:yt\">"+xml+"</feed>").utf8))
    }
    @Test func youtubeRefresh() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let entries=try sample()
        let folder="Spark/旧版节目/"
        var manifest=[String:Any]()
        for n in 3..<15 {
            let id=String(format:"V%010d",n)
            let file="transcripts/\(n).md"
            try LibraryWriter.write(loc,path:folder+file,text:"# 旧版 \(n)\n\n旧稿")
            manifest[n==3 ? "opaque-key":id]=["entry":["id":id,"title":"旧版 \(n)"],"ok":true,"relative_path":file]
        }
        let data=try JSONSerialization.data(withJSONObject:["content_type":"series","entries":manifest])
        try data.write(to:loc.folder.appendingPathComponent(folder+".manifest.json"))
        let base=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(base.articles.compactMap(\.legacyEntry).count==12)
        #expect(try LocalTasks.store(feed,library:base,entries:[entries[2]])==1)
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let prefs=try #require(UserDefaults(suiteName:"inbox."+UUID().uuidString))
        let ws=Workspace(local:lib,defaults:prefs)
        let jobs=try #require(ws.jobs)
        jobs.subscriptions=[feed]
        jobs.presentedFeeds=[feed.id]
        await jobs.perform([feed],library:lib,media:nil,automatic:false,videoEntries:{_,_ in entries})
        #expect(jobs.subscriptions.first?.result=="新发现 2 · 待选 2 · 已收录 13")
        let rows=try #require(jobs.results[feed.id])
        #expect(rows.count==15 && rows[2].status == .link)
        #expect(try await LocalLibrary.scan(loc).files.count==13)
        if let dir=ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
            _=NSApplication.shared
            ws.go(.today)
            #expect(TodayEdition(ws).pendingCount==2)
            try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(ReaderPreferences(defaults:nil)),CGSize(width:1340,height:820),URL(fileURLWithPath:dir),"今天待选")
            try await ShelfTests().capture(SubscriptionResults(workspace:ws,jobs:jobs,onClose:{}).environment(ReaderPreferences(defaults:nil)),CGSize(width:850,height:610),URL(fileURLWithPath:dir),"订阅待选")
        }
        let reloaded=LibraryJobs(loc,defaults:prefs)
        await reloaded.perform([feed],library:lib,media:nil,automatic:false,videoEntries:{_,_ in Array(entries.dropFirst())})
        #expect(reloaded.subscriptions.first?.result=="新发现 0 · 待选 2 · 已收录 13")
        jobs.collect([rows[0].id],mode:.link,workspace:ws)
        jobs.presentedFeeds=[]
        await jobs.task?.value
        #expect(ws.local?.articles.count==14)
        #expect(jobs.results[feed.id]?.filter{$0.status == .pending}.count==1)
        try await EpisodeWriter.save(rows[2],feed:feed,library:lib,mode:.subtitles,subtitles:{_ in "测试字幕"})
        let updated=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(updated.articles.count==14)
        #expect(try LibraryWriter.latest(loc,path:rows[2].path).contains("测试字幕"))
        let list=try VideoRefresh(feed:feed,entries:entries,previous:rows,library:updated,index:EpisodeIndex(updated))
        #expect(list.rows[2].status == .known && list.existing==14 && list.added==0)
        #expect(EpisodeIndex.video("https://youtu.be/V0000000012?t=120")=="V0000000012")
        #expect(EpisodeIndex.video("https://www.youtube.com/shorts/V0000000012")=="V0000000012")
        #expect(EpisodeIndex.video("https://example.org/watch?v=V0000000012")==nil)
    }

    @Test func twentyPosts() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let source=Subscription(title:"实验室",kind:"信息",url:URL(string:"https://example.org/feed")!)
        let posts=(0..<20).map { FeedParser.Entry(title:"同名",link:"https://example.org/post/\($0)?utm_source=rss",key:"guid-\($0)") }
        for i in 0..<19 {
            try LibraryWriter.write(loc,path:"Spark/信息跟进/实验室/\(i).md",text:LibraryWriter.document("旧标题",kind:"信息",source:source.title,body:"正文",link:"https://example.org/post/\(i)/"))
        }
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(try LocalTasks.store(source,library:lib,entries:posts)==1)
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(try LocalTasks.store(source,library:fresh,entries:posts)==0)
    }
}

extension SubscriptionInboxTests {
    @Test func todayNoDuplicates() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let now=Date.now
        for quiet in [true,false] {
            let date=quiet ? now.addingTimeInterval(-172800):now
            var articles=Array(Article.samples.filter{!["简报","报告"].contains($0.kind)}.prefix(5))
            for i in articles.indices {articles[i].modified=date}
            let lib=LocalLibrary(location:loc,articles:articles,skipped:0)
            let ws=Workspace(local:lib,defaults:nil)
            ws.open(articles[2])
            ws.recordSpot(articles[2],ReadingSpot(part:0,block:1,offset:0,percent:35))
            ws.open(articles[0])
            ws.recordSpot(articles[0],ReadingSpot(part:0,block:1,offset:0,percent:100))
            ws.go(.today)
            let edition=TodayEdition(ws,now:now)
            #expect(ws.continuation?.id==articles[2].id)
            #expect(edition.lead?.id==(quiet ? nil:articles[1].id))
            let visible=edition.list(ws).map(\.id)+[edition.lead?.id,ws.continuation?.id].compactMap{$0}
            ws.todayCategory=articles[1].kind
            #expect(!edition.list(ws).contains{$0.id==edition.lead?.id})
            ws.todayCategory="全部"
            #expect(Set(visible).count==articles.count && visible.count==articles.count)
            if let dir=ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
                _=NSApplication.shared
                try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(ReaderPreferences(defaults:nil)),CGSize(width:1340,height:820),URL(fileURLWithPath:dir),quiet ? "今天暂无":"今天首读")
            }
        }
    }
}
