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

extension SubscriptionPlanTests {
    @MainActor @Test func rssLinkSurvivesCheckCollectRefreshAndReopen() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let defaults = UserDefaults(suiteName:testSuite("rss-link."+UUID().uuidString))
        let workspace = Workspace(local:library,defaults:defaults)
        let jobs = try #require(workspace.jobs)
        let feed = Subscription(title:"Planet Money",kind:"播客",url:URL(string:"https://feeds.npr.org/510289/podcast.xml")!)
        let entries = (0..<355).map { i in
            FeedParser.Entry(title:i == 0 ? "The most economic holiday movie (Classic)" : "Episode \(i)",
                             link:"https://example.invalid/\(i)",body:"节目简介",key:"episode-\(i)",
                             enclosure:"https://media.invalid/\(i).mp3",published:"2026-12-25T21:00:00Z",duration:"1446")
        }
        jobs.subscriptions=[feed]
        // These were waiting before this check, so the choice is still the person's.
        jobs.results[feed.id]=try FeedResult.checking(entries,feed:feed,library:library,previous:[],index:EpisodeIndex(library))
        jobs.checkSubscriptions([feed],workspace:workspace,read:{_,_ in entries})
        await jobs.task?.value
        let first = try #require(jobs.results[feed.id]?.first)
        let selection:Set<String> = [first.choice(feed)]
        let plan = SubscriptionPlan(feeds:jobs.subscriptions,rows:jobs.results,selected:selection,scope:[],
                                    mode:.link,target:jobs.episodeTarget)
        #expect(!plan.includesYouTube && !plan.preview.contains("视频缺稿"))
        #expect(SubscriptionResults.modes(for:[feed],rows:jobs.results) == [.link])
        var withText = first
        withText.vtt = "https://example.invalid/episode.vtt"
        #expect(SubscriptionResults.modes(for:[feed],rows:[feed.id:[withText]]) == [.subtitles,.link])
        let channel = Subscription(title:"频道",kind:"播客",url:URL(string:"https://www.youtube.com/@example")!,format:"youtube")
        #expect(SubscriptionResults.modes(for:[channel],rows:[:]) == EpisodeMode.allCases)
        jobs.collect(selection,mode:.link,workspace:workspace,plan:plan,read:{_,_ in entries})
        await jobs.task?.value
        let saved = try #require(jobs.results[feed.id]?.first)
        #expect(saved.isLinkOnly && !saved.selectable && saved.resultLabel == "仅链接")
        let original = try LibraryWriter.latest(location,path:saved.path)
        #expect(original.contains("节目简介") && original.contains("[媒体](<https://media.invalid/0.mp3>)"))
        #expect(!original.contains("audio_file:"))
        jobs.checkSubscriptions(jobs.subscriptions,workspace:workspace,read:{_,_ in entries})
        await jobs.task?.value
        let refreshed = try #require(jobs.results[feed.id])
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        let fresh = try FeedResult.checking(entries,feed:feed,library:reopened,previous:[],index:EpisodeIndex(reopened))
        for rows in [refreshed,fresh] {
            #expect(rows.count == 355 && rows.savedCount == 1)
            #expect(rows.filter(\.isLinkOnly).map(\.path) == [saved.path])
            #expect(rows.first?.resultLabel == "仅链接")
        }
        #expect(try LibraryWriter.latest(location,path:saved.path) == original)
        let old = original.replacingOccurrences(of:"spark_rss_link: true\n",with:"")
        #expect(old != original)
        try LibraryWriter.write(location,path:saved.path,text:old,expected:original)
        let legacy = try await LocalLibrary.load(LocalLibrary.scan(location))
        let oldRows = try FeedResult.checking(entries,feed:feed,library:legacy,previous:[],index:EpisodeIndex(legacy))
        #expect(oldRows.filter(\.isLinkOnly).map(\.path) == [saved.path])
        #expect(try LibraryWriter.latest(location,path:saved.path) == old)
        let youtube = FeedResult(entries[0],path:"video.md",video:"abcdefghijk",status:.link)
        #expect(youtube.canCollect(.subtitles) && !youtube.canCollect(.link))
        #expect(youtube.resultLabel == "仅链接 · 可补下载")
    }

    @Test func rssLegacyFooterDoesNotOverrideSavedAudioOrTranscript() {
        let note = "---\nspark_subscription_key: old\n---\n# 节目\n简介\n\n[媒体](<https://example.invalid/a.mp3>)\n"
        #expect(FeedResult.rssLinkOnly(note))
        for field in ["audio_file: local.mp3", "spark_transcript: original.vtt", "spark_subtitles: true"] {
            #expect(!FeedResult.rssLinkOnly(note.replacingOccurrences(of:"\n---\n",with:"\n"+field+"\n---\n")))
        }
        #expect(!FeedResult.rssLinkOnly(note+"## 整理稿\n全文"))
    }
}

extension SubscriptionPlanTests {
    @MainActor @Test func rssPublishedTranscriptEnablesOnlySubtitleUpgrade() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let blank = try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed = Subscription(title:"节目",kind:"播客",url:URL(string:"https://feed.invalid/rss")!)
        var entry = FeedParser.Entry(title:"访谈",link:"https://feed.invalid/show",body:"简介",key:"stable",enclosure:"https://feed.invalid/a.mp3")
        let saved = try #require(LocalTasks.storeResults(feed,library:blank,entries:[entry],index:EpisodeIndex(blank),linkOnly:true).first)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        entry.vtt = "https://feed.invalid/new.vtt"
        let rows = try FeedResult.checking([entry],feed:feed,library:library,previous:[saved],index:EpisodeIndex(library))
        let row = try #require(rows.first)
        #expect(row.path == saved.path && row.isLinkOnly)
        #expect(row.canCollect(.subtitles))
        #expect(!row.canCollect(.link) && !row.canCollect(.video) && !row.canCollect(.fallback))
        #expect(SubscriptionResults.modes(for:[feed],rows:[feed.id:rows]) == [.subtitles,.link])
    }
}

extension SubscriptionPlanTests {
    /// A pause while the transcripts of a feed are made: what is made already is written, the rest waits.
    @MainActor @Test func aPauseKeepsWhatIsPreparedFromAFeed() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"节目",kind:"播客",url:URL(string:"https://feed.invalid/rss")!)
        let entries=(1...2).map { n in
            var entry=FeedParser.Entry(title:"访谈\(n)",link:"https://feed.invalid/show\(n)",body:"简介\(n)",key:"episode\(n)",enclosure:"https://feed.invalid/\(n).mp3")
            entry.vtt="https://feed.invalid/\(n).vtt"
            return entry
        }
        let bare=entries.map { entry in var old=entry; old.vtt=nil; return old }
        _=try LocalTasks.storeResults(feed,library:blank,entries:bare,index:EpisodeIndex(blank),linkOnly:true)
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let workspace=Workspace(local:library,defaults:UserDefaults(suiteName:testSuite("rss-pause."+UUID().uuidString)))
        let jobs=try #require(workspace.jobs)
        jobs.subscriptions=[feed]
        jobs.checkSubscriptions([feed],workspace:workspace,read:{_,_ in entries})
        await jobs.task?.value
        let rows=try #require(jobs.results[feed.id])
        let selected=Set(rows.map { $0.choice(feed) })
        let plan=SubscriptionPlan(feeds:jobs.subscriptions,rows:jobs.results,selected:selected,scope:[],mode:.subtitles,target:jobs.episodeTarget)
        let raw="WEBVTT\n\n00:00.000 --> 00:05.000\n文字稿。\n"
        let attachment=try EpisodeTranscript(.init(data:Data(raw.utf8),ext:"vtt",episodeTranscript:true))
        let prepared=RSSPodcast(attachment:attachment,fields:"spark_subtitles: true\nspark_text_source: rss\nspark_transcript: \"\(attachment.link)\"\n",body:"## 整理稿\n文字稿。")
        let board=jobs.board
        jobs.collect(selected,mode:.subtitles,workspace:workspace,plan:plan,prepareRSS:{_,_,_ in
            await MainActor.run { board.pause(board.runs[0].id) }
            return prepared
        },read:{_,_ in entries})
        await jobs.task?.value
        let run=try #require(board.runs.first)
        #expect(run.state == .paused && run.done == 1 && run.left == 1)
        // Two links stand in the library, and only the first has its transcript.
        let after=try await LocalLibrary.load(LocalLibrary.scan(location))
        let texts=try after.records.keys.map { try LibraryWriter.latest(location,path:$0) }
        #expect(texts.count == 2 && texts.filter { $0.contains("文字稿。") }.count == 1)
    }

    @MainActor @Test func rssPublishedTranscriptUpdatesOriginalOnceAndRejectsStalePlan() async throws {
        let location=try LibraryLocation(WorkflowTests().root())
        let blank=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"节目",kind:"播客",url:URL(string:"https://feed.invalid/rss")!)
        let entry=FeedParser.Entry(title:"访谈",link:"https://feed.invalid/show",body:"保留原简介",key:"episode",enclosure:"https://feed.invalid/a.mp3")
        let saved=try #require(LocalTasks.storeResults(feed,library:blank,entries:[entry],index:EpisodeIndex(blank),linkOnly:true).first)
        let original=try LibraryWriter.latest(location,path:saved.path)
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let workspace=Workspace(local:library,defaults:UserDefaults(suiteName:testSuite("rss."+UUID().uuidString)))
        let jobs=try #require(workspace.jobs)
        jobs.subscriptions=[feed]
        let updated:FeedParser.Entry = {
            var item=entry
            item.vtt="https://feed.invalid/show.vtt"
            return item
        }()
        jobs.checkSubscriptions([feed],workspace:workspace,read:{_,_ in [updated]})
        await jobs.task?.value
        let row=try #require(jobs.results[feed.id]?.first)
        let selected:Set<String>=[row.choice(feed)]
        let plan=SubscriptionPlan(feeds:jobs.subscriptions,rows:jobs.results,selected:selected,scope:[],
                                  mode:.subtitles,target:jobs.episodeTarget)
        let raw="WEBVTT\n\n00:00.000 --> 00:05.000\n新增的文字稿。\n"
        let attachment=try EpisodeTranscript(.init(data:Data(raw.utf8),ext:"vtt",episodeTranscript:true))
        let prepared=RSSPodcast(attachment:attachment,
            fields:"spark_subtitles: true\nspark_text_source: rss\nspark_transcript: \"\(attachment.link)\"\n",
            body:"## 整理稿\n新增的文字稿。")
        actor Calls {
            var count=0
            func record() {count+=1}
        }
        let calls=Calls()
        for _ in 0..<2 {
            jobs.collect(selected,mode:.subtitles,workspace:workspace,plan:plan,prepareRSS:{_,_,_ in
                await calls.record()
                return prepared
            },read:{_,_ in [updated]})
            await jobs.task?.value
        }
        #expect(await calls.count == 1)
        // The link that got its transcript shows as done, not as skipped.
        #expect(jobs.board.runs.contains { $0.items.map(\.state) == [.done] })
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(reopened.articles.count == 1)
        let article=try #require(reopened.records[saved.path]?.article)
        let text=try LibraryWriter.latest(location,path:saved.path)
        #expect(MarkdownIdentity(text).id == MarkdownIdentity(original).id)
        #expect(text.contains("保留原简介") && text.contains("[媒体]") && !text.contains("spark_rss_link:"))
        #expect(text.components(separatedBy:"新增的文字稿。").count == 2)
        #expect(await TranscriptEvidence.read(article,in:reopened) == raw)
        let rows=try FeedResult.checking([updated],feed:feed,library:reopened,previous:[],index:EpisodeIndex(reopened))
        #expect(rows.count == 1 && rows.first?.status == .known && rows.first?.selectable == false)
    }
}
