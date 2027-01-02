import SparkIngestion
import Foundation

extension Subscription {
    var isYouTube:Bool {
        format=="youtube" || (["youtube.com","www.youtube.com","m.youtube.com"].contains(url.host) && url.path=="/feeds/videos.xml")
    }
}

struct EpisodeIndex:Sendable {
    var fingerprints=Set<String>()
    var paths=Set<String>()
    var videos=[String:String]()
    var videoDates=[String:String]()
    var identityPaths=[String:String]()
    var legacy=Set<String>()
    var legacyLinks=Set<String>()
    var links=Set<String>()
    private var linked=[String:[LinkedItem]]()

    private struct LinkedItem:Sendable {
        let key:String
        let fingerprint:String
        let published:String
    }

    static func video(_ value:String)->String? {
        var raw=value
        if value.hasPrefix("yt:video:") {raw=String(value.dropFirst(9))}
        else if let c=URLComponents(string:value),let host=c.host?.lowercased() {
            let parts=c.path.split(separator:"/")
            if host=="youtu.be" {raw=parts.first.map(String.init) ?? ""}
            else if ["www.youtube.com","youtube.com","m.youtube.com","music.youtube.com"].contains(host) {
                if c.path=="/watch" {raw=c.queryItems?.first{$0.name=="v"}?.value ?? ""}
                else if parts.count==2 && ["shorts","live","embed"].contains(parts[0]) {raw=String(parts[1])}
            }
        }
        return raw.wholeMatch(of:/[A-Za-z0-9_-]{11}/) == nil ? nil:raw
    }

    static func address(_ raw:String)->String? {
        guard var c=URLComponents(string:raw),let host=c.host?.lowercased(),["http","https"].contains(c.scheme) else {return nil}
        c.host=host
        c.fragment=nil
        if c.path.count>1 && c.path.hasSuffix("/") {c.path.removeLast()}
        if let items=c.queryItems {
            let kept=items.filter{!$0.name.lowercased().hasPrefix("utm_") && !["fbclid","gclid"].contains($0.name)}
            c.queryItems=kept.isEmpty ? nil:kept
        }
        return c.string
    }

    init(_ library:LocalLibrary) {
        var originalVideos=[String:String]()
        for item in library.articles {
            if !item.meta.fingerprint.isEmpty { fingerprints.insert(item.meta.fingerprint) }
            paths.formUnion(item.documents.map(\.path))
            guard let path=item.documents.first?.path else {continue}
            if item.meta.feedID.count==64 {identityPaths[item.meta.feedID]=path}
            if let key=item.legacyEntry {
                legacy.insert(item.source+"\n"+key)
                if let address=Self.address(item.meta.feedSource) {legacy.insert(address+"\n"+key)}
                if let id=Self.video(key) {originalVideos[id]=path}
            }
            if !item.meta.feedID.isEmpty {
                legacy.insert(item.source+"\n"+item.meta.feedID)
                if let address=Self.address(item.meta.feedSource) {legacy.insert(address+"\n"+item.meta.feedID)}
            }
            for url in [item.meta.episodeURL?.absoluteString,item.meta.feedID].compactMap({$0}) where !url.isEmpty {
                if let id=Self.video(url) {
                    videos[id]=path
                    if item.legacyEntry != nil || !item.meta.audio.isEmpty {originalVideos[id]=path}
                }
                if let link=Self.address(url) {
                    let scope=item.kind+"\n"+link
                    links.insert(scope)
                    if url==item.meta.episodeURL?.absoluteString {
                        linked[scope,default:[]].append(LinkedItem(key:item.legacyEntry ?? item.meta.feedID,
                            fingerprint:item.meta.fingerprint,
                            published:FeedParser.Entry.day((path as NSString).lastPathComponent) ?? item.meta.published?.ISO8601Format() ?? ""))
                    }
                    if item.meta.fingerprint.isEmpty && item.meta.feedID.isEmpty && item.legacyEntry==nil {
                        legacyLinks.insert(item.kind+"\n"+link)
                    }
                }
            }
            if let date=FeedParser.Entry.day((path as NSString).lastPathComponent) ?? item.meta.published?.ISO8601Format() {
                for value in [item.legacyEntry,item.meta.episodeURL?.absoluteString,item.meta.feedID].compactMap({$0}) {
                    if let id=Self.video(value) {videoDates[id]=date}
                }
            }
        }
        videos.merge(originalVideos){_,original in original}
    }

    func known(_ entry:FeedParser.Entry,feed:Subscription)->Bool {
        if let id=feed.isYouTube ? entry.videoID:Self.video(entry.link),videos[id] != nil {return true}
        if feed.subscriptionKeys(entry.identity).contains(where:{identityPaths[$0] != nil}) {return true}
        let names=[feed.title,feed.archiveName,feed.legacyFolder?.split(separator:"/").last.map(String.init)].compactMap{$0}
        let scopes=names+feed.archiveSources.compactMap{Self.address($0.absoluteString)}
        if entry.ids(for:feed).contains(where:{ id in scopes.contains{legacy.contains($0+"\n"+id)}}) {return true}
        if feed.kind=="信息",let url=Self.address(entry.link),legacyLinks.contains(feed.kind+"\n"+url) {return true}
        if let fingerprint=entry.fingerprint(feed) {return fingerprints.contains(fingerprint)}
        return [entry.link,entry.key].contains { Self.address($0).map{ links.contains(feed.kind+"\n"+$0) } == true }
    }

    func savedPath(_ entry:FeedParser.Entry,feed:Subscription,library:LocalLibrary)->String? {
        if let path=feed.subscriptionKeys(entry.identity).lazy.compactMap({identityPaths[$0]}).first {return path}
        return feed.flatArchivePaths(library,identity:entry.identity).first(where:paths.contains)
    }

    func moved(_ entries:[FeedParser.Entry],feed:Subscription)->Set<String> {
        guard !feed.isYouTube else {return []}
        let groups=Dictionary(grouping:entries){Self.address($0.link) ?? ""}
        // An old GUID still present in the list belongs to a different item, even with a shared URL.
        let incoming=entries.reduce(into:Set<String>()) { ids,entry in
            ids.formUnion(entry.ids(for:feed))
            ids.formUnion(feed.subscriptionKeys(entry.identity))
            if let fp=entry.fingerprint(feed) {ids.insert(fp)}
        }
        return Set(groups.compactMap { link,group in
            guard !link.isEmpty,group.count==1,let entry=group.first,
                  let items=linked[feed.kind+"\n"+link],items.count==1,let old=items.first,
                  !incoming.contains(old.key),!incoming.contains(old.fingerprint),
                  entry.compatibleDate(with:old.published) else {return nil}
            return entry.identity
        })
    }

    func hasHistory(_ feed:Subscription,library:LocalLibrary)->Bool {
        let names=Set([feed.title,feed.archiveName].compactMap{$0})
        return library.articles.contains{$0.kind==feed.kind && names.contains($0.source)}
    }
}

struct FeedResult:Equatable,Codable,Sendable,Identifiable {
    let title:String
    let published:String
    var path:String
    var fingerprint:String?
    var subscriptionKey:String?
    var link:String?
    var video:String?
    var status:Status
    var older:Bool?
    var short:Bool?
    var duration:String?
    var awaitingTranscription:Bool?
    var ignored:Bool?
    var aliases:[String]?
    var ignoreID:String?
    var uncertain:Bool?
    /// The list of its source was once read to its end.
    var listed:Bool?
    /// Known from the page of that list only.
    var extra:Bool?
    var waiting:Bool { error == nil && ignored != true && uncertain != true && status == .pending && older != true && awaitingTranscription != true }
    var needsSummary:Bool?
    var vtt:String?
    var needsCaptions:Bool?
    var episodeSparkID:String?
    var error:String?
    enum Status:String,Codable {case pending,link,stored,known}
    var id:String {video ?? subscriptionKey ?? path}
    var url:URL? {
        guard let video,EpisodeIndex.video(video)==video else {return nil}
        return URL(string:"https://www.youtube.com/watch?v="+video)
    }
    var selectable:Bool {awaitingTranscription != true && (status == .pending || (status == .link && (video != nil || vtt != nil)))}
    init(_ entry:FeedParser.Entry,path:String,video:String?=nil,status:Status) {
        title=String(entry.title.prefix(500))
        published=String(entry.published.prefix(64))
        self.path=path
        self.video=video
        vtt=entry.vtt
        self.status=status
        if video != nil,entry.isShortVideo {short=true}
        if entry.seconds != nil,!entry.duration.isEmpty {duration=entry.duration}
    }
}

extension Array where Element == FeedResult {
    var pendingIDs:Set<String> {Set(filter{$0.waiting}.map(\.id))}
    var savedCount:Int {filter{$0.status != .pending}.count}
}

struct VideoRefresh {
    let rows:[FeedResult]
    let added:Int
    let existing:Int
    var summary:String {
        let pending=rows.pendingIDs.count
        return "新发现\(added) · 待选\(pending) · 已收录\(existing)"
    }
    init(feed:Subscription,entries:[FeedParser.Entry],previous:[FeedResult],library:LocalLibrary,index:EpisodeIndex)throws {
        let history=SubscriptionHistory(feed,library:library)
        let ignored=Set(feed.ignored ?? [])
        let ignoredVideos=Set(ignored.compactMap(EpisodeIndex.video))
        let earlier=Dictionary(previous.compactMap { row in row.video.map{($0,row)} },uniquingKeysWith:{first,_ in first})
        let retry=Set(previous.filter{$0.error != nil}.map(\.id))
        var seen=Set<String>(), results=[FeedResult]()
        var pendingPaths=Set<String>()
        var count=0,known=0
        let old=previous.filter { $0.selectable || $0.needsSummary == true || entries.isEmpty }.compactMap { row -> FeedParser.Entry? in
            guard let url=row.url,let id=row.video else {return nil}
            var entry=FeedParser.Entry(title:row.title,link:url.absoluteString,key:"yt:video:"+id,published:row.published,
                duration:row.duration ?? "",shortHint:row.short)
            entry.listedOnly=row.extra==true
            return entry
        }
        func eligible(_ entry:FeedParser.Entry)->Bool {
            guard let id=entry.videoID,seen.insert(id).inserted else {return false}
            return !feed.leavesShorts || !entry.isShortVideo
        }
        // The page of a list tells less than was known of an item before.
        let incoming=entries.map { entry -> FeedParser.Entry in
            guard entry.listedOnly,let row=entry.videoID.flatMap({earlier[$0]}) else {return entry}
            var known=entry
            known.published=row.published
            known.duration=row.duration ?? ""
            known.shortHint=row.short
            return known
        }.filter(eligible)
        let retained=old.filter(eligible)
        if !entries.isEmpty && entries.allSatisfy({$0.videoID==nil}) {
            throw LibraryWriter.Failure("未识别到视频编号，请检查频道地址。")
        }
        let matched=history.matching(incoming+retained,feed:feed)
        let hasAnchor=history.records.values.contains(where:{$0.ok})
        let historicalDay=history.records.values.filter{$0.ok && $0.usableDate}
            .compactMap{FeedParser.Entry.day($0.entry.published)}.max().map { PodcastBacklog.earliestDay(for:$0) }
        func archivedPath(_ entry:FeedParser.Entry)->String? {
            entry.videoID.flatMap{index.videos[$0]} ?? index.savedPath(entry,feed:feed,library:library)
        }
        let listed=feed.kind=="播客" ? Self.collapseReuploads(incoming) { entry in
            let row=matched[entry.identity]
            if row?.ok==true || archivedPath(entry) != nil {return 0}
            if entry.videoID.map(ignoredVideos.contains)==true || !ignored.isDisjoint(with:entry.ids(for:feed))
                || row.map({ignored.contains($0.id)})==true {return 1}
            if row != nil || !history.queued.isDisjoint(with:entry.ids(for:feed)) ||
                entry.videoID.flatMap({earlier[$0]?.error}) != nil {return 2}
            return 3
        } : incoming
        let candidates=listed+retained
        let wholeRead=entries.contains{$0.wholeRead}
        let wasListed=previous.contains{$0.listed==true}
        // A playlist grows at its end. What turns up further forward only left the feed, such as a short one that was skipped.
        let lastKnown=listed.lastIndex{$0.videoID.flatMap{earlier[$0]} != nil} ?? -1
        // What only the page of a list names has no date and no place in the order of the feed.
        let cutoff=PodcastBacklog(listed.filter{!$0.listedOnly},
            newestFirst:feed.isYouTubeChannel,processed:{ entry in
                guard !entry.listedOnly else {return nil}
                let record=matched[entry.identity]
                guard record?.ok==true || archivedPath(entry) != nil else {return nil}
                if record?.usableDate==false {return ""}
                return record.flatMap{$0.entry.published.isEmpty ? nil:$0.entry.published}
                    ?? (entry.published.isEmpty ? entry.videoID.flatMap{index.videoDates[$0]} ?? "":entry.published)
            })
        for (position,e) in candidates.enumerated() {
            guard let id=e.videoID else {continue}
            let record=matched[e.identity]
            let aliases=e.ids(for:feed).union([record?.id].compactMap{$0})
            let excluded=ignoredVideos.contains(id) || !ignored.isDisjoint(with:aliases)
            let indexed=archivedPath(e) ?? earlier[id].flatMap{ row in
                guard let article=library.records[row.path]?.article,
                      EpisodeIndex.video(article.meta.episodeURL?.absoluteString ?? "")==id else {return nil}
                return row.path
            }
            let placement=indexed==nil ? feed.archivePlacement(library,title:e.title,published:e.published,
                identity:e.identity,reserving:pendingPaths):nil
            let saved=indexed ?? placement.flatMap{$0.existing ? $0.path:nil}
            let original=saved.flatMap{library.records[$0]?.article.originals[$0]}
            let managed=saved.map{EpisodeWriter.generated(library,path:$0,entry:e,feed:feed)} ?? false
            let beforeHistory=historicalDay.flatMap{anchor in FeedParser.Entry.day(e.published).map{$0<anchor}}
            // Of those, only what a playlist gained since it was last read to its end is new.
            let older = record==nil && history.queued.isDisjoint(with:e.ids(for:feed)) && !retry.contains(id)
                && (e.listedOnly ? earlier[id].map{$0.older==true} ?? !(e.grows && wasListed && position>lastKnown)
                    : beforeHistory==true || (cutoff?.isOlder(e,position:position) ?? beforeHistory ?? true))
            var needsCaptions=false
            var state=FeedResult.Status.pending
            if saved != nil || record?.ok==true {
                known+=1
                state = .known
                if record?.ok != true,managed,let original,EpisodeWriter.isLinkPlaceholder(original,video:id) {
                    state = .link
                    needsCaptions=original.contains("\nvideo_file:")
                }
            } else if record?.noContent==true {continue}
            else if !excluded && !older && record==nil && history.queued.isDisjoint(with:aliases) && earlier[id]==nil {count+=1}
            guard let path=saved ?? placement?.path else {continue}
            if state == .pending {pendingPaths.insert(path)}
            var row=FeedResult(e,path:path,video:id,status:state)
            row.aliases=aliases.sorted()
            if excluded && state == .pending && record?.waiting != true {row.ignored=true}
            if older && !e.listedOnly && cutoff==nil && beforeHistory==nil && hasAnchor {row.uncertain=true}
            if wholeRead || earlier[id]?.listed==true {row.listed=true}
            if e.listedOnly {row.extra=true;row.uncertain=earlier[id]?.uncertain}
            row.episodeSparkID = saved.flatMap { library.records[$0]?.article.sparkID }
            if state == .pending && older {row.older=true}
            if state == .pending && record?.waiting==true {row.awaitingTranscription=true}
            if row.selectable {
                row.error=earlier[id]?.error ?? record?.error ?? (record == nil ? nil:"上次处理未完成")
                if row.error==nil,!history.queued.isDisjoint(with:e.ids(for:feed)) {row.error="任务半路停了，这一期没做完"}
            }
            if needsCaptions {
                row.needsCaptions=true
                row.error = row.error ?? "视频已保存，字幕待重试"
            }
            if row.short != true,record?.ok != true,managed,let original,
               EpisodeWriter.pendingSummary(original) {
                row.needsSummary=true
                if earlier[id]?.needsSummary==true {row.error=earlier[id]?.error}
            }
            results.append(row)
        }
        rows=results.sorted { ($0.published > $1.published) }
        added=count
        existing=known
    }

    private static func collapseReuploads(_ entries:[FeedParser.Entry],rank:(FeedParser.Entry)->Int)->[FeedParser.Entry] {
        var result=[FeedParser.Entry]()
        for entry in entries {
            let title=entry.title.split(whereSeparator:\.isWhitespace).joined(separator:" ").lowercased()
            if !title.isEmpty,let seconds=entry.seconds,seconds>0,let previous=result.last,
               seconds==previous.seconds,
               title==previous.title.split(whereSeparator:\.isWhitespace).joined(separator:" ").lowercased() {
                if rank(entry)<rank(previous) {result[result.count-1]=entry}
            } else {result.append(entry)}
        }
        return result
    }
}

enum EpisodeMode:String,CaseIterable,Sendable {
    case subtitles="字幕与整理稿", fallback="无字幕时转写", video="视频与字幕", link="仅收录链接"
}

enum EpisodeWriter {
    static func generated(_ library:LocalLibrary,path:String,entry:FeedParser.Entry,feed:Subscription)->Bool {
        guard let article=library.records[path]?.article,article.legacyEntry==nil,
              let original=article.originals[path],
              !library.articles.contains(where:{($0.legacyEntry != nil || $0.documents.count > 1) && $0.originals[path] != nil}) else {return false}
        return feed.subscriptionKeys(entry.identity).contains(article.meta.feedID) ||
            feed.flatArchivePaths(library,identity:entry.identity).contains(path) ||
            Subscription.ownsArchive(original,video:entry.videoID)
    }

    static func isLinkPlaceholder(_ original:String,video:String)->Bool {
        guard original.hasPrefix("---\n"),
              let end=original.range(of:"\n---\n",range:original.index(original.startIndex,offsetBy:3)..<original.endIndex) else {return false}
        let metadata=original[..<end.lowerBound]
        guard !metadata.split(separator:"\n").contains(where: { line in
            line.split(separator:":",maxSplits:1).first?.trimmingCharacters(in:.whitespaces) == "spark_transcript"
        }) else {return false}
        let body=original[end.upperBound...].split(separator:"\n").map{String($0).trimmingCharacters(in:.whitespaces)}
            .filter{!$0.isEmpty}
        guard (2...3).contains(body.count),body[0].hasPrefix("# "),
              body[1].hasPrefix("[原文](<"),body[1].hasSuffix(">)"),
              EpisodeIndex.video(String(body[1].dropFirst(6).dropLast(2)))==video else {return false}
        guard body.count==3 else {return true}
        guard let file=metadata.split(separator:"\n").first(where:{$0.hasPrefix("video_file: ")})?.dropFirst(12) else {return false}
        return body[2]=="[播放视频](<"+String(file)+">)"
    }

    @discardableResult static func save(_ row:FeedResult,feed:Subscription,library:LocalLibrary,mode:EpisodeMode,
                     intro:Bool=false,extraFields:String="",localModel:String="",translationRoot:URL?=nil,approvedCloud:ModelConnection?=nil,
                     checkPodcastWrite:@MainActor @Sendable () throws -> Void = {},
                     progress:@escaping @MainActor @Sendable (String)->Void = {_ in},
                     captionFailure:@MainActor @Sendable (any Error)->Void = {_ in},
                     subtitles:(@Sendable (URL) async throws -> String)? = nil,
                     timedSubtitles:@escaping @Sendable (URL) async throws -> CaptionTimeline = OfflineCapture.timedSubtitles,
                     transcribe:(@Sendable (URL) async throws -> String)? = nil,
                     video:@Sendable (URL) async throws -> OfflineCapture.Asset = OfflineCapture.video) async throws -> Bool {
        // `intro` is a file that has nothing of the episode but what the feed said, such as one that a phone brought.
        // The words go into it, below what is there.
        guard let url=row.url,row.selectable || intro,mode != .link || row.status == .pending else {throw LibraryIssue.changed}
        let old = row.status == .link || intro ? try LibraryWriter.latest(library.location,path:row.path):nil
        if row.status == .pending, library.records[row.path] != nil {throw LibraryIssue.changed}
        if intro {
            guard let old,mode == .subtitles,EpisodeContent(old) == .intro,let id=row.video,
                  library.records[row.path]?.article.documents.count == 1,
                  library.records[row.path].map({ArrivingEpisode.video(of:$0.article).contains(id)}) == true else {throw LibraryIssue.changed}
        } else if let old {
            let entry=FeedParser.Entry(title:row.title,link:url.absoluteString,key:"yt:video:"+(row.video ?? ""),published:row.published)
            guard let id=row.video,generated(library,path:row.path,entry:entry,feed:feed),
                  row.episodeSparkID.map({MarkdownIdentity(old).id == $0}) ?? true,
                  let scanned=library.records[row.path]?.article.originals[row.path], scanned.utf8.elementsEqual(old.utf8),
                  isLinkPlaceholder(old,video:id) else {throw LibraryIssue.changed}
        }
        let short=feed.kind=="播客" && row.short==true
        let downloadVideo=mode == .video && old?.contains("\nvideo_file:") != true
        var originalText=""
        var usedASR=false
        let source = EpisodeCaptionSource()
        if mode != .link {
            do {
                let cache = mode == .fallback && transcribe == nil
                    ? EpisodeASRCache(location:library.location,url:url) : nil
                let result=try await EpisodeService.acquire(url,allowAudio:mode == .fallback,
                    cachedASR:cache?.read(),
                    subtitles:{ link in
                        if let subtitles { return try await subtitles(link) }
                        return try await source.download(link,using:timedSubtitles)
                    },transcribe:{ link in
                        if let transcribe { return try await transcribe(link) }
                        let text = try await YouTubeCaptions.audioTranscript(link,videoDuration:source.videoDuration)
                        cache?.store(text)
                        return text
                    },progress:progress)
                originalText=result.text
                usedASR=result.source == .local_asr
            } catch {
                try Task.checkCancellation()
                if !downloadVideo || (error as? LibraryWriter.Failure)?.pauseYouTube == true {throw error}
                await captionFailure(error)
            }
            if !downloadVideo && originalText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                throw LibraryWriter.Failure("未取得有效文字，请稍后重试。")
            }
        }
        let captions=originalText.trimmingCharacters(in:.whitespacesAndNewlines)
        try Task.checkCancellation()
        if downloadVideo {await progress("正在下载视频")}
        let clip = downloadVideo ? try await video(url):nil
        try Task.checkCancellation()
        var text=old ?? LibraryWriter.document(row.title,kind:feed.archiveCategory,source:feed.title,body:"[原文](<"+url.absoluteString+">)",link:url.absoluteString,published:row.published)
        var fields=old == nil ? feed.groupField + extraFields : ""
        // The line of an excerpt gives way to one of the words, which the summary replaces later.
        if intro,let end=text.range(of:"\n---\n") {
            // One that says something else than the text, such as one that a model wrote, stays.
            let body=ArrivingEpisode.bare(String(text[end.upperBound...]))
            let head=text[..<end.lowerBound].split(separator:"\n",omittingEmptySubsequences:false)
                .filter{!$0.hasPrefix("tldr:") || !body.contains(ArrivingEpisode.bare(String($0.dropFirst(5))))}
            text=head.joined(separator:"\n")+text[end.lowerBound...]
        }
        var transcriptAttachment: EpisodeTranscript?
        if short,old?.contains("\nshort: true\n") != true {fields+="short: true\n"}
        if let duration=row.duration,duration.wholeMatch(of:/[0-9:.]{1,16}/) != nil,old?.contains("\nduration:") != true {
            fields+="duration: "+duration+"\n"
        }
        if old==nil && feed.archiveCategory=="会议" {fields+="series: "+feed.title.components(separatedBy:.newlines).joined(separator:" ")+"\n"}
        if let clip {
            let parent=(row.path as NSString).deletingLastPathComponent
            let legacyTranscript=parent.hasSuffix("/transcripts") && parent != library.prefix+feed.archiveFolder
            let link=try OfflineCapture.storeAttachment(clip,title:row.title,at:row.path,library:library,
                useParentAttachments:feed.archiveCategory != "信息" && legacyTranscript)
            fields+="video_file: \(link)\n"
            text+="\n\n[播放视频](<\(link)>)\n"
        }
        if !captions.isEmpty {
            fields+="spark_subtitles: true\n"
            await progress(short ? "正在整理文字":"正在整理文字与提取摘要")
            let notes=EpisodeNotes(captions)
            guard !notes.paragraphs.isEmpty else {throw LibraryWriter.Failure("字幕没有可整理的正文，请重新获取。")}
            if feed.usesEpisodeModel {
                let timeline = await source.timeline
                if let timeline {fields += timeline.metadata(notes.paragraphs)}
                let asset = timeline?.original ?? OfflineCapture.Asset(data:Data(originalText.utf8),
                                                                       ext:"txt",episodeTranscript:true)
                let attachment = try EpisodeTranscript(asset)
                transcriptAttachment = attachment
                // The name is a hex digest plus a fixed suffix, so no JSON escaping is needed.
                fields += "spark_transcript: \"\(attachment.link)\"\n"
            }
            if !short {fields+="spark_summary: pending\n"}
            fields+="spark_transcript_sha256: " + LibraryWriter.hash(notes.paragraphs.joined(separator:"\n\n")) + "\n"
            try Task.checkCancellation()
            fields+=usedASR ? "spark_text_source: local_asr\n":"spark_text_source: youtube\n"
            if !short,!text.contains("\ntldr:"),let first=notes.highlights.first {
                fields+="tldr: "+String(decoding:try JSONEncoder().encode(String(first.prefix(280))),as:UTF8.self)+"\n"
            }
            text+="\n\n"+notes.markdown+"\n"
        }
        if let video=row.video {
            if old.map({!Subscription.ownsArchive($0,video:video)}) ?? true {
                fields="spark_video: "+video+"\n"+fields
            }
            if old==nil {fields+="spark_subscription_key: "+feed.subscriptionKey("yt:video:"+video,source:feed.url)+"\n"}
        }
        text="---\n"+fields+text.dropFirst(4)
        if feed.usesEpisodeModel {try await checkPodcastWrite()}
        try Task.checkCancellation()
        try LibraryWriter.write(library.location,path:row.path,text:text,expected:old) {
            try Task.checkCancellation()
            try transcriptAttachment?.store(beside:row.path,in:library)
        }
        if !short && !captions.isEmpty && (!localModel.isEmpty || approvedCloud != nil) {
            try await completeSummary(library:library,path:row.path,original:text,model:localModel,progress:progress,
                                      translationRoot:translationRoot,approvedCloud:approvedCloud,checkPodcastWrite:checkPodcastWrite)
        }
        return mode == .link || !captions.isEmpty
    }
}

extension LibraryJobs {
    func collect(_ selection:Set<String>,mode:EpisodeMode,workspace:Workspace,approval:ModelConnection?=nil,plan:SubscriptionPlan?=nil,
                 prepareRSS:@escaping @Sendable (FeedParser.Entry,Subscription,String) async throws -> RSSPodcast = RSSPodcast.prepare,
                 timedSubtitles:@escaping @Sendable (URL) async throws -> CaptionTimeline = OfflineCapture.timedSubtitles,
                 video:@escaping @Sendable (URL) async throws -> OfflineCapture.Asset = OfflineCapture.video,
                 read:@escaping @Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = FeedSource.entries,
                 sources given:Set<UUID>?=nil,run queued:String?=nil) {
        guard let library=workspace.local,accepts(library.location),!selection.isEmpty else {return}
        func chosen(_ row:FeedResult,_ feed:Subscription)->Bool {
            selection.contains(plan == nil ? row.id:row.choice(feed)) && row.selectable && row.ignored != true
        }
        let sources=given ?? Set(presentedFeeds)
        let hasPodcast = subscriptions.contains { feed in
            feed.usesEpisodeModel && sources.contains(feed.id) &&
            results[feed.id]?.contains(where: { feed.isYouTube && chosen($0,feed) }) == true
        }
        let cloud = mode != .link && hasPodcast && episodeTarget.provider != .local ? episodeTarget : nil
        guard cloud == approval else { importSummary="模型已变化，请重新确认。";return }
        guard cloud?.model.isEmpty != true else {importSummary="请在「我的 → 节目整理」填写模型名称。";return}
        let daily = target(.summary)
        let episode = target(.episode)
        busy=true
        importSummary=""
        importProgress="正在核对资料库…"
        if plan != nil {leftChosen.formUnion(selection)}
        let feeds=subscriptions.filter{feed in sources.contains(feed.id) && (results[feed.id] ?? []).contains{chosen($0,feed)}}
        let picked=feeds.flatMap{feed in (results[feed.id] ?? []).filter{chosen($0,feed)}}
        let board=board
        let paying=Self.paying(feeds.flatMap{feed in (results[feed.id] ?? []).filter{chosen($0,feed)}.map{(feed,$0)}})
        let run=board.begin(queued ?? UUID().uuidString,title:Self.runTitle(mode,feeds),
                            ceiling:paying>0 ? cloud.map{CallBudget.notice(episodes:paying,target:$0)} : nil,mode:mode.rawValue,items:picked.map{($0.id,$0.title)})
        task=Task {
            var outcome=BatchRun.State.stopped, why:String?
            defer {busy=false;importProgress="";task=nil;board.finish(run,Task.isCancelled ? .stopped : outcome,note:why)}
            do {
                let fd=open(library.location.folder.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard fd>=0 else {throw LibraryIssue.changed}
                defer {close(fd)}
                guard flock(fd,LOCK_EX | LOCK_NB)==0 else {throw LibraryWriter.Failure("资料库正在更新，请稍后重试。")}
                readOutcomes()
                let fresh=try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                var index=EpisodeIndex(fresh)
                var done=0,skipped=0,failed=0
                var visited=Set<String>()
                // Every chosen one counts for 「N / total」, also one that the library has already.
                var handled=Set<String>()
                var batches=[UUID:[FeedParser.Entry]]()
                if let plan {
                    guard current(plan),plan.mode==mode,plan.selected==selection else {throw LibraryIssue.changed}
                    for feed in plan.feeds {
                        let prior=plan.rows[feed.id] ?? []
                        let selected=prior.filter{chosen($0,feed)}
                        guard selected.allSatisfy({$0.canCollect(mode)}) else {throw LibraryIssue.changed}
                        guard !selected.isEmpty else {continue}
                        guard !Task.isCancelled,service.permits(fresh.location),workspace.jobs === self else {throw LibraryIssue.changed}
                        let entries=try await read(feed,fresh)
                        let checked=try FeedResult.discover(entries,feed:feed,library:fresh,previous:prior,index:index)
                        guard selected.allSatisfy({ old in checked.contains{newRow in
                            old.id==newRow.id && old.status==newRow.status && newRow.selectable && newRow.ignored != true &&
                            // An earlier batch of the queue moves what counts as old. A batch that waited does not mind.
                            (queued != nil || old.older==newRow.older && old.uncertain==newRow.uncertain) && old.error==newRow.error &&
                            (old.status != .link || feed.isYouTube || (old.path==newRow.path && old.episodeSparkID==newRow.episodeSparkID)) &&
                            old.vtt==newRow.vtt && old.title==newRow.title && old.published==newRow.published
                        }}) else {throw LibraryIssue.changed}
                        if !feed.isYouTube {batches[feed.id]=entries}
                    }
                    guard current(plan),workspace.jobs === self,service.permits(fresh.location),!Task.isCancelled else {throw LibraryIssue.changed}
                }
                var paused=false, deferred=0, held=false, lost=false
                outer: for feed in subscriptions where sources.contains(feed.id) {
                    if let entries=batches[feed.id] {
                        var seenEntries=Set<String>()
                        let requested=Set((plan?.rows[feed.id] ?? []).filter{chosen($0,feed)}.compactMap(\.subscriptionKey))
                        var subset=entries.filter{seenEntries.insert($0.identity).inserted && requested.contains($0.identityHash(feed))}
                        var prepared=[String:RSSPodcast]()
                        if feed.kind=="播客", mode == .subtitles, let plan {
                            var expectedRows=plan.rows[feed.id] ?? []
                            // Earlier feeds in this plan may already have published their results.
                            @MainActor func stillAuthorized() -> Bool {
                                subscriptions.contains(where:{ $0.sameChoice(as:feed) }) && plan.feeds.contains(feed) &&
                                results[feed.id]==expectedRows && episodeTarget==plan.target &&
                                service.permits(fresh.location) && workspace.jobs === self && !Task.isCancelled
                            }
                            var upgraded=Set<String>()
                            for entry in subset where entry.vtt != nil {
                                // What is prepared already is written before the pause takes effect.
                                if board.asksPause(run) {held=true;break}
                                guard stillAuthorized(),plan.target.provider == .local else {
                                    throw LibraryWriter.Failure("RSS 字幕整理请确认使用本机模型。")
                                }
                                importProgress="正在整理字幕 · "+entry.title
                                let key=entry.identityHash(feed)
                                guard let i=expectedRows.firstIndex(where:{$0.subscriptionKey==key}) else {throw LibraryIssue.changed}
                                let row=expectedRows[i]
                                let meter=CostMeter()
                                board.start(row.id,of:run,meter:meter)
                                board.step("整理字幕",row.id,of:run)
                                if row.status == .link {
                                    guard mode == .subtitles, row.video == nil, row.vtt == entry.vtt else {throw LibraryIssue.changed}
                                    try checkPodcastWrite(workspace,location:fresh.location,path:row.path)
                                    let original=try RSSPodcast.linkOriginal(row,entry:entry,feed:feed,library:fresh)
                                    let podcast=try await ModelUsage.$meter.withValue(meter) {try await prepareRSS(entry,feed,plan.target.model)}
                                    guard stillAuthorized() else {throw LibraryIssue.changed}
                                    try checkPodcastWrite(workspace,location:fresh.location,path:row.path)
                                    try podcast.supplement(original,path:row.path,library:fresh)
                                    expectedRows[i].status = .stored
                                    results[feed.id]=expectedRows
                                    upgraded.insert(entry.identity)
                                    board.end(row.id,of:run,.done)
                                    done+=1
                                    saveStatus()
                                } else {
                                    prepared[entry.identity]=try await ModelUsage.$meter.withValue(meter) {try await prepareRSS(entry,feed,plan.target.model)}
                                    guard stillAuthorized() else {throw LibraryIssue.changed}
                                }
                            }
                            subset.removeAll{upgraded.contains($0.identity) || held && prepared[$0.identity]==nil}
                            if subset.isEmpty {updateSummary(feed);if held {break outer};continue}
                        }
                        let saved=try LocalTasks.storeResults(feed,library:fresh,entries:subset,index:index,considering:entries,prepared:prepared,linkOnly:mode == .link,
                            checkAuthorization:{
                                guard self.service.permits(fresh.location),workspace.jobs === self else {throw LibraryIssue.changed}
                                try Task.checkCancellation()
                            },checkpoint:{ saved in
                                for item in saved {
                                    self.leftChosen.remove(item.choice(feed))
                                    if let i=self.results[feed.id]?.firstIndex(where:{$0.subscriptionKey==item.subscriptionKey}) {
                                        self.results[feed.id]?[i]=item
                                    }
                                }
                                self.updateSummary(feed)
                            })
                        let asked=(plan?.rows[feed.id] ?? []).filter{chosen($0,feed)}
                        let unfinished=Set(board.runs.first{$0.id==run}?.items.filter{$0.state == .waiting || $0.state == .running}.map(\.id) ?? [])
                        for item in asked where unfinished.contains(item.id) {
                            if saved.contains(where:{$0.subscriptionKey==item.subscriptionKey}) {board.end(item.id,of:run,.done)}
                            else if !held {board.end(item.id,of:run,.skipped)}
                        }
                        handled.formUnion(asked.map(\.id))
                        done+=saved.count
                        skipped+=max(0,subset.count-saved.count)
                        if held {break outer}
                        continue
                    }
                    guard feed.isYouTube else {continue}
                    guard var rows=results[feed.id] else {continue}
                    let ignored=Set(feed.ignored ?? [])
                    let ignoredVideos=Set(ignored.compactMap(EpisodeIndex.video))
                    for i in rows.indices where chosen(rows[i],feed) {
                        if Task.isCancelled {break outer}
                        if !service.permits(fresh.location) {lost=true;break outer}
                        if paused {deferred+=1;continue}
                        // A pause takes effect between two episodes, never inside one.
                        if board.asksPause(run) {held=true;break outer}
                        let choice=rows[i].choice(feed)
                        handled.insert(rows[i].id)
                        var diskPath:String?
                        if rows[i].status == .pending,rows[i].url != nil,let id=rows[i].video {
                            let placement=feed.archivePlacement(fresh,title:rows[i].title,published:rows[i].published,
                                                                identity:"yt:video:"+id)
                            rows[i].path=placement.path
                            if placement.existing {diskPath=placement.path}
                            rows[i].older=nil
                        }
                        let row=rows[i]
                        guard let id=row.video else {continue}
                        let entry=FeedParser.Entry(link:row.url?.absoluteString ?? "",key:"yt:video:"+id)
                        if (feed.leavesShorts && row.short==true) ||
                            ignoredVideos.contains(id) || !ignored.isDisjoint(with:entry.ids(for:feed)) {board.end(rows[i].id,of:run,.skipped);continue}
                        importProgress="正在收录\(handled.count) / \(selection.count)　"+row.title
                        rows[i].error=nil
                        if let path=index.videos[id] ?? index.savedPath(entry,feed:feed,library:fresh) ?? diskPath,
                           row.status != .link || path != row.path {
                            rows[i].status = .known
                            rows[i].path=path
                            skipped+=1
                            board.end(row.id,of:run,.skipped,reason:"资料库里已有")
                        } else if visited.insert(id).inserted {
                            let meter=CostMeter()
                            board.start(row.id,of:run,meter:meter)
                            // A label does not reach out of the closure.
                            var cut=false
                            let budget=board.budget(row.id,of:run)
                            await CallBudget.$current.withValue(budget) {
                            await ModelUsage.$meter.withValue(meter) {
                            do {
                                let suffix=" \(handled.count) / \(selection.count)　"+row.title
                                var reason:String?, kind:String?
                                let selected = feed.usesEpisodeModel ? episode : daily
                                let localModel = selected.provider == .local ? selected.model : (feed.usesEpisodeModel ? episodeModel : "")
                                let role: ModelRole = feed.usesEpisodeModel ? .episode : .summary
                                let complete=try await EpisodeWriter.save(row,feed:feed,library:fresh,mode:mode,localModel:localModel,translationRoot:translationRoot,
                                    approvedCloud:feed.usesEpisodeModel ? cloud : nil,checkPodcastWrite:{
                                        guard self.target(role) == selected, self.subscriptions.contains(where:{ $0.sameChoice(as:feed) }) else { throw LibraryIssue.changed }
                                        try self.checkPodcastWrite(workspace,location:fresh.location,path:row.path)
                                    },progress:{ [self] step in self.importProgress=step+suffix;board.step(step,row.id,of:run) },captionFailure:{ error in
                                        let failure=error as? LibraryWriter.Failure
                                        paused = failure?.pauseYouTube == true
                                        reason = failure?.errorDescription ?? (error as? NoCaptionTracks)?.errorDescription
                                        kind = BatchRun.kind(of:error)
                                    },timedSubtitles:timedSubtitles,video:video)
                                rows[i].status=mode == .link || !complete ? .link:.stored
                                if (mode == .link || !complete || localModel.isEmpty),
                                   let saved = try? LibraryWriter.latest(fresh.location,path:row.path) {
                                    rows[i].episodeSparkID = MarkdownIdentity(saved).id
                                }
                                rows[i].needsCaptions = !complete
                                rows[i].needsSummary = complete && mode != .link && localModel.isEmpty && !(feed.kind=="播客" && row.short==true)
                                if !complete {
                                    rows[i].error="视频已保存，字幕待重试"+(reason.map{" · "+$0} ?? "")
                                    failed+=1
                                }
                                index.videos[id]=row.path
                                done+=1
                                board.end(row.id,of:run,complete ? .done : .failed,reason:complete ? nil : rows[i].error,kind:kind)
                            } catch {
                                if (error as? LibraryWriter.Failure)?.pauseYouTube == true {paused=true}
                                if let original=try? LibraryWriter.latest(fresh.location,path:row.path),
                                   Subscription.ownsArchive(original,video:id),EpisodeWriter.pendingSummary(original) {
                                    rows[i].status = .stored
                                    rows[i].episodeSparkID = MarkdownIdentity(original).id
                                    rows[i].needsSummary=true
                                    rows[i].needsCaptions=false
                                    index.videos[id]=row.path
                                    rows[i].error=Task.isCancelled ? "原稿已保存 · 可继续整理" : "原稿已保存 · "+EpisodeWriter.summaryFailure(error)
                                } else {
                                    if Task.isCancelled {cut=true;return}
                                    rows[i].error=(error as? LibraryWriter.Failure)?.errorDescription ?? (error as? NoCaptionTracks)?.errorDescription ?? "未能保存："+error.localizedDescription
                                }
                                if !Task.isCancelled { failed+=1; board.end(row.id,of:run,.failed,reason:rows[i].error,kind:BatchRun.kind(of:error)) }
                            }
                            }
                            }
                            if cut {break outer}
                        }
                        if !Task.isCancelled {leftChosen.remove(choice)}
                        results[feed.id]=rows
                        updateSummary(feed)
                    }
                }
                outcome=lost ? .stopped : held || paused ? .paused : .done
                if lost {why="Spark 不能再写入这个资料库，剩下的没做。"}
                if paused {why="YouTube 要求暂停访问，没做的期保留待选。"}
                importSummary=(Task.isCancelled ? "已停止 · ": held ? "已暂停 · " : "")+"已收录\(done) · 跳过\(skipped) · 失败\(failed)"
                if paused {importSummary+=" · YouTube 已暂停，保留待选\(deferred)期"}
                log.insert(importSummary,at:0)
                saveStatus()
                let latest=try await Task {try await LocalLibrary.load(LocalLibrary.scan(fresh.location),replacing:fresh)}.value
                if workspace.jobs === self {workspace.reload(latest)}
            } catch {
                importSummary=(error as? LibraryWriter.Failure)?.errorDescription ?? "来源或历史可能已变化，请重新检查更新并确认。"
                why=importSummary
            }
        }
    }

    /// The episodes that a paid model is asked about: not a short video of a show, not a daily source.
    static func paying(_ chosen:[(Subscription,FeedResult)])->Int {
        chosen.filter{feed,row in feed.usesEpisodeModel && feed.isYouTube && !(feed.kind=="播客" && row.short==true)}.count
    }

    static func runTitle(_ mode:EpisodeMode,_ feeds:[Subscription])->String {
        (mode == .link ? "收录链接" : mode == .subtitles ? "收录字幕" : "整理节目")+" · "+(feeds.count>1 ? "\(feeds.count) 个来源" : feeds.first?.title ?? "")
    }

    func updateSummary(_ feed:Subscription) {
        guard let i=subscriptions.firstIndex(where:{$0.id==feed.id}),let rows=results[feed.id] else {return}
        let pending=rows.pendingIDs.count
        let failures=rows.filter{$0.error != nil}.count
        let summary="待选\(pending) · 已收录\(rows.savedCount)" + (failures>0 ? " · 失败\(failures)":"")
        var value=subscriptions[i]
        value.result=summary
        value.failed=failures>0
        setOutcome(value,at:i)
    }
}
