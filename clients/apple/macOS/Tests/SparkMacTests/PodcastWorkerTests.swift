import Foundation
import Testing
@testable import SparkMac

struct PodcastWorkerTests {
    @MainActor private func importer(_ library:LocalLibrary) throws -> ServiceSync {
        let api = try ServiceConnection(address:"https://fixture.invalid",token:String(repeating:"x",count:32)) { _ in
            Issue.record("合成任务不应发送请求")
            throw URLError(.notConnectedToInternet)
        }
        let info = ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:true,remaining:1)
        return ServiceSync(link:ServiceLink(api:api,info:info),library:library,book:SyncReceipts(nil))
    }

    @MainActor @Test(arguments:[false,true])
    func workerResultImportsOriginalOnce(audio:Bool) async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let sync = try importer(library)
        let raw = audio ? "  原话第一句。\r\n>> 第二句。\n"
            : "\u{feff}WEBVTT\r\n\r\n00:03.456 --> 00:05.123\r\n<v Alice>Test sentence.</v>\r\n"
        let folder = try WorkflowTests().root()
        try Data(raw.utf8).write(to:folder.appendingPathComponent("video.en.vtt"))
        let input = EpisodeWorker.Input(version:1,video:"T0000000001",allowAudio:audio,stage:"collect",transcript:nil)
        var result = try await EpisodeWorker.process(input,model:"",timedSubtitles:{ _ in
            if audio { throw YouTubeCaptions.NoTracks() }
            return try OfflineCapture.readTimeline(in:folder,languages:["en"])
        },transcribe:{_ in
            #expect(audio)
            return raw
        })
        let format = audio ? "txt" : "vtt"
        #expect(result["rawTranscriptFormat"] == format)
        #expect(result["rawTranscriptSHA256"] == LibraryWriter.hash(raw))
        #expect(result["transcript"] != raw)
        result["state"] = "done"
        result["id"] = "fixture"
        result["video"] = input.video
        result["stage"] = "summarize"
        result["summary"] = "合成小结"
        let job = try JSONDecoder().decode(ServiceConnection.Job.self,from:JSONEncoder().encode(result))
        let updated = try await sync.importEpisode(job,title:"合成节目",kind:"播客")
        let article = try #require(updated.articles.first)
        let path = try #require(article.documents.first?.path)
        let markdown = try LibraryWriter.latest(location,path:path)
        let link = "attachments/" + LibraryWriter.hash(raw) + ".spark." + format
        #expect(TranscriptEvidence.reference(markdown) == link)
        #expect(MarkdownIdentity(markdown).id != nil)
        let original = await TranscriptEvidence.read(article,in:updated)
        #expect(original.map { Data($0.utf8) } == Data(raw.utf8))
        await #expect(throws:LibraryWriter.Failure.self) {
            _ = try await sync.importEpisode(job,title:"同一节目改名",kind:"播客")
        }
        #expect(try LibraryWriter.latest(location,path:path) == markdown)
        let note = location.folder.appendingPathComponent(path)
        let file = note.deletingLastPathComponent().appendingPathComponent(link)
        let edited = Data((markdown + "人工修订").utf8)
        try edited.write(to:note)
        try FileManager.default.moveItem(at:file,to:folder.appendingPathComponent("saved"))
        await #expect(throws:CancellationError.self) {
            _ = try await sync.importEpisode(job,title:"重试",kind:"播客",authorized:{false})
        }
        #expect(!FileManager.default.fileExists(atPath:file.path))
        for altered in [markdown.replacingOccurrences(of:link,with:"attachments/"+LibraryWriter.hash("other")+".spark."+format),
                        markdown.replacingOccurrences(of:"spark_video: "+input.video,with:"spark_video: T0000000002")] {
            try Data(altered.utf8).write(to:note)
            await #expect(throws:LibraryWriter.Failure.self) {
                _ = try await sync.importEpisode(job,title:"重试",kind:"播客")
            }
            #expect(!FileManager.default.fileExists(atPath:file.path))
            #expect(try Data(contentsOf:note) == Data(altered.utf8))
        }
        try edited.write(to:note)
        let repaired = try await sync.importEpisode(job,title:"重试",kind:"播客")
        #expect(repaired.articles.count == 1)
        #expect(try Data(contentsOf:file) == Data(raw.utf8))
        try Data("人工字幕".utf8).write(to:file)
        await #expect(throws:(any Error).self) {
            _ = try await sync.importEpisode(job,title:"重试",kind:"播客")
        }
        #expect(try String(contentsOf:file,encoding:.utf8) == "人工字幕")
        #expect(try Data(contentsOf:note) == edited)
    }

    @MainActor @Test func foreignPathsAndCorruptResultsFailBeforePublication() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let sync = try importer(library)
        let legacy = ServiceConnection.Job(id:"one",state:"done",stage:"summarize",video:"T0000000001",
            summary:"小结",transcript:"正文",error:nil,source:"youtube")
        for (format,encoded,digest) in [
            ("../../txt",Data("原文".utf8).base64EncodedString(),LibraryWriter.hash("原文")),
            ("txt","!",LibraryWriter.hash("原文")),
            ("txt",Data("篡改".utf8).base64EncodedString(),LibraryWriter.hash("原文")),
            ("txt",Data([0xff]).base64EncodedString(),String(repeating:"0",count:64))
        ] {
            var job = legacy
            job.rawTranscriptBase64 = encoded
            job.rawTranscriptFormat = format
            job.rawTranscriptSHA256 = digest
            await #expect(throws:(any Error).self) {
                _ = try await sync.importEpisode(job,title:"合成任务",kind:"播客")
            }
        }
        let preview = try await LocalLibrary.scan(location)
        #expect(preview.files.isEmpty && preview.assets.isEmpty)
        let imported = try await sync.importEpisode(legacy,title:"旧任务",kind:"播客")
        let article = try #require(imported.articles.first)
        #expect(await TranscriptEvidence.read(article,in:imported) == nil)
    }

    @Test func rejectsLinkedAttachmentDirectory() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let other = try WorkflowTests().root()
        let folder = location.folder.appendingPathComponent("Spark/转写")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try FileManager.default.createSymbolicLink(at:folder.appendingPathComponent("attachments"),
                                                 withDestinationURL:other)
        let original = try EpisodeTranscript(text:"独立合成字幕")
        let path = "Spark/转写/测试.md"
        let note = LibraryWriter.document("合成节目",kind:"播客",source:"测试",body:"正文",transcript:original.link)
        #expect(throws:(any Error).self) {
            try LibraryWriter.write(location,path:path,text:note) {
                try original.store(beside:path,in:library)
            }
        }
        #expect(!FileManager.default.fileExists(atPath:location.folder.appendingPathComponent(path).path))
        #expect(!FileManager.default.fileExists(atPath:other.appendingPathComponent(original.asset.name).path))
    }

    @MainActor @Test func rssRecordingLinksBackWithoutEditingTheEpisode() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let empty = try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed = Subscription(title:"播客合成",kind:"播客",url:URL(string:"https://fixture.invalid/rss")!,download:true)
        let entry = FeedParser.Entry(title:"第一期",link:"https://fixture.invalid/show",key:"one",
                                     enclosure:"https://fixture.invalid/a.mp3",published:"2026-12-14")
        let audio = Data("合成音频".utf8)
        let count = try await LocalTasks.update(feed,library:empty,read:{_,_ in [entry]},fetch:{_,_,_ in
            .init(data:audio,ext:"mp3")
        })
        try #require(count == 1)
        let ready = try await LocalLibrary.load(LocalLibrary.scan(location))
        let path = try #require(ready.articles.first?.documents.first?.path)
        let main = try LibraryWriter.latest(location,path:path)
        let raw = "  合成语音原文。\r\n\r\n完整的第二段。\n"
        let added = try await Transcription.scan(ready,recognize:{file,_ in
            #expect((try? Data(contentsOf:file)) == audio)
            return raw
        })
        #expect(added == 1)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        try #require(reopened.articles.count == 1)
        let article = try #require(reopened.articles.first)
        #expect(await TranscriptEvidence.read(article,in:reopened) == raw)
        #expect(try LibraryWriter.latest(location,path:path) == main)
        let transcript = try #require(article.documents.first { $0.tab == "transcript" })
        let note = try LibraryWriter.latest(location,path:transcript.path)
        #expect(TranscriptEvidence.reference(note) == "attachments/" + LibraryWriter.hash(raw) + ".spark.txt")
        #expect(try await Transcription.scan(reopened,recognize:{_,_ in
            Issue.record("已有转写不应再次调用识别器")
            return ""
        }) == 0)
    }

    @Test func timedRecognitionKeepsActualMilliseconds() throws {
        let segments = [SpeakerTranscript.Segment(speaker:"A",text:"第一句",start:3.125,end:5.375),
                        SpeakerTranscript.Segment(speaker:"B",text:"第二句",start:7.0,end:8.5)]
        let result = try SpeakerTranscript.recognition(segments,unassigned:"未分角色的原文")
        #expect(result.text.contains("未分角色的原文"))
        #expect(result.original.ext == "srt")
        #expect(String(decoding:result.original.data,as:UTF8.self) ==
                "1\n00:00:03,125 --> 00:00:05,375\n第一句\n\n2\n00:00:07,000 --> 00:00:08,500\n第二句\n")
        let unknown = try SpeakerTranscript.recognition([.init(speaker:"A",text:"短句",start:0,end:0)],unassigned:"原话")
        #expect(unknown.original.ext == "txt" && unknown.original.data == Data("原话".utf8))
    }
}
