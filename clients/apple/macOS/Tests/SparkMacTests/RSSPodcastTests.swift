import Foundation
import Testing
@testable import SparkMac

@MainActor struct RSSPodcastTests {
    let feed=Subscription(title:"Podnews",kind:"播客",url:URL(string:"https://podnews.net/rss")!,mediaHost:"cdn.podnews.net",format:"rss")

    @Test func domains() throws {
        var item=FeedParser.Entry(vtt:"https://cdn.podnews.net/sample.vtt")
        _=try RSSPodcast.authorizedURL(item,feed:feed)
        item.enclosure="//CDN.podnews.net:443/folder/../sample.vtt?audio=1"
        #expect(throws: (any Error).self) {try RSSPodcast.authorizedURL(item,feed:feed)}
        item.enclosure="https://cdn.podnews.net/sample.vtt"
        item.vtt="https://cdn.podnews.net/sample.vtt#caption"
        #expect(throws: (any Error).self) {try RSSPodcast.authorizedURL(item,feed:feed)}
        item.enclosure=""
        for address in ["https://cdn.podnews.net.evil.org/a.vtt","http://podnews.net/a.vtt","https://podnews.net/a.mp3","https://podnews.net:8443/a.vtt"] {
            item.vtt=address
            #expect(throws: (any Error).self) {try RSSPodcast.authorizedURL(item,feed:feed)}
        }
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_RSS_TEST"] != nil))
    func live() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["SPARK_RSS_TEST"])
        try #require(root.wholeMatch(of:/\/private\/tmp\/sparkRSS\.[a-zA-Z0-9_-]+\/library/) != nil)
        try #require(URL(fileURLWithPath:root).resolvingSymlinksInPath().path == root)
        let loc=try LibraryLocation(URL(fileURLWithPath:root))
        let library=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let workspace=Workspace(local:library,defaults:nil)
        let jobs=try #require(workspace.jobs)
        jobs.subscriptions=[feed]
        jobs.episodeProvider = .local
        jobs.summaryModel="qwen3.8:27b-mlx"
        jobs.checkSubscriptions([feed],workspace:workspace)
        await jobs.task?.value
        let rows=try #require(jobs.results[feed.id])
        let selection=Set(rows.prefix(3).filter(\.selectable).map{$0.choice(feed)})
        try #require(selection.count==3)
        for row in rows.prefix(3) {
            let address=try #require(row.vtt)
            try #require(address.hasPrefix("https://cdn.podnews.net/audio/"))
            print("VTT",address)
        }
        let plan=SubscriptionPlan(feeds:jobs.subscriptions,rows:jobs.results,selected:selection,scope:[],mode:.subtitles,target:jobs.episodeTarget)
        print("RSS",rows.count,plan.preview)
        jobs.collect(selection,mode:.subtitles,workspace:workspace,plan:plan)
        await jobs.task?.value
        print(jobs.importSummary)
        let saved=(jobs.results[feed.id] ?? []).filter{$0.status == .stored && selection.contains($0.choice(feed))}
        try #require(saved.count==3)
        let reopened=try await LocalLibrary.load(LocalLibrary.scan(loc))
        for row in saved {
            let article=try #require(reopened.records[row.path]?.article)
            let text=try #require(article.originals[row.path])
            #expect(text.contains("## 整理稿") && text.contains("tldr: "))
            let field=try #require(text.split(separator:"\n").first{$0.hasPrefix("spark_transcript: ")})
            let link=try #require(field.split(separator:"\"").dropFirst().first)
            try #require(TranscriptEvidence.permitted(String(link)))
            let file=loc.folder.appendingPathComponent(row.path)
            let bytes=try Data(contentsOf:file.deletingLastPathComponent().appendingPathComponent(String(link)))
            let original=try await LocalTasks.fetch(URL(string:try #require(row.vtt))!)
            #expect(bytes==original)
            print("REOPEN",file.path,bytes.count)
        }
        let refresh=try await FeedSource.entries(feed,library:reopened)
        let again=try FeedResult.discover(refresh,feed:feed,library:reopened,previous:[],index:EpisodeIndex(reopened))
        let known=again.filter{selection.contains($0.choice(feed)) && $0.status == .known}
        #expect(known.count==3)
        print("KNOWN",known.count)
    }
}
