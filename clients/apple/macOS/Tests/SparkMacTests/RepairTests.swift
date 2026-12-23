import Foundation
import Testing
@testable import SparkMac

@MainActor struct RepairTests {
    @Test func doubleRenameAndInPlaceReplacement() async throws {
        let (loc,lib,prefs)=try await RoundOne().fixture()
        let first=Workspace(local:lib,defaults:prefs)
        let item=lib.articles[0]
        first.toggleFlag(item,star:true)
        var path=item.documents[0].path
        try first.journal?.save(.init(id:"mark",block:1,start:0,quote:"test",comment:"comment",total:1,before:"",after:""),path:path)
        for next in ["Spark/信息/b.md","Spark/信息/c.md"] {
            try FileManager.default.moveItem(at:loc.folder.appendingPathComponent(path),to:loc.folder.appendingPathComponent(next))
            path=next
            let ws=Workspace(local:try await LocalLibrary.load(LocalLibrary.scan(loc)),defaults:prefs)
            #expect(ws.stars.contains(item.id))
            #expect(ws.journal?.marks(path).count==1)
        }
        try Data("# New title\n\nNew body".utf8).write(to:loc.folder.appendingPathComponent(path))
        let reopened=Workspace(local:try await LocalLibrary.load(LocalLibrary.scan(loc)),defaults:prefs)
        #expect(reopened.stars.isEmpty)
        #expect(reopened.journal?.marks(path).isEmpty==true)
    }

    @Test func concurrentReadAndOptOut() async throws {
        let (loc,lib,prefs)=try await RoundOne().fixture()
        let a=Workspace(local:lib,defaults:prefs)
        a.jobs?.subscriptions=[Subscription(title:"X",kind:"信息",url:URL(string:"https://example.org")!,automatic:true)]
        let b=Workspace(local:lib,defaults:prefs)
        a.catalog.mark([lib.articles[0]])
        b.catalog.mark([lib.articles[1]])
        a.jobs?.subscriptions[0].automatic=false
        b.jobs?.subscriptions[0].download=true
        #expect(b.jobs?.scheduledFeeds().isEmpty==true)
        #expect(b.jobs?.subscriptions.first?.download==true)
        a.jobs?.turns=[ReviewTurn(text:"A",sources:[])]
        b.jobs?.turns=[ReviewTurn(text:"B",sources:[])]
        a.applyOrganization([lib.articles[0].id],action:"加标签",tag:"一")
        b.applyOrganization([lib.articles[1].id],action:"折叠",tag:"")
        let jobs=LibraryJobs(loc,defaults:prefs)
        #expect(jobs.turns.map(\.text)==["B","A"])
        #expect(jobs.organization.history.count==2 && jobs.organization.entries.count==2)
        let reopened=Workspace(local:lib,defaults:prefs)
        #expect(reopened.catalog.seen.count==2)
    }

    @Test func sharedHomepageAndAnonymous() async throws {
        let (loc,lib,_)=try await RoundOne().fixture()
        let feed=Subscription(title:"X",kind:"信息",url:URL(string:"https://example.org/feed")!)
        let rows=["a","b"].flatMap { value in
            [FeedParser.Entry(title:"Same",link:"https://example.org/home",key:value),
             FeedParser.Entry(title:"Same",body:value)]
        }
        #expect(try LocalTasks.store(feed,library:lib,entries:rows)==4)
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(try LocalTasks.store(feed,library:fresh,entries:rows)==0)
    }

    @Test func titleEdit() async throws {
        let (loc,lib,prefs)=try await RoundOne().fixture()
        let ws=Workspace(local:lib,defaults:prefs)
        let item=lib.articles[0]
        let path=item.documents[0].path
        ws.toggleFlag(item,star:true)
        try ws.journal?.save(.init(id:"mark",block:1,start:0,quote:"test",comment:"comment",total:1,before:"",after:""),path:path)
        try LibraryWriter.write(loc,path:path,text:"# Edited title\n\nEdited body",expected:item.originals[path])
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(loc))
        ws.reload(fresh,editedPath:path)
        let reopened=Workspace(local:fresh,defaults:prefs)
        #expect(reopened.stars.contains(item.id))
        #expect(reopened.journal?.marks(path).count==1)
    }

    @Test func largeBackup() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let prefs = try #require(UserDefaults(suiteName: testSuite("SparkBackup-Large-" + UUID().uuidString)))
        var journal = ReadingJournal(loc, defaults: prefs)
        let minimumSize = 7 * 1024 * 1024
        // Spread 7 MiB of comments across four documents to stay below the per-document limit.
        let note = String(repeating: "Reading note. ", count: 128 * 1024)
        for number in 1...4 {
            let path = "Spark/信息/large-backup-\(number).md"
            let quote = "Content \(number)"
            try LibraryWriter.write(loc, path: path, text: "# Item \(number)\n\n\(quote)")
            try journal.save(.init(id: "mark-\(number)", block: 1, start: 0, quote: quote,
                                   comment: "\(number). \(note)", total: 1, before: "", after: ""), path: path)
        }

        let state = try ReadingJournal.exportState(loc, defaults: prefs)
        try #require(state.count >= minimumSize)
        let destination = try WorkflowTests().root()
        let backup = try await LibraryBackup.transfer(from: loc, to: destination, state: state, active: loc)
        let restored = try await LibraryBackup.transfer(from: backup.0, to: WorkflowTests().root())
        #expect(restored.1 == state)

        let invalid = Data(repeating: 0xff, count: minimumSize)
        do {
            _ = try await LibraryBackup.transfer(from: loc, to: destination, state: invalid, active: loc)
            Issue.record("备份接受了损坏的阅读状态。")
        } catch let error as LibraryWriter.Failure {
            #expect(error.errorDescription == "阅读状态格式损坏，未创建副本。")
        }
    }

    @Test func retryOnlySubtitles() async throws {
        let (loc,lib,_)=try await RoundOne().fixture()
        let feed=Subscription(title:"X",kind:"播客",url:URL(string:"https://www.youtube.com/@example")!,format:"youtube")
        let entry=FeedParser.Entry(title:"Test",link:"https://www.youtube.com/watch?v=V0000000001",key:"yt:video:V0000000001")
        let row=try #require(VideoRefresh(feed:feed,entries:[entry],previous:[],library:lib,index:EpisodeIndex(lib)).rows.first)
        let success=try await EpisodeWriter.save(row,feed:feed,library:lib,mode:.video,subtitles:{_ in throw URLError(.timedOut)},video:{_ in .init(data:Data("fixture".utf8),ext:"mp4")})
        #expect(!success)
        let next=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let retry=try #require(VideoRefresh(feed:feed,entries:[entry],previous:[],library:next,index:EpisodeIndex(next)).rows.first)
        #expect(retry.needsCaptions==true && retry.selectable)
        let complete=try await EpisodeWriter.save(retry,feed:feed,library:next,mode:.video,subtitles:{_ in "字幕"},video:{_ in throw URLError(.cancelled)})
        #expect(complete)
        let text=try LibraryWriter.latest(loc,path:row.path)
        #expect(text.contains("spark_subtitles: true") && text.components(separatedBy:"video_file:").count==2)
    }
}
