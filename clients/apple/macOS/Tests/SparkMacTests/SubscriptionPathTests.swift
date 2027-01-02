import Foundation
import SparkIngestion
import Testing
@testable import SparkMac

struct SubscriptionPathTests {
    private let url=URL(string:"https://example.invalid/feed")!

    @Test func domainNamesDoNotTurnSourceDirectoriesIntoApplicationPackages() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        for name in ["sample.app", "example.APP", "normal.com"] {
            let feed = Subscription(title: name, kind: "信息", url: url)
            let destination = LibraryWriter.archiveDestination(library, kind: "信息", title: name, source: name)
            let path = try destination.create(LibraryWriter.document(name, kind: "信息", source: name, body: "合成正文"))
            #expect(path.hasPrefix(library.prefix + feed.archiveFolder + "/"))
            if name == "normal.com" { #expect(feed.archiveFolder == "信息/normal.com") }
        }
        let loaded = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(Set(loaded.articles.map(\.source)) == ["sample.app", "example.APP", "normal.com"])
    }

    @Test func informationNamesAndReloadIdentity() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:" .模拟/研究 ",kind:"信息",url:url)
        let entries=["first","second"].map {
            FeedParser.Entry(title:"模型 / [评测]",link:"https://example.invalid/"+$0,body:"正文 "+$0,
                             key:$0,published:"2026-12-14")
        }
        let original="Spark/信息/模拟 研究/20261214_模型 评测.md"
        try LibraryWriter.write(location,path:original,text:"# 手写文稿")
        let rows=try LocalTasks.storeResults(feed,library:blank,entries:entries,index:EpisodeIndex(blank))
        #expect(Set(rows.map(\.path)).count==2)
        #expect(rows.allSatisfy { $0.path.hasPrefix("Spark/信息/模拟 研究/20261214_模型 评测（") && $0.path.hasSuffix("）.md") })
        #expect(try LibraryWriter.latest(location,path:original)=="# 手写文稿")
        for (row,entry) in zip(rows,entries) {
            #expect(try LibraryWriter.latest(location,path:row.path).contains(entry.body))
        }
        #expect(try LocalTasks.store(feed,library:blank,entries:entries)==0)
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(location))
        var renamed=entries[1]
        renamed.title="改标题"
        renamed.link="https://example.invalid/moved"
        #expect(try LocalTasks.store(feed,library:fresh,entries:[renamed])==0)
        #expect(fresh.articles.count==3)
    }

    @MainActor @Test func legacyConferenceKeepsTrackForEachOutputLayout() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let spark=location.folder.path+"/Spark"
        let track=spark+"/会议/模拟大会/2026/系统/分场"
        for output in [spark,spark+"/会议",spark+"/播客",spark+"/会议/模拟大会/2026"] {
            let data=try JSONSerialization.data(withJSONObject:[[
                "name":"订阅显示名","kind":"podcast","url":url.absoluteString,
                "output_dir":output,"folder":track,
            ]])
            let feed=try #require(try FeedSource.legacy(data,location:location).first)
            #expect(feed.kind=="会议")
            #expect(feed.legacyFolder=="会议/模拟大会/2026/系统/分场")
            let path=feed.archivePath(library,title:"模拟报告",published:"2026-12-14",identity:"talk")
            #expect(path=="Spark/会议/模拟大会/2026/系统/分场/transcripts/20261214_模拟报告.md")
            var savedByOlderVersion=feed
            savedByOlderVersion.kind="播客"
            #expect(savedByOlderVersion.archiveFolder==feed.archiveFolder)
            let jobs=LibraryJobs(location,defaults:nil)
            jobs.mergeFeeds([savedByOlderVersion])
            jobs.mergeFeeds([feed])
            #expect(jobs.subscriptions.count==1 && jobs.subscriptions.first?.kind=="会议")
            let stored=try LocalTasks.store(feed,library:library,entries:[
                FeedParser.Entry(title:"模拟报告",body:"合成会议正文",key:"talk",published:"2026-12-14"),
            ])
            #expect(stored==(output==spark ? 1:0))
            #expect(try LibraryWriter.latest(location,path:path).contains("合成会议正文"))
        }
        let data=try JSONSerialization.data(withJSONObject:[[
            "name":"来源","kind":"track","url":url.absoluteString,
            "output_dir":spark,"folder":spark+"/保险箱/../信息/旁路",
        ]])
        let feed=try #require(try FeedSource.legacy(data,location:location).first)
        #expect(feed.legacyFolder==nil)
        #expect(feed.archiveFolder=="信息/来源")
    }

    @Test func meetingHierarchyRejectsEscapesAndKeepsOldFlatTitleOnRetry() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let blank = try await LocalLibrary.load(LocalLibrary.scan(location))
        let spark = location.folder.path + "/Spark"
        for folder in [spark + "/会议/大会/../旁路", spark + "/会议/大会/保险箱/分组",
                       spark + "/会议/大会/.隐藏/分组", spark + "/会议/大会/回收站/分组",
                       spark + "外/会议/大会/分组", spark + "/会议/大会/分组\\旁路"] {
            let data = try JSONSerialization.data(withJSONObject: [[
                "name":"大会", "kind":"conference", "url":url.absoluteString,
                "output_dir":spark, "folder":folder
            ]])
            let feed = try #require(try FeedSource.legacy(data, location: location).first)
            #expect(feed.legacyFolder == nil)
            #expect(feed.archiveFolder == "会议/大会")
        }
        let feed = Subscription(title:"大会/2026/系统/分场", kind:"会议", url:url)
        #expect(feed.archiveFolder == "会议/大会/2026/系统/分场")
        let entry = FeedParser.Entry(title:"报告", body:"合成正文", key:"old", published:"2026-12-14")
        let path = "Spark/会议/大会 2026 系统 分场/20261214_报告_4.md"
        let text = "---\n" + entry.identityField(feed) + "---\n\n# 合成旧稿"
        try LibraryWriter.write(location, path:path, text:text)
        #expect(entry.path(in:blank, for:feed) == path)
        var new = entry
        new.key = "new"
        let rows = try LocalTasks.storeResults(feed, library:blank, entries:[entry,new], index:EpisodeIndex(blank))
        #expect(rows.map(\.path) == ["Spark/会议/大会/2026/系统/分场/20261214_报告.md"])
        #expect(try LibraryWriter.latest(location,path:path) == text)
    }

    @Test func informationRetriesUseOldDirectoryHashAndNumberedFilesAcrossGaps() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let blank = try await LocalLibrary.load(LocalLibrary.scan(location))
        let old = Subscription(title:"来源", kind:"信息", url:url)
        let feed = Subscription(title:"显示名", kind:"信息", url:URL(string:"https://example.invalid/changed")!,
                                legacyGroup:"分组", imported:true, archiveName:"来源",
                                legacyFolder:"信息跟进/来源", priorURLs:[url])
        let entries = ["hash","former","current","new"].map {
            FeedParser.Entry(title:"同题", body:"合成正文", key:$0, published:"2026-12-14")
        }
        let paths = [entries[0].flatPath(in:blank, for:old, kind:"信息跟进"),
                     "Spark/信息跟进/来源/20261214_同题_5.md", "Spark/信息/来源/20261214_同题_3.md"]
        for (entry,path) in zip(entries,paths) {
            let text = "---\n" + entry.identityField(old) + "---\n\n# 旧稿 " + entry.key
            try LibraryWriter.write(location,path:path,text:text)
            #expect(entry.path(in:blank,for:feed) == path)
        }
        let rows = try LocalTasks.storeResults(feed,library:blank,entries:entries,index:EpisodeIndex(blank))
        #expect(rows.map(\.path) == ["Spark/信息/来源/20261214_同题.md"])
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(try LocalTasks.store(feed,library:reopened,entries:entries) == 0)
        for (entry,path) in zip(entries,paths) {
            #expect(try LibraryWriter.latest(location,path:path).contains("# 旧稿 " + entry.key))
        }
    }

    @Test func sameGUIDWithChangedTitleAndAddressOnlyWritesOnce() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"模拟来源",kind:"信息",url:url)
        let original=FeedParser.Entry(title:"原题",link:"https://example.invalid/old",body:"原正文",key:"stable",published:"2026-12-14")
        let moved=FeedParser.Entry(title:"新题",link:"https://example.invalid/new",body:"新正文",key:"stable",published:"2026-12-15")
        let rows=try LocalTasks.storeResults(feed,library:blank,entries:[original,moved],index:EpisodeIndex(blank))
        #expect(rows.map(\.path)==["Spark/信息/模拟来源/20261214_原题.md"])
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(try LocalTasks.store(feed,library:reopened,entries:[moved])==0)
        #expect(reopened.articles.count==1)
    }

    @Test func filenameUsesLocalDayForInstantsAndKeepsDateOnly() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let zone=try #require(TimeZone(secondsFromGMT:8*3600))
        let feed=Subscription(title:"来源",kind:"信息",url:url)
        let instant=feed.archivePath(library,title:"文章",published:"2026-12-14T23:45:00.123Z",identity:"a",timeZone:zone)
        let date=feed.archivePath(library,title:"文章",published:"2026-12-14",identity:"a",timeZone:zone)
        #expect(instant=="Spark/信息/来源/20261215_文章.md")
        #expect(date=="Spark/信息/来源/20261214_文章.md")
    }

    @Test func publicationRetriesWhenAnotherWriterOccupiesTheName() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"模拟来源",kind:"信息",url:url)
        let entry=FeedParser.Entry(title:"同名",body:"订阅正文",key:"entry",published:"2026-12-14")
        let original=entry.path(in:blank,for:feed)
        var checks=0
        let rows=try LocalTasks.storeResults(feed,library:blank,entries:[entry],index:EpisodeIndex(blank),
            checkAuthorization:{
                checks+=1
                if checks==2 {try LibraryWriter.write(location,path:original,text:"# 另一份文稿")}
            })
        let row=try #require(rows.first)
        #expect(row.path != original && row.path.hasSuffix("）.md"))
        #expect(try LibraryWriter.latest(location,path:original)=="# 另一份文稿")
        #expect(try LibraryWriter.latest(location,path:row.path).contains(entry.body))
    }

    @MainActor @Test(arguments: [false, true])
    func rssAudioUsesTheNumberedManuscriptAfterReload(legacy: Bool) async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"音频节目",kind:"播客",url:url,download:true,imported:legacy)
        let entries=["one","two"].map {
            FeedParser.Entry(title:"同名一集",link:"https://example.invalid/"+$0,key:$0,
                             enclosure:"https://example.invalid/"+$0+".mp3",published:"2026-12-14")
        }
        let rows=try LocalTasks.storeResults(feed,library:blank,entries:entries,index:EpisodeIndex(blank))
        let first=try #require(rows.first)
        let second=try #require(rows.last)
        let folder="Spark/播客/音频节目/"+(legacy ? "transcripts/":"")
        #expect(first.path==folder+"20261214_同名一集.md")
        #expect(second.path.hasPrefix(folder+"20261214_同名一集（") && second.path.hasSuffix("）.md"))
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(location))
        let audio=OfflineCapture.Asset(data:Data("合成音频".utf8),ext:"mp3")
        var renamedFeed=feed
        renamedFeed.imported=false
        renamedFeed.archiveName=feed.title
        renamedFeed.title="节目改名"
        renamedFeed.priorURLs=[feed.url]
        renamedFeed.url=URL(string:"https://example.invalid/new-feed")!
        var renamedEntry=entries[1]
        renamedEntry.title="单集改名"
        renamedEntry.published="2026-12-15"
        let retryEntry=renamedEntry
        let added=try await LocalTasks.update(renamedFeed,library:reopened,read:{_,_ in [retryEntry]},
            fetch:{ url,type,_ in
                #expect(url.lastPathComponent=="two.mp3" && type=="audio/")
                return audio
            })
        #expect(added==0)
        #expect(!(try LibraryWriter.latest(location,path:first.path).contains("audio_file:")))
        let audioName="同名一集-"+audio.name.prefix(12)+".mp3"
        #expect(try LibraryWriter.latest(location,path:second.path).contains("audio_file: "+audioName+"\n"))
        let final=try await LocalLibrary.load(LocalLibrary.scan(location))
        let attachment=try #require(LibraryAsset.resolve(audioName,from:second.path))
        #expect(attachment==folder+audioName)
        let storedAudio=try #require(final.asset(attachment))
        #expect(try await storedAudio.read()==audio.data)
        #expect(final.articles.count==2)
    }

    @Test func longMultibyteNamesKeepNumberAndExtension() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:String(repeating:"节",count:120),kind:"播客",url:url)
        let title=String(repeating:"😀",count:100)
        let now=try Date("2026-12-14T12:00:00Z",strategy:.iso8601)
        let first=feed.archivePath(library,title:title,published:"",identity:"a",now:now)
        try LibraryWriter.write(location,path:first,text:"# 第一篇")
        let second=feed.archivePath(library,title:title,published:"",identity:"b",now:now)
        let file=(second as NSString).lastPathComponent
        let expected=Calendar.current.component(.day,from:now)
        #expect(file.hasPrefix("202612\(expected)_"))
        #expect(file.hasSuffix("）.md") && file.utf8.count<=255)
        #expect(((feed.archiveFolder as NSString).lastPathComponent).utf8.count<=255)
        try LibraryWriter.write(location,path:second,text:"# 第二篇")
        #expect(try LibraryWriter.latest(location,path:first)=="# 第一篇")
    }

    @Test(arguments: [false, true], [false, true])
    func numberedEpisodeKeepsVideoAndManuscriptOnRetry(legacy: Bool, existingHashName: Bool) async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:legacy ? "模拟节目":"transcripts",kind:"播客",url:url,format:"youtube",imported:legacy)
        let entries=["T0000000001","T0000000002"].map {
            FeedParser.Entry(title:"同名一集",link:"https://www.youtube.com/watch?v="+$0,key:"yt:video:"+$0,
                             published:"2026-12-14")
        }
        let package="Spark/播客/"+feed.title+"/"
        let pending=try VideoRefresh(feed:feed,entries:entries,previous:[],library:blank,index:EpisodeIndex(blank))
        let first=try #require(pending.rows.first{$0.video==entries[0].videoID})
        let second=try #require(pending.rows.first{$0.video==entries[1].videoID})
        let manuscriptFolder=package+(legacy ? "transcripts/":"")
        #expect(first.path==manuscriptFolder+"20261214_同名一集.md")
        #expect(second.path.hasPrefix(manuscriptFolder+"20261214_同名一集（") && second.path.hasSuffix("）.md"))
        try await EpisodeWriter.save(first,feed:feed,library:blank,mode:.link)
        let video=OfflineCapture.Asset(data:Data("合成视频".utf8),ext:"mp4")
        let name=existingHashName ? video.name : "同名一集-ccf4f379451d.mp4"
        let attachment=(legacy ? "../attachments/":"attachments/")+name
        if existingHashName {
            try await EpisodeWriter.save(second,feed:feed,library:blank,mode:.link)
            try OfflineCapture.store(video,at:package+"attachments/attachment.md",library:blank)
            let original=try LibraryWriter.latest(location,path:second.path)
            let old="---\nvideo_file: "+attachment+"\n"+original.dropFirst(4)+"\n\n[播放视频](<"+attachment+">)\n"
            try LibraryWriter.write(location,path:second.path,text:old,expected:original)
        } else {
            let complete=try await EpisodeWriter.save(second,feed:feed,library:blank,mode:.video,
                subtitles:{_ in throw NoCaptionTracks()},video:{_ in video})
            #expect(!complete)
        }
        let fresh=try await LocalLibrary.load(LocalLibrary.scan(location))
        let reloaded=try VideoRefresh(feed:feed,entries:entries,previous:[],library:fresh,index:EpisodeIndex(fresh))
        let retry=try #require(reloaded.rows.first{$0.video==second.video})
        #expect(reloaded.added==0 && retry.path==second.path && retry.needsCaptions==true)
        let captions="合成字幕。补在原文稿中。"
        try await EpisodeWriter.save(retry,feed:feed,library:fresh,mode:.subtitles,subtitles:{_ in captions})
        let final=try await LocalLibrary.load(LocalLibrary.scan(location))
        let text=try LibraryWriter.latest(location,path:second.path)
        #expect(text.contains("video_file: "+attachment+"\n") && text.contains("合成字幕"))
        #expect(text.contains("[播放视频](<"+attachment+">)"))
        #expect(LibraryAsset.resolve(attachment,from:second.path)==package+"attachments/"+name)
        let storedVideo=try #require(final.asset(package+"attachments/"+name))
        #expect(try await storedVideo.read()==video.data)
        let raw=OfflineCapture.Asset(data:Data(captions.utf8),ext:"txt",episodeTranscript:true)
        #expect(TranscriptEvidence.reference(text)=="attachments/"+raw.name)
        let document=try #require(final.records[second.path]?.article)
        #expect(await TranscriptEvidence.read(document,in:final)==captions)
        #expect(final.articles.count==2)
        #expect(!(try LibraryWriter.latest(location,path:first.path).contains("合成字幕")))
    }

    @Test func staleRetryFindsOldNumberedManuscriptWithoutRewritingIt() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"模拟大会",kind:"会议",url:url)
        let entry=FeedParser.Entry(title:"报告 # [系统]",body:"合成正文",key:"talk",published:"2026-12-14")
        let old="Spark/会议/模拟大会/transcripts/20261214_报告 # [系统]_2.md"
        let document=LibraryWriter.document(entry.title,kind:feed.kind,source:feed.title,body:"原文")
        let original="---\n"+entry.identityField(feed)+document.dropFirst(4)
        try LibraryWriter.write(location,path:old,text:original)
        #expect(entry.path(in:blank,for:feed)==old)
        #expect(try LocalTasks.store(feed,library:blank,entries:[entry])==0)
        #expect(try LibraryWriter.latest(location,path:old)==original)
        let new=feed.archivePath(blank,title:"20261214_报告  # [系统].md",published:entry.published,identity:"new")
        #expect(new=="Spark/会议/模拟大会/20261214_报告 系统.md")
    }

    @Test func conferenceRefreshRecognizesOldPodcastHashAfterSourceURLChange() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let old=Subscription(title:"模拟大会",kind:"播客",url:url,format:"youtube",imported:true)
        let entry=FeedParser.Entry(title:"报告改题",link:"https://youtu.be/T0000000001",key:"yt:video:T0000000001",published:"2026-12-14")
        let flat=entry.flatPath(in:blank,for:old)
        let original=LibraryWriter.document("原报告",kind:"播客",source:old.title,body:"历史正文")
        try LibraryWriter.write(location,path:flat,text:original)
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(location))
        var feed=old
        feed.kind="会议"
        feed.legacyFolder="会议/模拟大会/系统"
        feed.priorURLs=[url]
        feed.url=URL(string:"https://example.invalid/new-feed")!
        let index=EpisodeIndex(reopened)
        #expect(index.videos.isEmpty)
        let refreshed=try VideoRefresh(feed:feed,entries:[entry],previous:[],library:reopened,index:index)
        #expect(refreshed.added==0 && refreshed.rows.first?.status == .known)
        #expect(refreshed.rows.first?.path==flat)
        #expect(try LibraryWriter.latest(location,path:flat)==original)
    }

    @MainActor @Test func serviceEpisodeImportUsesConferenceArchiveAndPreservesExistingNotes() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let api=try ServiceConnection(address:"https://fixture.invalid",token:String(repeating:"a",count:32)) { _ in
            Issue.record("导入合成结果时触发了服务请求")
            throw URLError(.notConnectedToInternet)
        }
        let info=ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                        paired:false,episode:true,remaining:0)
        let feed=Subscription(title:"大会",kind:"播客",url:url,format:"youtube",imported:true,
                              legacyFolder:"会议/大会/系统")
        let sync=ServiceSync(link:ServiceLink(api:api,info:info),library:library,book:SyncReceipts(nil))
        func job(_ video:String)->ServiceConnection.Job {
            .init(id:video,state:"done",stage:"done",video:video,summary:"合成小结",transcript:"合成正文",error:nil,source:"youtube")
        }
        let manual="Spark/会议/大会/系统/transcripts/20261214_同名报告.md"
        try LibraryWriter.write(location,path:manual,text:"# 人工原稿")
        let first=try await sync.importEpisode(job("T0000000001"),title:"同名报告",kind:feed.kind,feed:feed,published:"2026-12-14")
        let second=try await sync.importEpisode(job("T0000000002"),title:"同名报告",kind:feed.kind,feed:feed,published:"2026-12-14")
        let one=try #require(EpisodeIndex(first).videos["T0000000001"]), two=try #require(EpisodeIndex(second).videos["T0000000002"])
        #expect(one != two && [one,two].allSatisfy { $0.hasPrefix("Spark/会议/大会/系统/transcripts/20261214_同名报告（") })
        #expect(try LibraryWriter.latest(location,path:manual)=="# 人工原稿")
        await #expect(throws:LibraryWriter.Failure.self) {
            try await sync.importEpisode(job("T0000000001"),title:"改名的报告",kind:feed.kind,feed:feed,published:"2026-12-15")
        }
    }
}
