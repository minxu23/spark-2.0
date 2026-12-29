import Foundation
import SparkIngestion
import Testing
@testable import SparkMac

struct EpisodeReuseTests {
    @Test func relistedDurationReachesASR() async throws {
        let source = EpisodeCaptionSource()
        let url = URL(string:"https://youtu.be/abcdefghijk")!
        let info = Data(#"{"availability":"public","live_status":"not_live","formats":[{"url":"https://media.invalid/a","acodec":"opus"}],"subtitles":{},"automatic_captions":{},"duration":900.1}"#.utf8)
        await #expect(throws: NoCaptionTracks.self) {
            try await source.download(url,using:{ link in
                _ = try await YouTubeCaptions.confirmedTrack(for:link,list:{info},wait:{ _ in })
                throw LibraryIssue.changed
            })
        }
        #expect(await source.videoDuration == 900)
    }

    @Test func truncatedTrackIsNotAbsence() async throws {
        let request = EpisodeWorker.Input(version:1,video:"abcdefghijk",allowAudio:true,stage:"collect",transcript:nil)
        do {
            _ = try await EpisodeWorker.process(request,model:"",timedSubtitles:{ _ in
                CaptionTimeline(lines:["first only"],seconds:[0],duration:900,lastCueEnd:30)
            },transcribe:{ _ in Issue.record("残缺字幕不能视作无字幕"); return "" })
            Issue.record("缺尾应暂停")
        } catch let error as LibraryWriter.Failure {
            #expect(error.sourceIssue == .incomplete)
        }
    }

    @Test func checksRecognitionBeforeCache() throws {
        func speech(_ end:Double, truncated:Bool = false) -> SpeakerTranscript {
            .init(text:"正文",truncated:truncated,speaker_segments:nil,
                  segments:[.init(speaker:nil,text:"正文",start:0,end:end)])
        }
        #expect(throws:LibraryWriter.Failure.self) {try Transcription.verifiedRecognition(speech(100),duration:100,videoDuration:900)}
        #expect(try Transcription.verifiedRecognition(speech(900),duration:1000).text == "正文")
        #expect(throws:LibraryWriter.Failure.self) {try Transcription.verifiedRecognition(speech(100),duration:1000)}
        #expect(throws:LibraryWriter.Failure.self) {try Transcription.verifiedRecognition(speech(900,truncated:true),duration:1000)}
    }

    @Test func cacheIsScopedAndRejectsChangedBytes() async throws {
        let home = try WorkflowTests().root()
        let dir = YouTubeGate(directory:home.appendingPathComponent(".cache/spark2"))
        let loc = try LibraryLocation(WorkflowTests().root())
        let url = URL(string:"https://youtu.be/abcdefghijk")!
        let cache = try #require(EpisodeASRCache(location:loc,url:url,directory:dir))
        cache.store("已转写的节目")
        let same = try #require(EpisodeASRCache(location:loc,url:URL(string:"https://www.youtube.com/watch?v=abcdefghijk")!,directory:dir))
        #expect(same.read() == "已转写的节目")
        let other = try LibraryLocation(WorkflowTests().root())
        #expect(EpisodeASRCache(location:other,url:url,directory:dir)?.read() == nil)
        let cached = try await EpisodeService.acquire(url,allowAudio:true,cachedASR:same.read(),
            subtitles:{_ in Issue.record("命中后不应联网"); return "" },
            transcribe:{_ in Issue.record("不应重复转写"); return "" },progress:{ _ in })
        #expect(cached.source == .local_asr && cached.text == "已转写的节目")
        let captionsOnly = try await EpisodeService.acquire(url,allowAudio:false,cachedASR:same.read(),
            subtitles:{_ in "字幕" },transcribe:{_ in Issue.record("未授权");return "" },progress:{_ in})
        #expect(captionsOnly.source == .youtube)
        let file = dir.directory.appendingPathComponent(cache.name)
        var bytes = try Data(contentsOf:file)
        bytes[0] ^= 1
        try bytes.write(to:file)
        #expect(cache.read() == nil)
    }
}
