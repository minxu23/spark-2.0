import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor struct DeskTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_DESK_COPY"] != nil))
    func screens() async throws {
        _ = NSApplication.shared
        let env=ProcessInfo.processInfo.environment
        let root=URL(fileURLWithPath:try #require(env["SPARK_DESK_LIBRARY"]))
        let dir=URL(fileURLWithPath:try #require(env["SPARK_DESK_COPY"]))
        let stage=env["SPARK_DESK_STAGE"] ?? "new"
        try #require(root.path.contains("spark2-inherit-") && dir.lastPathComponent.hasPrefix("spark2-desk-"))
        let lib=try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root)))
        let ws=Workspace(local:lib)
        let jobs=try #require(ws.jobs)
        let prefs=ReaderPreferences(defaults:nil)
        ws.go(.review)
        ws.selection=Set(lib.articles.filter{$0.hasNotes}.prefix(5).map(\.id))
        if ws.selection.isEmpty {ws.selection=Set(lib.articles.prefix(4).map(\.id))}
        for w in [960,1024,1260,1440] {
            try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(prefs),CGSize(width:w,height:800),dir,stage+"复盘\(w)")
        }
        jobs.answer="两篇资料分别列出了支持不同假设的证据。[1] [3]"
        jobs.sources=Array(ws.selectedMaterials.prefix(2))
        let ids=jobs.sources.map(\.id)
        let turn=ReviewTurn(text:jobs.answer,sources:[ids[0],"missing",ids[1]])
        jobs.activeTurn=turn.id
        jobs.turns=[turn]
        try await ShelfTests().capture(WorkspaceView(workspace:ws).environment(prefs),CGSize(width:1260,height:800),dir,stage+"复盘引用")
        let rows=try FeedSource.legacy(Data(contentsOf:dir.appendingPathComponent("feeds.json")),location:lib.location)
        #expect(rows.count==142)
        jobs.mergeFeeds(rows)
        jobs.mergeFeeds(rows)
        #expect(jobs.subscriptions.count==142)
        #expect(SubscriptionDesk.filter(jobs.subscriptions,kind:"播客",query:"").count==22)
        #expect(SubscriptionDesk.filter(jobs.subscriptions,kind:"信息",query:"").count==120)
        #expect(!jobs.subscriptions.contains(where:{$0.automatic}))
        let size=CGSize(width:850,height:640)
        try await ShelfTests().capture(LibraryTools(workspace:ws,library:lib,jobs:jobs,tab:"订阅").environment(prefs),size,dir,stage+"订阅")
        let feed=try #require(jobs.subscriptions.first)
        jobs.finish(feed,message:"连接超时",failed:true)
        jobs.finish(jobs.subscriptions[1],message:"新增 3 篇",failed:false)
        try await ShelfTests().capture(LibraryTools(workspace:ws,library:lib,jobs:jobs,tab:"订阅").environment(prefs),size,dir,stage+"订阅状态",dark:true)
    }
}

extension DeskTests {
    @Test func skipsSourcesThatCannotBeRead() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let addresses = ["https://skyfall.dev/rss.xml","https://www.danielwirtz.com/rss.xml","https://chadnauseam.com/rss.xml","https://venturebeat.com/feed/",
                         "https://www.fastcompany.com/rss","https://pub.towardsai.net/feed","https://notskyfall.dev/rss"]
        let data = try JSONSerialization.data(withJSONObject:addresses.map {
            ["kind":"track","name":$0,"url":$0,"output_dir":loc.folder.path+"/Spark"]
        })
        let rows = try FeedSource.legacy(data,location:loc,explicit:true)
        #expect(rows.map(\.url.absoluteString) == Array(addresses.suffix(3)))
        #expect(rows.map { SourceReach.note($0.url) != nil } == [true,true,false])
    }

    @Test func importAndRefresh() async throws {
        let root = try WorkflowTests().root()
        let loc = try LibraryLocation(root)
        let data = try JSONSerialization.data(withJSONObject:[
            ["kind":"track","name":"一","url":"https://example.org/rss","output_dir":loc.folder.path+"/Spark"],
            ["kind":"podcast","name":"二","url":"https://example.org/podcast","output_dir":loc.folder.path+"/Other"],
            ["kind":"track","name":"三","url":"file:///tmp/file","output_dir":loc.folder.path]
        ])
        let rows=try FeedSource.legacy(data,location:loc)
        #expect(rows.count==1)
        let all=try FeedSource.legacy(data,location:loc,explicit:true)
        #expect(all.count==2)
        let prefs=try #require(UserDefaults(suiteName:testSuite("FeedTest."+UUID().uuidString)))
        let jobs=LibraryJobs(loc,defaults:prefs)
        jobs.mergeFeeds(all)
        jobs.mergeFeeds(all)
        let feed=try #require(jobs.subscriptions.first)
        jobs.finish(feed,message:"超时",failed:true)
        let newer=LibraryJobs(loc,defaults:prefs)
        newer.subscriptions[0].automatic=true
        jobs.finish(feed,message:"重试失败",failed:true)
        let saved=LibraryJobs(loc,defaults:prefs)
        #expect(saved.subscriptions.first?.automatic == true)
        #expect(saved.subscriptions.first?.result == "重试失败")
        #expect(saved.subscriptions.count==2)
        #expect(SubscriptionDesk.filter(saved.subscriptions,kind:"失败",query:"一").count==1)
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let entry=FeedParser.Entry(title:"补发",link:"https://example.org/shared",key:"a",published:"2020-01-01T00:00:00Z")
        var delayed=feed
        delayed.lastChecked=Date()
        #expect(try LocalTasks.store(delayed,library:lib,entries:[entry,entry])==1)
        #expect(try LocalTasks.store(delayed,library:lib,entries:[entry])==0)
        let updated=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(try LocalTasks.store(all[1],library:updated,entries:[entry])==1)
        let url=try #require(URL(string:"https://www.youtube.com/playlist?list=PL123456"))
        #expect(try FeedSource.youtubeFeed(url).query=="playlist_id=PL123456")
        #expect(FeedSource.links("[a](<https://example.org/story>) [b](<https://other.org/story>)",source:feed.url.deletingLastPathComponent()).count==1)
    }

    @Test func unlinkedNames() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        for role in ["speech","transcripts"] {
            try LibraryWriter.write(loc,path:"Spark/播客/A/"+role+"/20261027_Same.md",text:"# Same\n\n"+role)
        }
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(lib.articles.count==2)
        let prior=try TextIndex(lib.articles)
        let next=try TextIndex(Array(lib.articles.reversed()),previous:prior)
        #expect(next.reused==2)
        let ws=Workspace(local:lib)
        ws.go(.library)
        ws.libraryScope="播客"
        #expect(ws.catalog.shows.isEmpty)
        ws.catalog.drill("A",workspace:ws)
        #expect(ws.canGoBack)
        ws.back()
        #expect(ws.catalog.parent==nil)
        let item=try #require(lib.articles.first)
        ws.applyOrganization([item.id],action:"星标",tag:"")
        ws.toggleFlag(item,star:true)
        ws.toggleFlag(item,star:true)
        ws.undoOrganization()
        #expect(ws.stars.contains(item.id))
    }
}
