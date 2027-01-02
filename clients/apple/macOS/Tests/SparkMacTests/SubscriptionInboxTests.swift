import AppKit
import SwiftUI
import Testing
import enum SparkMobile.YouTubeList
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
        let prefs=try #require(UserDefaults(suiteName:testSuite("inbox."+UUID().uuidString)))
        let ws=Workspace(local:lib,defaults:prefs)
        let jobs=try #require(ws.jobs)
        jobs.subscriptions=[feed]
        jobs.presentedFeeds=[feed.id]
        // These were waiting before this check. What waited stays in 「待选」.
        jobs.results[feed.id]=try VideoRefresh(feed:feed,entries:entries,previous:[],library:lib,index:EpisodeIndex(lib)).rows
        await jobs.perform([feed],library:lib,media:nil,automatic:false,videoEntries:{_,_ in entries})
        #expect(jobs.subscriptions.first?.result=="新发现 0 · 待选 2 · 已收录 13")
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

    @Test func refreshRetainsAnUnfinishedEpisodeOutsideTheCurrentFeed() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let entries=try sample()
        let original=try VideoRefresh(feed:feed,entries:entries,previous:[],library:blank,index:EpisodeIndex(blank))
        let episode=try #require(original.rows.last)
        try await EpisodeWriter.save(episode,feed:feed,library:blank,mode:.subtitles,subtitles:{_ in "保留这期字幕，稍后整理。"})
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let first=try VideoRefresh(feed:feed,entries:entries,previous:original.rows,library:reopened,index:EpisodeIndex(reopened))
        #expect(first.rows.first{$0.id==episode.id}?.needsSummary==true)
        let previous=try JSONDecoder().decode([FeedResult].self,from:JSONEncoder().encode(first.rows))
        for incoming in [Array(entries.dropLast()), []] {
            let refreshed=try VideoRefresh(feed:feed,entries:incoming,previous:previous,library:reopened,index:EpisodeIndex(reopened))
            let pending=try #require(refreshed.rows.first{$0.id==episode.id})
            #expect(pending.needsSummary==true && pending.path==episode.path)
            #expect(!refreshed.rows.pendingIDs.contains(episode.id))
        }
    }

    @Test func ignoredAdjacentReuploadStaysOutOfInbox() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        var source=feed
        source.ignored=["https://youtu.be/V0000000001?t=12"]
        func video(_ n:Int,title:String="研究访谈 · 嘉宾问答",duration:String="600")->FeedParser.Entry {
            let id=String(format:"V%010d",n)
            return .init(title:title,link:"https://www.youtube.com/watch?v="+id,key:"yt:video:"+id,duration:duration)
        }
        let duplicate=video(2,title:"研究访谈  ·  嘉宾问答")
        let differentLength=video(3,duration:"601")
        let separator=video(4,title:"另一节目")
        let separateEpisode=video(5)
        let items=[duplicate,video(1),differentLength,separator,separateEpisode]
        let previous=[FeedResult(duplicate,path:"previous.md",video:duplicate.videoID,status:.pending)]
        let refresh=try VideoRefresh(feed:source,entries:items,previous:previous,library:lib,index:EpisodeIndex(lib))
        #expect(Set(refresh.rows.filter{$0.older==true && $0.ignored != true}.map(\.id))==["V0000000003","V0000000004","V0000000005"])
        #expect(refresh.added==0 && refresh.rows.pendingIDs.isEmpty)
    }

    @Test func archivedReuploadWinsAndZeroDurationStaysSeparate() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let base=try await LocalLibrary.load(LocalLibrary.scan(loc))
        func video(_ n:Int,_ duration:String)->FeedParser.Entry {
            let id=String(format:"V%010d",n)
            return .init(title:"节目",link:"https://youtu.be/"+id,key:"yt:video:"+id,duration:duration)
        }
        let archived=video(2,"600")
        #expect(try LocalTasks.store(feed,library:base,entries:[archived])==1)
        let saved=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let refresh=try VideoRefresh(feed:feed,entries:[video(1,"600"),archived,video(3,"0"),video(4,"0")],
                                     previous:[],library:saved,index:EpisodeIndex(saved))
        #expect(Set(refresh.rows.map(\.id))==["V0000000002","V0000000003","V0000000004"])
        #expect(refresh.existing==1)
    }

    // Not only of programmes; and turning it on takes the shorts that were only listed out of the choice.
    @Test func aMeetingChannelSkipsShortVideosToo() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let shorts=FeedParser.Entry(title:"短视频",link:"https://www.youtube.com/shorts/V0000000001",key:"yt:video:V0000000001")
        let long=FeedParser.Entry(title:"长",link:"https://youtu.be/V0000000003",key:"yt:video:V0000000003",duration:"600")
        var skipping=feed
        (skipping.kind,skipping.skipShorts)=("会议",true)
        let found=try VideoRefresh(feed:skipping,entries:[shorts,long],previous:[],library:lib,index:EpisodeIndex(lib))
        #expect(found.rows.map(\.id)==["V0000000003"])
        let jobs=LibraryJobs(loc,defaults:nil)
        jobs.subscriptions=[feed]
        jobs.results[feed.id]=try VideoRefresh(feed:feed,entries:[shorts,long],previous:[],library:lib,index:EpisodeIndex(lib)).rows
        jobs.skipShorts(feed.id,true)
        #expect(jobs.subscriptions.first?.skipShorts==true && jobs.results[feed.id]?.map(\.id)==["V0000000003"])
        jobs.skipShorts(feed.id,false)
        #expect(jobs.subscriptions.first?.skipShorts==false)
    }

    // What the person chose here stays when the list of 1.0 is taken in again.
    @Test(arguments:[true,false]) func anImportDoesNotUndoTheChoice(_ chosen:Bool) async throws {
        let jobs=LibraryJobs(try LibraryLocation(WorkflowTests().root()),defaults:nil)
        var old=feed
        (old.imported,old.skipShorts)=(true,chosen)
        jobs.subscriptions=[old]
        var row=old
        row.skipShorts = !chosen
        jobs.mergeFeeds([row])
        #expect(jobs.subscriptions.map(\.skipShorts)==[chosen])
    }

    @Test func theCountPassesWhatTheLibraryHasAlready() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let base=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let entries=(1...2).map { n in
            let id=String(format:"V%010d",n)
            return FeedParser.Entry(title:"节目\(n)",link:"https://youtu.be/"+id,key:"yt:video:"+id,duration:"600")
        }
        let rows=try VideoRefresh(feed:feed,entries:entries,previous:[],library:base,index:EpisodeIndex(base)).rows
        // The first one chosen is saved meanwhile.
        #expect(try LocalTasks.store(feed,library:base,entries:[try #require(entries.first{$0.videoID==rows[0].video})])==1)
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let ws=Workspace(local:lib,defaults:try #require(UserDefaults(suiteName:testSuite("count."+UUID().uuidString))))
        let jobs=try #require(ws.jobs)
        jobs.subscriptions=[feed]
        jobs.presentedFeeds=[feed.id]
        jobs.results[feed.id]=rows
        let seen=ProgressLog()
        seen.watch(jobs)
        jobs.collect(Set(rows.map(\.id)),mode:.link,workspace:ws)
        await jobs.task?.value
        #expect(seen.lines.filter{$0.hasPrefix("正在收录")}.map{String($0.prefix { $0 != "　" })}==["正在收录 1 / 2","正在收录 2 / 2"])
    }

    // Programmes leave them out by themselves. What was said for one source stands, and other kinds keep them.
    @Test(arguments:["播客","会议","信息"]) func onlyProgrammesSkipShortVideosByThemselves(_ kind:String) async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let short=FeedParser.Entry(title:"短",link:"https://www.youtube.com/shorts/V0000000001",key:"yt:video:V0000000001")
        let long=FeedParser.Entry(title:"长",link:"https://youtu.be/V0000000003",key:"yt:video:V0000000003",duration:"600")
        var source=feed
        (source.kind,source.skipShorts)=(kind,nil)
        func listed() throws -> Int { try VideoRefresh(feed:source,entries:[short,long],previous:[],library:lib,index:EpisodeIndex(lib)).rows.count }
        #expect(try listed()==(kind=="播客" ? 1:2))
        source.skipShorts=false
        #expect(try listed()==2)
        source.skipShorts=true
        #expect(try listed()==1)
    }

    @Test func shortVideosSkipOrIncludeLocalExtractWithoutModel() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let shorts=FeedParser.Entry(title:"短视频",link:"https://www.youtube.com/shorts/V0000000001",key:"yt:video:V0000000001")
        let exact=FeedParser.Entry(title:"三分钟",link:"https://youtu.be/V0000000002",key:"yt:video:V0000000002",duration:"03:00")
        let long=FeedParser.Entry(title:"三分钟以上",link:"https://youtu.be/V0000000003",key:"yt:video:V0000000003",duration:"180.1")
        let unknown=FeedParser.Entry(title:"时长未知",link:"https://youtu.be/V0000000004",key:"yt:video:V0000000004",duration:"0")
        var skipping=feed
        skipping.skipShorts=true
        let skipped=try VideoRefresh(feed:skipping,entries:[shorts,exact,long,unknown],previous:[],library:lib,index:EpisodeIndex(lib))
        #expect(Set(skipped.rows.filter{$0.older==true}.map(\.id))==["V0000000003","V0000000004"])
        var keeping=feed
        keeping.skipShorts=false
        let shown=try VideoRefresh(feed:keeping,entries:[shorts,exact,long,unknown],previous:[],library:lib,index:EpisodeIndex(lib))
        #expect(Set(shown.rows.filter{$0.short==true}.map(\.id))==["V0000000001","V0000000002"])
        let row=try #require(shown.rows.first{$0.id=="V0000000002"})
        try await EpisodeWriter.save(row,feed:feed,library:lib,mode:.subtitles,subtitles:{_ in "这是短视频字幕。"})
        let text=try LibraryWriter.latest(loc,path:row.path)
        #expect(text.contains("short: true") && text.contains("## 整理稿"))
        #expect(!text.contains("spark_summary:") && text.contains("## 内容摘要（原文摘录）"))
    }

    @Test func undatedOrderAndMidnightAnchors() throws {
        let old=FeedParser.Entry(title:"old",key:"a",published:"2026-02-26")
        let recent=FeedParser.Entry(title:"recent",key:"b",published:"2026-03-01T00:30:00+08:00")
        let unknown=FeedParser.Entry(title:"unknown",key:"c")
        for entries in [[unknown,recent,old],[old,recent,unknown]] {
            let cutoff=try #require(PodcastBacklog(entries,newestFirst:false,processed:{
                $0.published.isEmpty ? nil:$0.published
            }))
            #expect(!cutoff.isOlder(unknown,position:entries.first?.key=="c" ? 0:2))
            #expect(cutoff.isOlder(unknown,position:entries.first?.key=="c" ? 2:0))
            #expect(!cutoff.isOlder(.init(title:"newer",published:"2026-02-28T17:00:00Z"),position:0))
            #expect(cutoff.isOlder(.init(title:"earlier",published:"2026-02-28T16:00:00Z"),position:0))
        }
        #expect(PodcastBacklog.earliestDay(for:"20240301")=="20240229")
    }

    @Test func sameDayBacklogUsesTimeOnlyWhenBothSidesHaveIt() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        func video(_ n:Int,_ published:String)->FeedParser.Entry {
            let id=String(format:"V%010d",n)
            return .init(title:"节目 \(n)",link:"https://youtu.be/"+id,key:"yt:video:"+id,published:published)
        }
        let processed=video(1,"2026-01-02T12:00:00.100Z")
        #expect(try LocalTasks.store(feed,library:lib,entries:[processed])==1)
        let saved=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let before=video(2,"2026-01-02T12:00:00.001Z")
        let equal=video(3,"2026-01-02T12:00:00.100Z")
        let dayOnly=video(4,"2026-01-02")
        let dayBefore=video(5,"2026-01-01")
        let older=video(6,"2025-12-31")
        let failed=video(7,"2025-12-01")
        var retry=FeedResult(failed,path:"retry.md",video:failed.videoID,status:.pending)
        retry.error="连接超时"
        let edited=try VideoRefresh(feed:feed,entries:[equal,processed,before,dayOnly,dayBefore,older,failed],previous:[retry],library:saved,index:EpisodeIndex(saved))
        let recovered=try #require(edited.rows.first{$0.id==retry.id})
        #expect(recovered.selectable && recovered.error==retry.error && recovered.older != true)
        #expect(edited.rows.pendingIDs==["V0000000003","V0000000004","V0000000005"])
        #expect(Set(edited.rows.filter{$0.older==true && $0.selectable}.map(\.id))==["V0000000002","V0000000006"])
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
            ws.pick()
            #expect(!ws.pickedIDs.contains(articles[2].id))
            let visible = edition.days(excluding:ws.pickedIDs).flatMap(\.articles).map(\.id) + ws.pickedIDs + [edition.resume?.id].compactMap { $0 }
            let shown = articles.filter { $0.kind != "随手记" }
            #expect(Set(visible)==Set(shown.map(\.id)) && visible.count==shown.count)
            if let dir=ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
                _=NSApplication.shared
                try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(ReaderPreferences(defaults:nil)),CGSize(width:1340,height:820),URL(fileURLWithPath:dir),quiet ? "今天暂无":"今天首读")
            }
        }
    }
}

extension SubscriptionInboxTests {
    @Test(arguments:[401,403,429]) func refreshDefersOtherYouTubeFeedsOnly(_ status:Int) async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let prefs = UserDefaults(suiteName:testSuite("refresh."+UUID().uuidString))!
        let ws = Workspace(local:lib,defaults:prefs)
        let jobs = try #require(ws.jobs)
        let another = Subscription(title:"第二个频道",kind:"播客",url:URL(string:"https://www.youtube.com/@second")!,format:"youtube")
        let firstID = feed.id
        jobs.subscriptions = [feed,another]
        await jobs.perform([feed,another],library:lib,media:nil,automatic:false,videoEntries:{ source,_ in
            #expect(source.id == firstID)
            throw YouTubeCaptions.failure("检查频道","HTTP Error "+String(status))
        })
        #expect(jobs.log.contains { $0.contains("第二个频道") && $0.contains("未检查") })
    }
}

@MainActor struct WholeListTests {
    private nonisolated static func feed(_ numbers:ClosedRange<Int>) -> Data {
        Data(("<feed xmlns:yt=\"y\">" + numbers.map {
            "<entry><id>yt:video:V000000000\($0)</id><yt:videoId>V000000000\($0)</yt:videoId><title>合成\($0)</title><link href=\"https://www.youtube.com/watch?v=V000000000\($0)\"/><published>2027-01-01T08:00:00Z</published></entry>"
        }.joined() + "</feed>").utf8)
    }
    private static func entries(_ count:Int,grows:Bool=true) async throws -> [FeedParser.Entry] {
        try await FeedSource.listing(URL(string:"https://www.youtube.com/feeds/videos.xml?playlist_id=PLsynthetic")!,list:"PLsynthetic",grows:grows,
            fetch:{_ in feed(1...2)},videos:{_ in ((1...count).map {YouTubeList.Video(id:"V000000000\($0)",title:"合成\($0)")},false)})
    }

    @Test func aWholeListIsOldAtFirstAndNewWhereItGrows() async throws {
        let (_,library,_)=try await RoundOne().fixture()
        let list=Subscription(title:"合成列表",kind:"会议",url:URL(string:"https://www.youtube.com/feeds/videos.xml?playlist_id=PLsynthetic")!,format:"youtube")
        func check(_ entries:[FeedParser.Entry],_ previous:[FeedResult]) throws -> [FeedResult] {
            try VideoRefresh(feed:list,entries:entries,previous:previous,library:library,index:EpisodeIndex(library)).rows
        }
        let first=try check(try await Self.entries(4),[])
        #expect(first.count==4)
        #expect(first.filter{$0.extra==true}.allSatisfy{$0.older==true && $0.uncertain != true})
        let second=try check(try await Self.entries(5),first)
        #expect(second.filter{$0.extra==true && $0.older != true}.map(\.title)==["合成5"])
        #expect(second.first{$0.title=="合成3"}?.older==true)
        // One that moves out of the feed from further forward is not growth.
        let moved=try check(try await Self.entries(5),second.filter{$0.title != "合成3"})
        #expect(moved.first{$0.title=="合成3"}?.older==true)
        // What only a look at the whole of a channel lists is never new.
        let channel=try check(try await Self.entries(5,grows:false),first)
        #expect(channel.filter{$0.extra==true}.allSatisfy{$0.older==true})
    }
}

/// Each progress line, read just before it gives way to the next.
@MainActor private final class ProgressLog {
    var lines=[String]()
    func watch(_ jobs:LibraryJobs) {
        withObservationTracking { _=jobs.importProgress } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.lines.append(jobs.importProgress)
                self?.watch(jobs)
            }
        }
    }
}
