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
    var legacy=Set<String>()
    var legacyLinks=Set<String>()
    var links=Set<String>()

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
                    links.insert(item.kind+"\n"+link)
                    if item.meta.fingerprint.isEmpty && item.meta.feedID.isEmpty && item.legacyEntry==nil {
                        legacyLinks.insert(item.kind+"\n"+link)
                    }
                }
            }
        }
        videos.merge(originalVideos){_,original in original}
    }

    func known(_ entry:FeedParser.Entry,feed:Subscription)->Bool {
        if let id=Self.video(entry.link),videos[id] != nil {return true}
        if !entry.key.isEmpty {
            if legacy.contains(feed.title+"\n"+entry.key) {return true}
            if let address=Self.address(feed.url.absoluteString),legacy.contains(address+"\n"+entry.key) {return true}
        }
        if feed.kind=="信息",let url=Self.address(entry.link),legacyLinks.contains(feed.kind+"\n"+url) {return true}
        if let fingerprint=entry.fingerprint(feed) {return fingerprints.contains(fingerprint)}
        return [entry.link,entry.key].contains { Self.address($0).map{ links.contains(feed.kind+"\n"+$0) } == true }
    }
}

struct FeedResult:Codable,Sendable,Identifiable {
    let title:String
    let published:String
    var path:String
    var fingerprint:String?
    var link:String?
    var video:String?
    var status:Status
    var needsSummary:Bool?
    var needsCaptions:Bool?
    var error:String?
    enum Status:String,Codable {case pending,link,stored,known}
    var id:String {video ?? path}
    var url:URL? {
        guard let video,EpisodeIndex.video(video)==video else {return nil}
        return URL(string:"https://www.youtube.com/watch?v="+video)
    }
    var selectable:Bool {status == .pending || status == .link}
    init(_ entry:FeedParser.Entry,path:String,video:String?=nil,status:Status) {
        title=String(entry.title.prefix(500))
        published=String(entry.published.prefix(64))
        self.path=path
        self.video=video
        self.status=status
    }
}

extension Array where Element == FeedResult {
    var pendingIDs:Set<String> {Set(filter{$0.status == .pending}.map(\.id))}
    var savedCount:Int {filter{$0.status != .pending}.count}
}

struct VideoRefresh {
    let rows:[FeedResult]
    let added:Int
    let existing:Int
    var summary:String {
        let pending=rows.pendingIDs.count
        return "新发现 \(added) · 待选 \(pending) · 已收录 \(existing)"
    }
    init(feed:Subscription,entries:[FeedParser.Entry],previous:[FeedResult],library:LocalLibrary,index:EpisodeIndex)throws {
        let ignored=Set((feed.ignored ?? []).compactMap(EpisodeIndex.video))
        let previousIDs=Set(previous.compactMap(\.video))
        var seen=Set<String>(), results=[FeedResult]()
        var count=0,known=0
        let old=previous.filter(\.selectable).compactMap { row -> FeedParser.Entry? in
            guard let url=row.url,let id=row.video else {return nil}
            return .init(title:row.title,link:url.absoluteString,key:"yt:video:"+id,published:row.published)
        }
        for e in entries+old {
            guard let id=EpisodeIndex.video(e.link) ?? EpisodeIndex.video(e.key),
                  !ignored.contains(id),seen.insert(id).inserted else {continue}
            let path=e.path(in:library,for:feed)
            let saved=index.videos[id] ?? (index.paths.contains(path) ? path:nil)
            var needsCaptions=false
            var state=FeedResult.Status.pending
            if let saved {
                known+=1
                state = .known
                // Only offer upgrades on generated feed notes. Never edit 1.0 manuscripts.
                if saved==path, let original=try? LibraryWriter.latest(library.location,path:saved),
                   original.hasPrefix("---\n"),original.contains("[原文](<"),
                   !original.contains("\nspark_subtitles: true\n") {
                    state = .link
                    needsCaptions=original.contains("\nvideo_file:")
                }
            } else if !previousIDs.contains(id) { count+=1 }
            var row=FeedResult(e,path:saved ?? path,video:id,status:state)
            if state == .pending || state == .link {row.error=previous.first{$0.video==id}?.error}
            if needsCaptions {
                row.needsCaptions=true
                row.error="视频已保存，字幕待重试"
            }
            if let saved, saved==path,let original=library.records[saved]?.article.originals[saved],
               EpisodeWriter.pendingSummary(original) {
                row.needsSummary=true
                row.error=previous.first{$0.video==id && $0.needsSummary==true}?.error
            }
            results.append(row)
        }
        if !entries.isEmpty && seen.isEmpty && ignored.isEmpty {throw LibraryWriter.Failure("未识别到视频编号，请检查频道地址。")}
        rows=results
        added=count
        existing=known
    }
}

enum EpisodeMode:String,CaseIterable,Sendable {
    case subtitles="字幕与整理稿", fallback="无字幕时转写", video="视频与字幕", link="仅收录链接"
}

enum EpisodeWriter {
    @discardableResult static func save(_ row:FeedResult,feed:Subscription,library:LocalLibrary,mode:EpisodeMode,
                     localModel:String="",
                     progress:@escaping @MainActor @Sendable (String)->Void = {_ in},
                     subtitles:@Sendable (URL) async throws -> String = OfflineCapture.subtitles,
                     transcribe:@Sendable (URL) async throws -> String = YouTubeCaptions.audioTranscript,
                     video:@Sendable (URL) async throws -> OfflineCapture.Asset = OfflineCapture.video) async throws -> Bool {
        guard let url=row.url,row.selectable,mode != .link || row.status == .pending else {throw LibraryIssue.changed}
        let old = row.status == .link ? try LibraryWriter.latest(library.location,path:row.path):nil
        if let old {
            guard library.articles.contains(where:{$0.originals[row.path]==old && EpisodeIndex.video($0.meta.episodeURL?.absoluteString ?? "")==row.video}) else {throw LibraryIssue.changed}
        }
        let downloadVideo=mode == .video && old?.contains("\nvideo_file:") != true
        var captions=""
        var usedASR=false
        if mode != .link {
            do {
                let result=try await EpisodeService.acquire(url,allowAudio:mode == .fallback,
                    subtitles:subtitles,transcribe:transcribe,progress:progress)
                captions=result.text
                usedASR=result.source == .local_asr
            } catch {
                try Task.checkCancellation()
                if !downloadVideo {throw error}
            }
            captions=captions.trimmingCharacters(in:.whitespacesAndNewlines)
            if !downloadVideo && captions.isEmpty {
                throw LibraryWriter.Failure("未取得有效文字，请稍后重试。")
            }
        }
        try Task.checkCancellation()
        if downloadVideo {await progress("正在下载视频")}
        let clip = downloadVideo ? try await video(url):nil
        try Task.checkCancellation()
        var text=old ?? LibraryWriter.document(row.title,kind:feed.kind,source:feed.title,body:"[原文](<"+url.absoluteString+">)",link:url.absoluteString,published:row.published)
        var fields=""
        if old==nil && feed.kind=="会议" {fields+="series: "+feed.title.components(separatedBy:.newlines).joined(separator:" ")+"\n"}
        if let clip {
            try OfflineCapture.store(clip,at:row.path,library:library)
            fields+="video_file: \(clip.name)\n"
            text+="\n\n[播放视频](<\(clip.name)>)\n"
        }
        if !captions.isEmpty {
            fields+="spark_subtitles: true\n"
            await progress("正在整理文字与提取摘要")
            let notes=EpisodeNotes(captions)
            guard !notes.paragraphs.isEmpty else {throw LibraryWriter.Failure("字幕没有可整理的正文，请重新获取。")}
            fields+="spark_summary: pending\n"
            try Task.checkCancellation()
            fields+=usedASR ? "spark_text_source: local_asr\n":"spark_text_source: youtube\n"
            if let first=notes.highlights.first {
                fields+="tldr: "+String(decoding:try JSONEncoder().encode(String(first.prefix(280))),as:UTF8.self)+"\n"
            }
            text+="\n\n"+notes.markdown+"\n"
        }
        text="---\n"+fields+text.dropFirst(4)
        try Task.checkCancellation()
        try LibraryWriter.write(library.location,path:row.path,text:text,expected:old)
        if !captions.isEmpty && !localModel.isEmpty {
            try await completeSummary(library:library,path:row.path,original:text,model:localModel,progress:progress)
        }
        return mode == .link || !captions.isEmpty
    }
}

extension LibraryJobs {
    func collect(_ selection:Set<String>,mode:EpisodeMode,workspace:Workspace) {
        guard let library=workspace.local,accepts(library.location),!selection.isEmpty else {return}
        let sources=Set(presentedFeeds)
        let localModel=episodeModel
        busy=true
        importSummary=""
        importProgress="正在核对资料库…"
        task=Task {
            defer {busy=false;importProgress="";task=nil}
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
                outer: for feed in subscriptions where feed.isYouTube && sources.contains(feed.id) {
                    guard var rows=results[feed.id] else {continue}
                    for i in rows.indices where selection.contains(rows[i].id) && rows[i].selectable {
                        if Task.isCancelled || !service.permits(fresh.location) {break outer}
                        let row=rows[i]
                        guard let id=row.video else {continue}
                        importProgress="正在收录 \(visited.count+1) / \(selection.count)　"+row.title
                        rows[i].error=nil
                        if let path=index.videos[id],row.status != .link || path != row.path {
                            rows[i].status = .known
                            rows[i].path=path
                            skipped+=1
                        } else if visited.insert(id).inserted {
                            do {
                                let suffix=" \(visited.count) / \(selection.count)　"+row.title
                                let complete=try await EpisodeWriter.save(row,feed:feed,library:fresh,mode:mode,localModel:localModel,
                                    progress:{ [self] step in self.importProgress=step+suffix })
                                rows[i].status=mode == .link || !complete ? .link:.stored
                                rows[i].needsCaptions = !complete
                                rows[i].needsSummary = complete && mode != .link && localModel.isEmpty
                                if !complete {
                                    rows[i].error="视频已保存，字幕待重试"
                                    failed+=1
                                }
                                index.videos[id]=row.path
                                done+=1
                            } catch {
                                if let original=try? LibraryWriter.latest(fresh.location,path:row.path),EpisodeWriter.pendingSummary(original) {
                                    rows[i].status = .stored
                                    rows[i].needsSummary=true
                                    rows[i].needsCaptions=false
                                    index.videos[id]=row.path
                                    rows[i].error=Task.isCancelled ? "整理稿已保存 · 可单独补摘要" : "整理稿已保存 · "+EpisodeWriter.summaryFailure(error)
                                } else {
                                    if Task.isCancelled {break outer}
                                    rows[i].error=(error as? LibraryWriter.Failure)?.errorDescription ?? (error as? NoCaptionTracks)?.errorDescription ?? "未能保存，请重新刷新后重试"
                                }
                                if !Task.isCancelled { failed+=1 }
                            }
                        }
                        results[feed.id]=rows
                        updateSummary(feed)
                    }
                }
                importSummary=(Task.isCancelled ? "已停止 · ":"")+"已收录 \(done) · 跳过 \(skipped) · 失败 \(failed)"
                log.insert(importSummary,at:0)
                saveStatus()
                let latest=try await Task {try await LocalLibrary.load(LocalLibrary.scan(fresh.location),replacing:fresh)}.value
                if workspace.jobs === self {workspace.reload(latest)}
            } catch {
                importSummary=(error as? LibraryWriter.Failure)?.errorDescription ?? "请检查资料库并重新扫描书架。"
            }
        }
    }

    func updateSummary(_ feed:Subscription) {
        guard let i=subscriptions.firstIndex(where:{$0.id==feed.id}),let rows=results[feed.id] else {return}
        let pending=rows.pendingIDs.count
        let failures=rows.filter{$0.error != nil}.count
        let summary="待选 \(pending) · 已收录 \(rows.savedCount)" + (failures>0 ? " · 失败 \(failures)":"")
        var value=subscriptions[i]
        value.result=summary
        value.failed=failures>0
        setOutcome(value,at:i)
    }
}
