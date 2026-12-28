import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor struct SubscriptionArchiveTests {
    @Test func groupedDesk() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let ws=Workspace(local:lib,defaults:try #require(UserDefaults(suiteName:testSuite("desk."+UUID().uuidString))))
        let jobs=try #require(ws.jobs)
        jobs.subscriptions=["DeepMind Blog","Anthropic Research","AI Insider","研究访谈"].enumerated().map { i,name in
            Subscription(title:name,kind:i==3 ? "播客":"信息",url:URL(string:"https://example.org/\(i)")!,
                         automatic:i==0,legacyGroup:i<2 ? "研究":"产业",result:i==0 ? "已是最新":nil)
        }
        #expect(SubscriptionDesk.filter(jobs.subscriptions,kind:"信息",query:"研究").count==2)
        if let dir=ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
            _=NSApplication.shared
            let panel=SubscriptionDesk(workspace:ws,library:lib,jobs:jobs,onClose:{}).environment(ReaderPreferences(defaults:nil))
            try await ShelfTests().capture(panel,CGSize(width:850,height:640),URL(fileURLWithPath:dir),"分组工作台")
        }
    }

    @Test func deskGroupTrimsBeforeApplyingTheCharacterLimit() {
        let name=String(repeating:"研",count:39)+"👩‍🔬"
        #expect(SubscriptionDesk.normalizedGroup("\n   "+name+"超出 \n")==name)
        #expect(SubscriptionDesk.normalizedGroup(String(repeating:"研",count:39)+"  超出")==String(repeating:"研",count:39))
        #expect(SubscriptionDesk.normalizedGroup(" \n\t ").isEmpty)
    }

    @Test func namedSourceRoundTrip() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let feed=Subscription(title:"AI / Research",kind:"信息",url:URL(string:"https://example.org/feed")!,legacyGroup:"研究")
        let base=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let entries=["a","b"].map{ FeedParser.Entry(title:"模型 / 评测",link:"https://example.org/"+$0,key:$0,published:"2026-12-14") }
        let rows=try LocalTasks.storeResults(feed,library:base,entries:entries,index:EpisodeIndex(base))
        #expect(Set(rows.map(\.path)).count==2)
        #expect(rows.allSatisfy{$0.path.hasPrefix("Spark/信息/AI Research/20261214_模型 评测")})
        let library=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(library.articles.count==2 && library.articles.allSatisfy{$0.shelfSubject=="研究"})
        var changed=entries[0]
        changed.title="改名"
        changed.link="https://example.org/moved"
        #expect(try LocalTasks.store(feed,library:library,entries:[changed])==0)
        let unsafe=Subscription(title:"../保险箱",kind:"信息",url:URL(string:"https://example.invalid/unsafe")!)
        #expect(unsafe.archiveFolder=="信息/未命名来源")
        let synthetic=FeedParser.Entry(title:"避开受保护目录",body:"合成正文",key:"protected",published:"2026-12-14")
        let files=try LocalTasks.storeResults(unsafe,library:library,entries:[synthetic],index:EpisodeIndex(library))
        let expected="Spark/信息/未命名来源/20261214_避开受保护目录.md"
        #expect(files.map(\.path)==[expected])
        #expect(try LibraryWriter.latest(loc,path:expected).contains("合成正文"))
    }

    @Test func informationBoundarySurvivesRestart() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let base=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let prefs=try #require(UserDefaults(suiteName:testSuite("subscription."+UUID().uuidString)))
        let feed=Subscription(title:"研究",kind:"信息",url:URL(string:"https://example.org/feed")!)
        let entries=(1...40).map { FeedParser.Entry(title:"文章 \($0)",key:"\($0)",published:"2026-01-01") }
        let initial=LibraryJobs(loc,defaults:prefs).informationBatch(entries,feed:feed,library:base)
        #expect(initial.count==10)
        let later=FeedParser.Entry(title:"同日更新",key:"later",published:"2026-01-01")
        let second=LibraryJobs(loc,defaults:prefs).informationBatch(entries+[later],feed:feed,library:base)
        #expect(second.count==11 && second.last?.key=="later")
    }

    @Test func futureBoundaryDoesNotHideToday() throws {
        let future=(1...15).map { FeedParser.Entry(title:"Future",key:String($0),published:"2099-01-01") }
        let now=try #require(Calendar(identifier:.gregorian).date(from:DateComponents(year:2026,month:1,day:1,hour:12)))
        let boundary=try #require(FeedBoundary.initial(future,now:now))
        #expect(boundary.day=="20260101" && boundary.skipped.isEmpty)
        #expect(boundary.includes(.init(title:"Today",key:"today",published:"2026-01-01")))
    }

    @Test func duplicateAtFirstCheckBoundaryDoesNotHideKeptID() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let defaults=try #require(UserDefaults(suiteName:testSuite("subscription."+UUID().uuidString)))
        let feed=Subscription(title:"研究",kind:"信息",url:URL(string:"https://example.org/feed")!)
        let dated=(1...10).map{FeedParser.Entry(title:"文章 \($0)",key:"\($0)",published:"2026-01-01")}
        let backlog=FeedParser.Entry(title:"旧积压",key:"11",published:"2026-01-01")
        let entries=dated+[dated[0],backlog]
        let jobs=LibraryJobs(loc,defaults:defaults)
        #expect(jobs.informationBatch(entries,feed:feed,library:lib).map(\.key)==dated.map(\.key))
        let refreshed=LibraryJobs(loc,defaults:defaults).informationBatch(entries,feed:feed,library:lib)
        #expect(refreshed.map(\.key)==dated.map(\.key))
        #expect(FeedBoundary.initial(entries)?.skipped==["11"])
    }

    @Test func importedSourceSwitchKeepsArchiveAndIdentity() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let defaults=try #require(UserDefaults(suiteName:testSuite("subscription."+UUID().uuidString)))
        let oldURL="https://example.org/feed"
        let newURL="https://example.org/feed-v2"
        func imported(_ url:String) throws -> Subscription {
            let data=try JSONSerialization.data(withJSONObject:[["id":"00112233445566778899aabbccddeeff",
                "kind":"track","url":url,"name":"研究","ignored_ids":["a9993e364706816a"],
                "output_dir":loc.folder.path+"/Spark","folder":loc.folder.path+"/Spark/信息/原目录"]])
            return try #require(try FeedSource.legacy(data,location:loc).first)
        }
        let old=try imported(oldURL)
        let new=try imported(newURL)
        #expect(old.id==new.id)
        let original=FeedParser.Entry(title:"同名文章",link:"https://example.org/article",key:"old",published:"2026-01-01")
        let saved=try #require(try LocalTasks.storeResults(old,library:lib,entries:[original],index:EpisodeIndex(lib)).first)
        let before=try LibraryWriter.latest(loc,path:saved.path)
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let jobs=LibraryJobs(loc,defaults:defaults)
        jobs.mergeFeeds([old])
        jobs.finish(old,message:"已刷新",failed:false)
        jobs.mergeFeeds([new])
        let switched=try #require(LibraryJobs(loc,defaults:defaults).subscriptions.first)
        #expect(switched.url==new.url && switched.lastChecked==nil && switched.archiveFolder==old.archiveFolder)
        let moved=FeedParser.Entry(title:original.title,link:original.link,key:"new",published:original.published)
        let distinct=FeedParser.Entry(title:original.title,link:"https://example.org/another",key:"different",published:original.published)
        let ignored=FeedParser.Entry(title:"忽略",link:"https://example.org/ignored",key:"abc",published:original.published)
        #expect(try LocalTasks.store(switched,library:fresh,entries:[moved,distinct,ignored])==1)
        #expect(try LibraryWriter.latest(loc,path:saved.path)==before)
    }

    @Test func longLegacyIgnoreListsSurviveImportMergeAndRefresh() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let defaults=try #require(UserDefaults(suiteName:testSuite("subscription."+UUID().uuidString)))
        let first=(0..<2_001).map{"first-\($0)"}
        let second=["first-0"]+(0..<2_001).map{"second-\($0)"}
        func imported(_ ids:[String]) throws -> Subscription {
            let data=try JSONSerialization.data(withJSONObject:[["id":"00112233445566778899aabbccddeeff",
                "kind":"track","url":"https://example.invalid/feed","name":"测试来源",
                "output_dir":loc.folder.path,"ignored_ids":ids]])
            return try #require(try FeedSource.legacy(data,location:loc).first)
        }
        let initial=try imported(first)
        #expect(initial.ignored==first)
        let jobs=LibraryJobs(loc,defaults:defaults)
        jobs.mergeFeeds([initial])
        jobs.mergeFeeds([try imported(second)])
        let reopened=LibraryJobs(loc,defaults:defaults)
        let feed=try #require(reopened.subscriptions.first)
        let ids=feed.ignored ?? []
        #expect(ids.count==4_002)
        #expect(Set(ids)==Set(first+second))
        let entries=["first-0","second-0","new"].map {
            FeedParser.Entry(title:$0,link:"https://example.invalid/"+$0,body:"测试正文",key:$0)
        }
        await reopened.perform([feed],library:lib,media:nil,automatic:false,read:{_,_ in entries})
        let updated=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(updated.articles.map(\.title)==["new"])
    }

    @Test func changedIDsAndLinksUseUnambiguousLegacyTitles() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let feed=Subscription(title:"研究",kind:"信息",url:URL(string:"https://example.org/feed")!,
            boundary:FeedBoundary(day:"20260201",skipped:[]))
        let note="Spark/信息/研究/20260115_旧文稿.md"
        let original="# 旧文稿\n\n旧正文"
        try LibraryWriter.write(loc,path:note,text:original)
        func row(_ title:String,_ id:String,_ ok:Bool)->[String:Any] {
            ["ok":ok,"error":ok ? "" : "连接超时","relative_path":ok ? "20260115_旧文稿.md":"",
             "entry":["title":title,"id":id,"url":"https://old.example.org/"+id,"publish_date":"20260115"]]
        }
        let data=try JSONSerialization.data(withJSONObject:["queued_ids":["resuming"],"entries":[
            "saved":row("去中心化学习系统的研究报告","saved",true),
            "failed":row("多模态系统完整评测与失败分析","failed",false),
            "ambiguous":row("同日同名节目保留待确认","ambiguous",true),
            "empty":["ok":false,"no_content":true],
            "waiting":["ok":false,"awaiting_transcription":["do_summary":true]]
        ]])
        try data.write(to:loc.folder.appendingPathComponent("Spark/信息/研究/.manifest.json"))
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        func entry(_ title:String,_ id:String,_ date:String="2026-01-15")->FeedParser.Entry {
            .init(title:title,link:"https://example.org/"+id,key:id,published:date)
        }
        let saved=entry("去中心化学习系统的研究报告","saved-new")
        let failed=entry("多模态系统完整评测与失败分析","failed-new")
        let sameName=entry(saved.title,"different-day","2026-02-02")
        let queued=entry("上次未完成","resuming","2026-01-13")
        let terminal=[entry("无正文","empty","2026-02-02"),entry("等转写","waiting","2026-02-02")]
        let ambiguous=[entry("同日同名节目保留待确认","a"),entry("同日同名节目保留待确认","b")]
        let entries=[saved,failed,sameName,queued]+ambiguous+terminal
        let matches=SubscriptionHistory(feed,library:lib).matching(entries,feed:feed)
        #expect(matches[saved.identity]?.ok==true)
        #expect(matches[failed.identity]?.error=="连接超时")
        #expect(matches[sameName.identity]==nil)
        #expect(ambiguous.allSatisfy{matches[$0.identity]==nil})
        let batch=LibraryJobs(loc,defaults:nil).informationBatch(entries,feed:feed,library:lib)
        #expect(batch.map(\.key)==[sameName.key,failed.key,queued.key])
        let unchanged=try Data(contentsOf:loc.folder.appendingPathComponent("Spark/信息/研究/.manifest.json"))
        #expect(unchanged==data)
        #expect(try LocalTasks.store(feed,library:lib,entries:entries)==5)
        #expect(try LibraryWriter.latest(loc,path:note)==original)
    }

    @Test func legacyLinkAndBackIssues() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let base=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let feed=Subscription(title:"访谈",kind:"播客",url:URL(string:"https://www.youtube.com/@test")!,format:"youtube")
        let entries=(1...3).map { i in
            FeedParser.Entry(title:"访谈 \(i)",link:"https://www.youtube.com/watch?v=abcdefghij\(i)",key:"yt:video:abcdefghij\(i)",published:i==1 ? "2025-12-31":"2026-01-0\(i)")
        }
        let link=entries[1]
        let flat=link.flatPath(in:base,for:feed)
        try LibraryWriter.write(loc,path:flat,text:LibraryWriter.document(link.title,kind:feed.kind,source:feed.title,body:"[原文](<"+link.link+">)",link:link.link,published:link.published))
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let batch=try VideoRefresh(feed:feed,entries:entries,previous:[],library:lib,index:EpisodeIndex(lib))
        #expect(batch.added==1 && batch.rows.pendingIDs==["abcdefghij3"])
        let old=try #require(batch.rows.first{$0.video=="abcdefghij1"})
        #expect(old.older==true && old.selectable)
        let saved=try #require(batch.rows.first{$0.status == .link})
        #expect(saved.path==flat)
        try await EpisodeWriter.save(saved,feed:feed,library:lib,mode:.subtitles,subtitles:{_ in "这是字幕"})
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(fresh.articles.count==1)
        let next=try VideoRefresh(feed:feed,entries:entries,previous:batch.rows,library:fresh,index:EpisodeIndex(fresh))
        #expect(next.added==0 && next.rows.contains{$0.needsSummary == true})
    }
}
