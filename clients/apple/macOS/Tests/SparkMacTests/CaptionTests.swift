import Testing
import Foundation
@testable import SparkMac

struct CaptionTests {
    @Test func accessFailuresDoNotTriggerAudio() async throws {
        let input = EpisodeWorker.Input(version:1, video:"a429xyz403b", allowAudio:true, stage:"collect", transcript:nil)
        for (message, expected) in [("a429xyz403b Sign in to confirm", "youtube_access"),
                                    ("HTTP Error 429", "youtube_limited"),
                                    ("HTTP/2 429", "youtube_limited"),
                                    ("HTTP/1.1 403 Forbidden", "youtube_access"),
                                    ("HTTP Error 403", "youtube_access"),
                                    ("a429xyz403b timed out", "unavailable")] {
            do {
                _ = try await EpisodeWorker.process(input, model:"", timedSubtitles:{ _ in
                    throw YouTubeCaptions.failure("读取字幕列表",message)
                }, transcribe:{ _ in Issue.record("未确认缺少字幕时不应请求音轨"); return "" })
                Issue.record("应保留采集失败状态")
            } catch let error as LibraryWriter.Failure {
                #expect(error.sourceIssue?.rawValue == expected)
                #expect(!error.localizedDescription.contains("a429xyz403b"))
            }
        }
    }
    @Test func restrictedEmptyListIsNotAbsentCaptions() async throws {
        let data = Data(#"{"subtitles":{},"automatic_captions":{},"formats":[{"url":"https://media.invalid/a","acodec":"opus"}],"live_status":"not_live","availability":"needs_auth"}"#.utf8)
        let input = EpisodeWorker.Input(version:1, video:"a429xyz403b", allowAudio:true, stage:"collect", transcript:nil)
        do {
            _ = try await EpisodeWorker.process(input,model:"",timedSubtitles:{ _ in
                _ = try YouTubeCaptions.select(data)
                throw LibraryIssue.changed
            },transcribe:{ _ in Issue.record("受限时不能转写");return "" })
            Issue.record("受限节目不能成功收录")
        } catch let error as LibraryWriter.Failure {
            #expect(error.sourceIssue == .access)
        }
    }
    @Test func selection() throws {
        let en=Data(#"{"language":"en","subtitles":{},"automatic_captions":{"en-orig":[{"ext":"vtt"}],"zh-Hans":[{"ext":"vtt"}],"en":[{"ext":"vtt"}]}}"#.utf8)
        #expect(try YouTubeCaptions.select(en).code=="en-orig")
        let srt = Data(#"{"subtitles":{"en":[{"ext":"srt"}]},"automatic_captions":{}}"#.utf8)
        #expect(try YouTubeCaptions.select(srt).format == "srt")
        let both = Data(#"{"subtitles":{"en":[{"ext":"srt"},{"ext":"vtt"}]},"automatic_captions":{}}"#.utf8)
        #expect(try YouTubeCaptions.select(both).format == "vtt")
        let manual=Data(#"{"subtitles":{"en-US":[{"ext":"vtt"}]},"automatic_captions":{"en-orig":[{"ext":"vtt"}]}}"#.utf8)
        #expect(try YouTubeCaptions.select(manual) == .init(code:"en-US",manual:true))
        let noLanguage=Data(#"{"subtitles":{},"automatic_captions":{"ja-orig":[{"ext":"vtt"}],"en":[{"ext":"vtt"}],"zh-Hans":[{"ext":"vtt"}]}}"#.utf8)
        #expect(try YouTubeCaptions.select(noLanguage) == .init(code:"ja-orig",manual:false))
        #expect(throws:YouTubeCaptions.NoTracks.self) {try YouTubeCaptions.select(Data(#"{"subtitles":{},"automatic_captions":{},"formats":[{"url":"https://media.invalid/a","acodec":"opus"}],"live_status":"not_live","availability":"public"}"#.utf8))}
        #expect(throws:LibraryWriter.Failure.self) {try YouTubeCaptions.select(Data("{}".utf8))}
        #expect(YouTubeCaptions.failure("下载字幕","HTTP Error 429").localizedDescription.contains("429"))
    }
    private let feed=Subscription(title:"Sample",kind:"播客",url:URL(string:"https://www.youtube.com/@sample")!,format:"youtube")
    private func episode(_ id:String,library:LocalLibrary) throws -> FeedResult {
        let entry=FeedParser.Entry(title:"Episode "+id,link:"https://www.youtube.com/watch?v="+id,key:"yt:video:"+id)
        return try #require(VideoRefresh(feed:feed,entries:[entry],previous:[],library:library,index:EpisodeIndex(library)).rows.first)
    }
    @Test func noASROnError() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let row=try episode("T0000000001",library:library)
        for error in [URLError(.timedOut),YouTubeCaptions.failure("下载字幕","429"),LibraryWriter.Failure("格式无效")] as [any Error] {
            await #expect(throws:(any Error).self) {
                _=try await EpisodeWriter.save(row,feed:feed,library:library,mode:.fallback,
                    subtitles:{_ in throw error},transcribe:{_ in Issue.record("下载失败不应转写");return "误转写"})
            }
        }
        await #expect(throws:YouTubeCaptions.NoTracks.self) {
            _=try await EpisodeWriter.save(row,feed:feed,library:library,mode:.subtitles,
                subtitles:{_ in throw YouTubeCaptions.NoTracks()},transcribe:{_ in Issue.record("未授权");return ""})
        }
        #expect(try await LocalLibrary.scan(loc).files.isEmpty)
        let ok=try await EpisodeWriter.save(row,feed:feed,library:library,mode:.fallback,
            subtitles:{_ in throw YouTubeCaptions.NoTracks()},transcribe:{_ in "确认无字幕，生成本机文字。"})
        #expect(ok)
        #expect(try LibraryWriter.latest(loc,path:row.path).contains("spark_text_source: local_asr"))
    }

    @Test func hasCaptionsAndVideo() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let row=try episode("T0000000002",library:library)
        await #expect(throws:URLError.self) {
            try await EpisodeWriter.save(row,feed:feed,library:library,mode:.video,
                subtitles:{_ in "已有字幕"},video:{_ in throw URLError(.timedOut)})
        }
        let failed = try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(failed.assets.isEmpty && failed.articles.isEmpty)
        let ok=try await EpisodeWriter.save(row,feed:feed,library:failed,mode:.video,
            subtitles:{_ in "自动字幕测试。第二段文字。"},transcribe:{_ in Issue.record("已有字幕");return ""},
            video:{_ in .init(data:Data("fixture".utf8),ext:"mp4")})
        #expect(ok)
        let loaded=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(!loaded.assets.isEmpty)
        #expect(try await Transcription.scan(loaded)==0)
        let text=try LibraryWriter.latest(loc,path:row.path)
        #expect(text.contains("## 内容摘要") && text.contains("## 整理稿"))
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_AUTHORIZED_VIDEO"] != nil))
    func authorizedVideo() async throws {
        let id = try #require(ProcessInfo.processInfo.environment["SPARK_AUTHORIZED_VIDEO"])
        try #require(EpisodeIndex.video(id) == id)
        let loc = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let row = try episode(id,library:library)
        let saved = try await EpisodeWriter.save(row,feed:feed,library:library,mode:.video,
            transcribe:{_ in Issue.record("视频模式不应转写");throw CancellationError()},
            video:{url in
                let clip = try await OfflineCapture.video(url)
                try #require(clip.data.dropFirst(4).prefix(4) == Data("ftyp".utf8))
                print("PROBE mp4",clip.data.count)
                return clip
            })
        try #require(saved)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(!reopened.assets.isEmpty)
        #expect(try LibraryWriter.latest(loc,path:row.path).contains("video_file:"))
    }

    @Test func interruptedAssetWrite() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let asset = OfflineCapture.Asset(data:Data("sample".utf8),ext:"mp4")
        let path = "Spark/播客/测试.md"
        let file = loc.folder.appendingPathComponent("Spark/播客/" + asset.name)
        #expect(throws:LibraryIssue.self) {
            try OfflineCapture.store(asset,at:path,library:library) { handle,data in
                try handle.write(contentsOf:data.prefix(1))
            }
        }
        #expect(!FileManager.default.fileExists(atPath:file.path))
        try OfflineCapture.store(asset,at:path,library:library)
        try OfflineCapture.store(asset,at:path,library:library)
        #expect(try Data(contentsOf:file) == asset.data)
        try Data("other".utf8).write(to:file)
        #expect(throws:LibraryIssue.self) {try OfflineCapture.store(asset,at:path,library:library)}
        #expect(try Data(contentsOf:file) == Data("other".utf8))
    }

    @Test func cueParsing() throws {
        let dir=try WorkflowTests().root()
        let file=dir.appendingPathComponent("video.en-orig.vtt")
        try "WEBVTT\n\nNOTE Ignore\n\n1\n00:00.000 --> 00:01.000\nHello\n\n2\n00:01.000 --> 00:02.000\nHello\n<c>world.</c>\n".write(to:file,atomically:true,encoding:.utf8)
        #expect(try OfflineCapture.readCaptions(in:dir)=="Hello\n\nworld.")
        try "WEBVTT\n\nNOTE missing body\n".write(to:file,atomically:true,encoding:.utf8)
        #expect(throws:LibraryWriter.Failure.self){try OfflineCapture.readCaptions(in:dir)}
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_PUBLIC_CAPTION_IDS"] != nil))
    func liveCaptions() async throws {
        let loc=try LibraryLocation(WorkflowTests().root())
        let library=try await LocalLibrary.load(LocalLibrary.scan(loc))
        let ids=(ProcessInfo.processInfo.environment["SPARK_PUBLIC_CAPTION_IDS"] ?? "").split(separator:",")
        let model=ProcessInfo.processInfo.environment["SPARK_CAPTION_LOCAL_MODEL"] ?? ""
        for (i,id) in ids.enumerated() {
            let row=try episode(String(id),library:library)
            do {
                let ok=try await EpisodeWriter.save(row,feed:feed,library:library,mode:.fallback,localModel:model,
                    transcribe:{_ in Issue.record("不应转写");throw CancellationError()},
                    video:{_ in Issue.record("不应下载视频");throw CancellationError()})
                #expect(ok)
                let text=try LibraryWriter.latest(loc,path:row.path)
                let summarized=text.contains("## 单集小结") && text.contains("\n> ") && text.contains("### 分段")
                print("PROBE captions",i,text.count,summarized)
                #expect(text.contains("spark_text_source: youtube") && text.contains("## 整理稿") && (summarized || text.contains("## 内容摘要（原文摘录）")))
                if !model.isEmpty {#expect(summarized)}
            } catch { Issue.record("第 \(i+1) 期失败 \(error.localizedDescription)") }
        }
        let loaded=try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(loaded.articles.count==ids.count)
        for article in loaded.articles {
            #expect(await TranscriptEvidence.read(article,in:loaded) != nil)
        }
        for id in ids {#expect(try episode(String(id),library:loaded).status == .known)}
    }
}
