import Foundation
import Testing
@testable import SparkMac

@MainActor struct SubscriptionPauseTests {
    @Test(arguments:["限流","机器人验证","私有视频","字幕待生成"])
    func mixedBatch(_ reason:String) async throws {
        let (_,library,_)=try await RoundOne().fixture()
        let defaults=try #require(UserDefaults(suiteName:testSuite("pause."+UUID().uuidString)))
        let workspace=Workspace(local:library,defaults:defaults)
        let jobs=try #require(workspace.jobs)
        let feeds=["one","two","rss"].map { name in
            Subscription(title:name,kind:"信息",url:URL(string:name=="rss" ? "https://example.org/feed":"https://www.youtube.com/@"+name)!,format:name=="rss" ? "rss":"youtube")
        }
        let entries=Dictionary(uniqueKeysWithValues:feeds.enumerated().map { n,feed in
            let id="V000000000"+String(n)
            let entry=FeedParser.Entry(title:feed.title,link:feed.isYouTube ? "https://www.youtube.com/watch?v="+id:"https://example.org/article",key:feed.isYouTube ? "yt:video:"+id:"article")
            return (feed.id,[entry])
        })
        jobs.subscriptions=feeds
        jobs.presentedFeeds=feeds.map(\.id)
        var selection=Set<String>()
        for feed in feeds {
            let rows=try FeedResult.discover(entries[feed.id]!,feed:feed,library:library,previous:[],index:EpisodeIndex(library))
            jobs.results[feed.id]=rows
            selection.insert(try #require(rows.first).choice(feed))
        }
        let second=jobs.results[feeds[1].id]
        let mode:EpisodeMode=["机器人验证","字幕待生成"].contains(reason) ? .video:.subtitles
        let plan=SubscriptionPlan(feeds:feeds,rows:jobs.results,selected:selection,scope:[],mode:mode,target:jobs.episodeTarget)
        // Chosen before and not done: it is not forgotten when something else is run.
        jobs.leftChosen=["earlier"]
        jobs.collect(selection,mode:mode,workspace:workspace,plan:plan,timedSubtitles:{ _ in
            throw LibraryWriter.Failure(reason,sourceIssue:reason=="限流" ? .limited:(reason=="字幕待生成" ? .pending:.access),pauseYouTube:reason=="机器人验证")
        },video:{_ in
            #expect(reason=="字幕待生成")
            return .init(data:Data("fixture".utf8),ext:"mp4")},read:{feed,_ in entries[feed.id]!})
        await jobs.task?.value
        let first=try #require(jobs.results[feeds[0].id]?.first)
        #expect(first.error?.contains(reason)==true)
        #expect(jobs.results[feeds[2].id]?.first?.selectable == false)
        if reason=="私有视频" {
            #expect(jobs.results[feeds[1].id]?.first?.error==reason)
        } else if reason != "字幕待生成" {
            #expect(jobs.results[feeds[1].id]==second)
            #expect(jobs.importSummary.contains("YouTube 已暂停"))
        }
        // What never started is still chosen after a relaunch, under the same key, and nothing runs by itself.
        let again=try #require(Workspace(local:workspace.local ?? library,defaults:defaults).jobs)
        let paused=reason != "私有视频" && reason != "字幕待生成"
        // The rows come back with the next check; they are found again by the same keys.
        let found=try FeedResult.discover(entries[feeds[1].id]!,feed:feeds[1],library:workspace.local ?? library,previous:[],index:EpisodeIndex(library))
        let waiting=paused ? Set(found.map { $0.choice(feeds[1]) }) : []
        #expect(again.leftChosen == waiting.union(["earlier"]))
        #expect(again.task==nil)
        if reason=="字幕待生成" {
            #expect(first.needsCaptions==true)
            let latest=try #require(workspace.local)
            let refreshed=try FeedResult.discover(entries[feeds[0].id]!,feed:feeds[0],library:latest,previous:[first],index:EpisodeIndex(latest))
            #expect(refreshed.first?.error==first.error)
        }
    }

    /// What collecting one episode writes about the subscription must not refuse the next ones.
    @Test func severalEpisodesOfOneShow() async throws {
        let (_,library,_)=try await RoundOne().fixture()
        let defaults=try #require(UserDefaults(suiteName:testSuite("several."+UUID().uuidString)))
        let workspace=Workspace(local:library,defaults:defaults)
        let jobs=try #require(workspace.jobs)
        let feed=Subscription(title:"one",kind:"播客",url:URL(string:"https://www.youtube.com/@one")!,format:"youtube")
        let entries=(1...3).map { FeedParser.Entry(title:"E\($0)",link:"https://www.youtube.com/watch?v=V000000000\($0)",key:"yt:video:V000000000\($0)") }
        jobs.subscriptions=[feed]
        jobs.presentedFeeds=[feed.id]
        let rows=try FeedResult.discover(entries,feed:feed,library:library,previous:[],index:EpisodeIndex(library))
        jobs.results[feed.id]=rows
        jobs.collect(Set(rows.map(\.id)),mode:.link,workspace:workspace)
        await jobs.task?.value
        let collected=try #require(jobs.results[feed.id])
        #expect(collected.map(\.error) == [nil,nil,nil])
        #expect(collected.allSatisfy { $0.status == .link })
    }
}
