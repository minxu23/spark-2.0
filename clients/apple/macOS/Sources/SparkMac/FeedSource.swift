import Foundation

enum FeedSource {
    static func legacy(_ data:Data,location:LibraryLocation,explicit:Bool=false) throws -> [Subscription] {
        guard data.count<=8_000_000,let list=try JSONSerialization.jsonObject(with:data) as? [[String:Any]] else {
            throw LibraryWriter.Failure("请选择旧版 subscriptions.json 清单。")
        }
        let root=location.folder.resolvingSymlinksInPath().standardizedFileURL.path
        let formatter=DateFormatter()
        formatter.locale=Locale(identifier:"en_US_POSIX")
        formatter.dateFormat="yyyy-MM-dd'T'HH:mm:ss"
        var rows=[Subscription]()
        for x in list {
            guard let name=x["name"] as? String,!name.isEmpty,
                  let raw=x["url"] as? String,var components=URLComponents(string:raw),
                  let kind=x["kind"] as? String, ["track","podcast"].contains(kind) else {continue}
            if !explicit {
                guard let output=x["output_dir"] as? String,output.hasPrefix("/") else {continue}
                let dir=URL(fileURLWithPath:output, isDirectory:true).resolvingSymlinksInPath().standardizedFileURL.path
                guard dir==root || dir==root+"/Spark" else {continue}
            }
            if components.scheme=="http" {components.scheme="https"}
            guard let url=components.url,LocalTasks.valid(url) else {continue}
            let format=x["source_type"] as? String ?? "rss"
            let checked=x["last_checked_at"] as? String ?? ""
            rows.append(Subscription(title:name,kind:kind=="track" ? "信息":"播客",url:url,
                format:format,legacyGroup:x["category"] as? String,ignored:x["ignored_ids"] as? [String],
                lastChecked:ISO8601DateFormatter().date(from:checked) ?? formatter.date(from:checked),
                imported:true))
        }
        return rows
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
        return body.matches(of:/\]\(<(https:\/\/[^>\n]+)>\)/).compactMap { m -> URL? in
            guard var c=URLComponents(string:String(m.1)),c.host==source.host,c.port==source.port,
                  c.path.hasPrefix(prefix),c.path.count>prefix.count else{return nil}
            c.fragment=nil
            guard let url=c.url,LocalTasks.valid(url),seen.insert(url).inserted else {return nil}
            return url
        }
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
            let page=try await WebCapture().capture(url)
            let urls=links(page.markdown,source:page.url)
            guard !urls.isEmpty else {throw LibraryWriter.Failure("未发现文章链接，请检查栏目地址。")}
            let known=Set(library.articles.filter{$0.source == feed.title}.compactMap{$0.meta.episodeURL})
            var entries=[FeedParser.Entry]()
            for link in urls.prefix(12) where !known.contains(link) {
                try Task.checkCancellation()
                let article=try await WebCapture().capture(link)
                guard !article.title.isEmpty else {continue}
                entries.append(.init(title:article.title,link:link.absoluteString,body:article.markdown,key:link.absoluteString))
                if entries.count==3 {break}
            }
            return entries
        case "substack":
            url=url.deletingLastPathComponent().appendingPathComponent("feed")
        case nil,"rss","atom":break
        default:throw LibraryWriter.Failure("请改用 RSS 或 Atom 地址。")
        }
        let bytes=try await LocalTasks.fetch(url)
        return try FeedParser().parse(bytes)
    }
}
