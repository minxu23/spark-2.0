import enum SparkMobile.ForeignJSON
import enum SparkMobile.YouTubeList
import Foundation

extension Subscription {
    var readsInformationRSS: Bool {
        kind == "信息" && ["rss", "substack"].contains(format ?? "rss")
    }
}

enum FeedSource {
    struct IncompleteArticles: Error {
        let entries:[FeedParser.Entry]
        let failures:Int
        var message:String {"有 \(failures) 篇网页正文读取失败，可重新刷新。"}
    }

    static func legacy(_ data:Data,location:LibraryLocation,explicit:Bool=false) throws -> [Subscription] {
        guard data.count<=8_000_000,let list=try ForeignJSON.object(data) as? [[String:Any]] else {
            throw LibraryWriter.Failure("请选择旧版 subscriptions.json 清单。")
        }
        guard let root=pathComponents(location.folder.path) else {throw LibraryIssue.unavailable}
        let formatter=DateFormatter()
        formatter.locale=Locale(identifier:"en_US_POSIX")
        formatter.dateFormat="yyyy-MM-dd'T'HH:mm:ss"
        var rows=[Subscription]()
        for x in list {
            guard let name=x["name"] as? String,!name.isEmpty,
                  let raw=x["url"] as? String,var components=URLComponents(string:raw),
                  let kind=x["kind"] as? String, ["track","podcast","conference"].contains(kind) else {continue}
            let output=(x["output_dir"] as? String).flatMap(pathComponents)
            let meetingBase = output.flatMap { nestedMeetingBase(output:$0,root:root) }
            if !explicit {
                guard let output,output.starts(with:root) else {continue}
                var relative=output.dropFirst(root.count)
                if relative.first=="Spark" {relative=relative.dropFirst()}
                if relative.count>1 {
                    guard meetingBase != nil,kind != "track" else {continue}
                } else if let category=relative.first,!["会议","播客","信息","信息跟进"].contains(category) {
                    continue
                }
            }
            if components.scheme=="http" {components.scheme="https"}
            guard let url=components.url,LocalTasks.valid(url),!SourceReach.isUnreadable(url) else {continue}
            let format=x["source_type"] as? String ?? "rss"
            let checked=x["last_checked_at"] as? String ?? ""
            let folder=legacyFolder(x,output:output,root:root,meetingBase:meetingBase)
            let folderCategory=folder?.components(separatedBy:"/").first
            let container=folderCategory.flatMap{["会议","播客"].contains($0) ? $0:nil} ?? output?.last
            let category=kind=="track" ? "信息":(kind=="conference" || container=="会议" || meetingBase != nil ? "会议":"播客")
            rows.append(Subscription(id:(x["id"] as? String).flatMap(legacyID) ?? UUID(),
                title:name,kind:category,url:url,
                format:format,legacyGroup:x["category"] as? String,ignored:x["ignored_ids"] as? [String] ?? [],
                lastChecked:ISO8601DateFormatter().date(from:checked) ?? formatter.date(from:checked),
                imported:true,
                boundary:(x["backlog_cutoff"] as? String).flatMap { FeedParser.Entry.day($0) }.map {
                    FeedBoundary(day:$0,skipped:Set(x["backlog_skip"] as? [String] ?? []))
                },archiveName:folder?.split(separator:"/").last.map(String.init),
                skipShorts:x["skip_shorts"] as? Bool,legacyFolder:folder))
        }
        return rows
    }

    private static func legacyID(_ raw:String)->UUID? {
        if let id=UUID(uuidString:raw) {return id}
        guard raw.wholeMatch(of:/[0-9A-Fa-f]{32}/) != nil else {return nil}
        let bytes=Array(raw)
        return UUID(uuidString:[0..<8,8..<12,12..<16,16..<20,20..<32].map{String(bytes[$0])}.joined(separator:"-"))
    }

    private static func pathComponents(_ raw:String)->[String]? {
        let parts=raw.split(separator:"/").map(String.init)
        guard raw.hasPrefix("/"),!raw.contains("\0"),
              !parts.contains(where:{$0=="." || $0==".."}) else {return nil}
        if let first=parts.first,["tmp","var","etc"].contains(first) {return ["/","private"]+parts}
        return ["/"]+parts
    }

    private static func nestedMeetingBase(output:[String],root:[String])->[String]? {
        guard output.starts(with:root) else {return nil}
        let base=output.dropFirst(root.count).first=="Spark" ? root+["Spark"]:root
        let relative=Array(output.dropFirst(base.count))
        guard relative.first=="会议",relative.count>1,Subscription.validArchiveHierarchy(relative) else {return nil}
        return base
    }

    private static func legacyFolder(_ row:[String:Any],output:[String]?,root:[String],meetingBase:[String]?)->String? {
        guard let output,let folder=(row["folder"] as? String).flatMap(pathComponents) else {return nil}
        if let meetingBase {
            guard folder.starts(with:output) else {return nil}
            let relative=Array(folder.dropFirst(meetingBase.count))
            return Subscription.validArchiveHierarchy(relative) ? relative.joined(separator:"/"):nil
        }
        let categories=["会议","播客","信息","信息跟进"]
        var base=output
        if let category=output.last,categories.contains(category),output != root {
            // Spark 1.0 can resolve an existing show in a sibling category.
            base.removeLast()
            guard folder.count>base.count,categories.contains(folder[base.count]) else {return nil}
        }
        guard folder.starts(with:base) else {return nil}
        var relative=Array(folder.dropFirst(base.count))
        if relative.first=="Spark",output.last != "Spark" {relative.removeFirst()}
        guard Subscription.validArchiveHierarchy(relative) else {return nil}
        return relative.joined(separator:"/")
    }

    static func youtubeFeed(_ url:URL,html:String="") throws -> URL {
        guard LocalTasks.valid(url),["youtube.com","www.youtube.com","m.youtube.com"].contains(url.host) else {throw URLError(.badURL)}
        let list=URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="list"})?.value
        var c=URLComponents(string:"https://www.youtube.com/feeds/videos.xml")!
        if let list, list.wholeMatch(of:/[A-Za-z0-9_-]{5,120}/) != nil {
            c.queryItems=[URLQueryItem(name:"playlist_id",value:list)]
        } else {
            let id=url.path.firstMatch(of:/^\/channel\/(UC[\w-]{22})/)?.1 ?? html.firstMatch(of:/channel_id=(UC[\w-]{22})/)?.1 ?? html.firstMatch(of:/["]externalId["]\s*:\s*["](UC[\w-]{22})["]/)?.1
            guard let id else {throw LibraryWriter.Failure("未识别频道，请检查频道或播放列表地址。")}
            c.queryItems=[URLQueryItem(name:"channel_id",value:String(id))]
        }
        guard let result=c.url else {throw URLError(.badURL)}
        return result
    }

    static func links(_ body:String,source:URL) -> [URL] {
        let base=source.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        let prefix = base.isEmpty ? "/" : "/"+base+"/"
        var seen=Set<URL>()
        return body.matches(of:/(!?)\[[^\]\n]*\]\(<(https:\/\/[^>\n]+)>\)/).compactMap { m -> URL? in
            guard m.1.isEmpty,var c=URLComponents(string:String(m.2)),c.host==source.host,c.port==source.port,
                  c.path.hasPrefix(prefix),c.path.count>prefix.count else{return nil}
            c.fragment=nil
            guard let url=c.url,LocalTasks.valid(url),seen.insert(url).inserted else {return nil}
            return url
        }
    }

    @MainActor static func articles(_ feed:Subscription,library:LocalLibrary,
        capture:(URL,Bool) async throws -> WebCapture.Page) async throws -> [FeedParser.Entry] {
        let page=try await capture(feed.url,false)
        let urls=links(page.markdown,source:page.url)
        guard !urls.isEmpty else {throw LibraryWriter.Failure("未发现文章链接，请检查栏目地址。")}
        let known=Set(library.articles.filter{$0.source==feed.title}.compactMap {
            EpisodeIndex.address($0.meta.episodeURL?.absoluteString ?? "")
        })
        var entries=[FeedParser.Entry]()
        var failures=0
        for link in urls.prefix(12) {
            try Task.checkCancellation()
            if let address=EpisodeIndex.address(link.absoluteString),known.contains(address) {continue}
            do {
                let article=try await capture(link,true)
                guard !article.title.isEmpty,!article.markdown.isEmpty else {
                    throw LibraryWriter.Failure("未提取到可读正文。")
                }
                entries.append(.init(title:article.title,link:link.absoluteString,body:article.markdown,key:link.absoluteString))
                if entries.count==FeedBoundary.limit {break}
            } catch {
                try Task.checkCancellation()
                if error is CancellationError {throw error}
                failures+=1
            }
        }
        try Task.checkCancellation()
        if failures>0 {throw IncompleteArticles(entries:entries,failures:failures)}
        return entries
    }

    static func entries(_ feed:Subscription,library:LocalLibrary) async throws -> [FeedParser.Entry] {
        var url=feed.url
        switch feed.format {
        case "youtube":
            if url.path=="/feeds/videos.xml" && ["youtube.com","www.youtube.com"].contains(url.host) {break}
            if let direct=try? youtubeFeed(url){url=direct}
            else {
                guard ["www.youtube.com","youtube.com","m.youtube.com"].contains(url.host) else {throw URLError(.badURL)}
                let html=try await LocalTasks.fetch(url)
                url=try youtubeFeed(url,html:String(decoding:html,as:UTF8.self))
            }
        case "article":
            return try await articles(feed,library:library) { link,requiresBody in
                try await WebCapture().capture(link,requiresBody:requiresBody)
            }
        case "substack":
            url=url.deletingLastPathComponent().appendingPathComponent("feed")
        case nil,"rss","atom":break
        default:throw LibraryWriter.Failure("请改用 RSS 或 Atom 地址。")
        }
        // A playlist is read to its end, because its feed names the first fifteen only.
        if feed.isYouTube,let list=query(url,"playlist_id"),!list.hasPrefix("UU") {
            return try await listing(url,list:list,grows:true)
        }
        let bytes=try await LocalTasks.fetch(url)
        return try FeedParser().parse(bytes,source:url,informationRSS:feed.readsInformationRSS)
    }

    /// Also what is older than the feed of a channel reaches.
    static func everything(_ feed:Subscription,library:LocalLibrary) async throws -> [FeedParser.Entry] {
        var url=feed.url
        if url.path != "/feeds/videos.xml" {
            if let direct=try? youtubeFeed(url) {url=direct}
            else {url=try youtubeFeed(url,html:String(decoding:try await LocalTasks.fetch(url),as:UTF8.self))}
        }
        if let list=query(url,"playlist_id") {return try await listing(url,list:list,grows:!list.hasPrefix("UU"))}
        guard let channel=query(url,"channel_id") else {return try await entries(feed,library:library)}
        // The uploads of a channel are a list of their own, and so are its longer videos.
        let list=(feed.kind=="播客" && feed.skipShorts==true ? "UULF":"UU")+channel.dropFirst(2)
        return try await listing(url,list:list,grows:false,required:true)
    }

    private static func query(_ url:URL,_ name:String)->String? {
        URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first{$0.name==name}?.value
    }

    /// The feed, and after it what only the page of the list names. Unless the list is `required`, the feed alone
    /// still counts when the page cannot be read.
    static func listing(_ url:URL,list:String,grows:Bool,required:Bool=false,
                        fetch:@Sendable (URL) async throws -> Data = {try await LocalTasks.fetch($0)},
                        videos:@Sendable (String) async throws -> (videos:[YouTubeList.Video],isCut:Bool) = youtubeList) async throws -> [FeedParser.Entry] {
        var entries=[FeedParser.Entry](),feedFailure:(any Error)?
        do {entries=try FeedParser().parse(try await fetch(url),source:url)}
        catch {
            try Task.checkCancellation()
            feedFailure=error
        }
        do {
            let listed=try await videos(list)
            let named=Set(entries.compactMap(\.videoID))
            for video in listed.videos where !named.contains(video.id) {
                var entry=FeedParser.Entry(title:video.title,link:"https://www.youtube.com/watch?v="+video.id,key:"yt:video:"+video.id)
                entry.listedOnly=true
                entry.grows=grows
                entries.append(entry)
            }
            if !listed.isCut {for i in entries.indices {entries[i].wholeRead=true}}
        } catch {
            try Task.checkCancellation()
            // A limit set by YouTube stops the other lists too.
            if required || feedFailure != nil || (error as? LibraryWriter.Failure)?.pauseYouTube == true {throw error}
        }
        return entries
    }

    /// The pages of one list take one turn at the gate, as one run of yt-dlp does.
    @Sendable static func youtubeList(_ list:String) async throws -> (videos:[YouTubeList.Video],isCut:Bool) {
        try await YouTubeGate.shared.perform {
            try await YouTubeList.videos(of:list) { request in
                let config=URLSessionConfiguration.ephemeral
                config.timeoutIntervalForResource=50
                config.httpShouldSetCookies=false
                config.urlCredentialStorage=nil
                let session=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
                defer {session.invalidateAndCancel()}
                let (stream,response)=try await session.bytes(for:request)
                let status=(response as? HTTPURLResponse)?.statusCode ?? 0
                if [401,403,429].contains(status) {throw YouTubeCaptions.failure("检查频道","HTTP Error \(status)")}
                guard status==200 else {throw URLError(.badServerResponse)}
                var data=Data()
                for try await byte in stream {
                    guard data.count<8_000_000 else {throw URLError(.dataLengthExceedsMaximum)}
                    data.append(byte)
                }
                return data
            }
        }
    }
}
