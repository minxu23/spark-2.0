import Foundation

/// Manual collection only. Never follow an enclosure or use cloud fallback.
struct RSSPodcast:Sendable {
    let attachment:EpisodeTranscript
    let fields:String
    let body:String

    static func authorizedURL(_ entry:FeedParser.Entry,feed:Subscription)throws -> URL {
        guard feed.kind=="播客", !feed.isYouTube, let address=entry.vtt,
              let url=URL(string:address,relativeTo:feed.url)?.absoluteURL,
              LocalTasks.valid(url), let host=url.host?.lowercased(),
              url.port == nil || url.port == 443,
              host == feed.url.host?.lowercased() || feed.mediaHosts.contains(host),
              url.pathExtension.lowercased()=="vtt", url.fragment == nil else {
            throw LibraryWriter.Failure("请检查 VTT 地址及订阅授权的媒体域名。")
        }
        // A relative enclosure or a different query can still point to the same media.
        if !entry.enclosure.isEmpty,
           let media = URL(string:entry.enclosure,relativeTo:feed.url)?.absoluteURL,
           host == media.host?.lowercased(),
           (media.path as NSString).standardizingPath == (url.path as NSString).standardizingPath {
            throw LibraryWriter.Failure("字幕与媒体地址相同，请检查订阅。")
        }
        return url
    }

    static func prepare(_ entry:FeedParser.Entry,feed:Subscription,model:String) async throws -> RSSPodcast {
        try Task.checkCancellation()
        let data=try await LocalTasks.fetch(authorizedURL(entry,feed:feed))
        guard let timeline=OfflineCapture.parseCaptionData(data,format:"vtt"),let original=timeline.original else {
            throw LibraryWriter.Failure("未读到有效的 VTT 字幕。")
        }
        let attachment=try EpisodeTranscript(original)
        let notes=EpisodeNotes(timeline.text)
        guard let summary=try await notes.localSummary(model:model) else {
            throw LibraryWriter.Failure("请先选择本机模型。")
        }
        let digest=LibraryWriter.hash(notes.paragraphs.joined(separator:"\n\n"))
        let brief=String(decoding:try JSONEncoder().encode(summary),as:UTF8.self)
        var fields="spark_subtitles: true\nspark_text_source: rss\nspark_transcript: \"\(attachment.link)\"\n"
        fields+="spark_transcript_sha256: \(digest)\ntldr: \(brief)\n"+timeline.metadata(notes.paragraphs)
        return RSSPodcast(attachment:attachment,fields:fields,body:notes.rendered(summary:summary))
    }
}

extension RSSPodcast {
    static func linkOriginal(_ row:FeedResult,entry:FeedParser.Entry,feed:Subscription,
                             library:LocalLibrary) throws -> String {
        _ = try authorizedURL(entry,feed:feed)
        let original = try LibraryWriter.latest(library.location,path:row.path)
        let keys = Set(feed.subscriptionKeys(entry.identity).map{"spark_subscription_key: "+$0})
        guard library.records[row.path]?.article.originals[row.path] == original,
              Subscription.ownsArchive(original,keys:keys,video:nil),
              FeedResult.rssLinkOnly(original),
              MarkdownIdentity(original).id == row.episodeSparkID else { throw LibraryIssue.changed }
        return original
    }

    func supplement(_ original:String,path:String,library:LocalLibrary) throws {
        guard let end=original.range(of:"\n---\n"), FeedResult.rssLinkOnly(original) else {throw LibraryIssue.changed}
        let header=original[..<end.lowerBound].split(separator:"\n",omittingEmptySubsequences:false)
            .filter{$0 != "spark_rss_link: true"}.joined(separator:"\n")
        let text=header+"\n"+fields+"---\n"+original[end.upperBound...]+"\n\n"+body+"\n"
        try Task.checkCancellation()
        try LibraryWriter.write(library.location,path:path,text:text,expected:original) {
            try attachment.store(beside:path,in:library)
        }
    }
}
