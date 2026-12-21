import Foundation
import Testing
@testable import SparkMac

struct PodcastAttachmentTests {
    private let feed = Subscription(title:"合成节目",kind:"播客",
                                    url:URL(string:"https://www.youtube.com/@fixture")!,format:"youtube")

    private func episode(_ id:String = "T0000000001") -> FeedResult {
        let entry = FeedParser.Entry(title:id,link:"https://youtu.be/"+id,key:"yt:video:"+id)
        return FeedResult(entry,path:"Spark/播客/合成%20节目/transcripts/"+id+".md",video:id,status:.pending)
    }

    @Test(arguments:["vtt","srt"])
    func originalSurvivesSummaryRetry(format:String) async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let folder = try WorkflowTests().root()
        let row = episode()
        let raw = format == "vtt"
            ? "\u{feff}WEBVTT\r\n\r\n1\r\n00:00:07.123 --> 00:00:10.789 align:start\r\n<v Alice>We supply chips.</v>\r\n"
            : "1\r\n00:00:07,123 --> 00:00:10,789\r\nAlice: We supply chips.\r\n"
        let bytes = Data(raw.utf8)
        try bytes.write(to:folder.appendingPathComponent("video.en."+format))
        let timeline = try OfflineCapture.readTimeline(in:folder,languages:["en"],format:format)
        #expect(timeline.seconds == [7])
        try await EpisodeWriter.save(row,feed:feed,library:library,mode:.subtitles,timedSubtitles:{_ in timeline})
        let pending = try LibraryWriter.latest(loc,path:row.path)
        let identity = try #require(MarkdownIdentity(pending).id)
        let link = "attachments/" + LibraryWriter.hash(raw) + ".spark." + format
        #expect(pending.contains("\nspark_transcript: \"" + link + "\"\n"))
        #expect(pending.contains("spark_chapter_times: [7]"))
        let file = loc.folder.appendingPathComponent(row.path).deletingLastPathComponent().appendingPathComponent(link)
        #expect(try Data(contentsOf:file) == bytes)
        let loaded = try await LocalLibrary.load(LocalLibrary.scan(loc))
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.completeSummary(library:loaded,path:row.path,original:pending,
                                                     model:"fixture",podcastPrompt:{_,_ in "{}"})
        }
        #expect(try LibraryWriter.latest(loc,path:row.path) == pending)
        try await EpisodeWriter.completeSummary(library:loaded,path:row.path,original:pending,
                                                 model:"fixture",podcastPrompt:PodcastEditionTests.mock)
        let completed = try LibraryWriter.latest(loc,path:row.path)
        #expect(MarkdownIdentity(completed).id == identity)
        #expect(TranscriptEvidence.reference(completed) == link)
        #expect(completed.contains("&t=7s)") && completed.contains("Alice: We supply chips."))
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let article = try #require(reopened.articles.first)
        let transcript = await TranscriptEvidence.read(article,in:reopened)
        #expect(transcript.map { Data($0.utf8) } == bytes)
        #expect(try Data(contentsOf:file) == bytes)
    }

    @Test func plainTextDeduplicatesAndRejectsDamagedAttachment() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let first = episode()
        let second = episode("T0000000002")
        let raw = "  第一段字幕。 \r\n\r\n>> 第二段字幕。\n"
        try await EpisodeWriter.save(first,feed:feed,library:library,mode:.fallback,
            subtitles:{_ in throw YouTubeCaptions.NoTracks()},transcribe:{_ in raw})
        let original = try LibraryWriter.latest(loc,path:first.path)
        let link = "attachments/" + LibraryWriter.hash(raw) + ".spark.txt"
        #expect(TranscriptEvidence.reference(original) == link && original.contains("spark_text_source: local_asr"))
        let file = loc.folder.appendingPathComponent(first.path).deletingLastPathComponent().appendingPathComponent(link)
        #expect(try Data(contentsOf:file) == Data(raw.utf8))
        try await EpisodeWriter.save(second,feed:feed,library:library,mode:.subtitles,subtitles:{_ in raw})
        let contents = try FileManager.default.contentsOfDirectory(atPath:file.deletingLastPathComponent().path)
        #expect(contents == [file.lastPathComponent])
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.save(first,feed:feed,library:library,mode:.subtitles,subtitles:{_ in "不同的正文"})
        }
        #expect(try LibraryWriter.latest(loc,path:first.path) == original)
        let third = episode("T0000000003")
        let damaged = Data("用户修改".utf8)
        try damaged.write(to:file)
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.save(third,feed:feed,library:library,mode:.subtitles,subtitles:{_ in raw})
        }
        #expect(try Data(contentsOf:file) == damaged)
        #expect(!FileManager.default.fileExists(atPath:loc.folder.appendingPathComponent(third.path).path))
        try Data(raw.utf8).write(to:file)
        try await EpisodeWriter.save(third,feed:feed,library:library,mode:.subtitles,subtitles:{_ in raw})
        #expect(try TranscriptEvidence.reference(LibraryWriter.latest(loc,path:third.path)) == link)
    }

    @Test func videoRetryKeepsIdentityAndUserEdits() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let row = episode()
        let complete = try await EpisodeWriter.save(row,feed:feed,library:library,mode:.video,
            subtitles:{_ in throw URLError(.timedOut)},video:{_ in .init(data:Data("视频".utf8),ext:"mp4")})
        #expect(!complete)
        let saved = try LibraryWriter.latest(loc,path:row.path)
        #expect(TranscriptEvidence.reference(saved) == nil)
        let identity = try #require(MarkdownIdentity(saved).id)
        let edited = "---\ntldr: \"我的导读\"\n话题: [\"手填\"]\n" + saved.dropFirst(4)
        try LibraryWriter.write(loc,path:row.path,text:edited,expected:saved)
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let address = try #require(row.url)
        let entry = FeedParser.Entry(title:row.title,link:address.absoluteString,key:"yt:video:"+row.id)
        let refresh = try VideoRefresh(feed:feed,entries:[entry],previous:[],library:fresh,index:EpisodeIndex(fresh))
        let retry = try #require(refresh.rows.first)
        #expect(retry.episodeSparkID == identity && retry.needsCaptions == true)
        // Simulate an external replacement. Normal Spark edits intentionally preserve spark_id.
        let replacementID = UUID().uuidString.lowercased()
        let replacement = edited.replacingOccurrences(of:identity,with:replacementID)
        let file = loc.folder.appendingPathComponent(row.path)
        try Data(replacement.utf8).write(to:file,options:.atomic)
        let replaced = try await LocalLibrary.load(LocalLibrary.scan(loc))
        try #require(replaced.records[row.path]?.article.sparkID == replacementID)
        try #require(retry.episodeSparkID != replacementID)
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.save(retry,feed:feed,library:replaced,mode:.subtitles,
                subtitles:{_ in Issue.record("同路径换稿后应停止"); return "误写"})
        }
        #expect(try LibraryWriter.latest(loc,path:row.path) == replacement)
        try Data(edited.utf8).write(to:file,options:.atomic)
        try await EpisodeWriter.save(retry,feed:feed,library:fresh,mode:.video,subtitles:{_ in "这是原稿。"},
            video:{_ in Issue.record("不应再次下载视频"); throw CancellationError()})
        let pending = try LibraryWriter.latest(loc,path:row.path)
        let loaded = try await LocalLibrary.load(LocalLibrary.scan(loc))
        try await EpisodeWriter.completeSummary(library:loaded,path:row.path,original:pending,
                                                 model:"fixture",podcastPrompt:PodcastEditionTests.mock)
        let result = try LibraryWriter.latest(loc,path:row.path)
        #expect(MarkdownIdentity(result).id == identity)
        #expect(result.contains("tldr: \"我的导读\"\n话题: [\"手填\"]"))
        for key in ["spark_id", "spark_transcript", "video_file", "tldr", "话题"] {
            #expect(result.components(separatedBy:"\n"+key+":").count == 2)
        }
    }

    @Test func concurrentEditWinsOverModelOutput() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let row = episode()
        try await EpisodeWriter.save(row,feed:feed,library:library,mode:.subtitles,subtitles:{_ in "本期讨论芯片。"})
        let pending = try LibraryWriter.latest(loc,path:row.path)
        let edited = pending + "\n==我新增的划线==[^1]\n\n[^1]: 我的批注\n"
        await #expect(throws:LibraryWriter.Conflict.self) {
            try await EpisodeWriter.completeSummary(library:library,path:row.path,original:pending,model:"fixture",
                podcastPrompt:{task,input in
                    if task.contains("tldr") {
                        try LibraryWriter.write(loc,path:row.path,text:edited,expected:pending)
                    }
                    return try await PodcastEditionTests.mock(task,input)
                })
        }
        #expect(try LibraryWriter.latest(loc,path:row.path) == edited)
    }

    @Test func legacyCompanionsCannotBeConvertedByRetry() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let folder = "Spark/播客/合成节目/"
        let name = "20261219_样本.md"
        let path = folder + "transcripts/" + name
        let text = "---\nkind: \"播客\"\nspark_subtitles: true\nspark_summary: pending\n---\n\n# 样本\n\n## 内容摘要（原文摘录）\n\n- 摘录\n\n## 整理稿\n\n原始字幕。"
        let note = "[原文](../transcripts/"+name+")\n\n[整理稿](../speech/"+name+")"
        let documents = [path:text,folder+"notes/"+name:note,folder+"speech/"+name:"==原有划线=="]
        for (file,body) in documents {try LibraryWriter.write(loc,path:file,text:body)}
        let loaded = try await LocalLibrary.load(LocalLibrary.scan(loc))
        try #require(loaded.articles.first?.documents.count == 3)
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.completeSummary(library:loaded,path:path,original:text,model:"fixture",
                podcastPrompt:{_,_ in Issue.record("旧多稿应在模型调用前拦截"); throw CancellationError()})
        }
        for (file,body) in documents {#expect(try LibraryWriter.latest(loc,path:file) == body)}
    }

    @MainActor @Test func annotatedDraftIsProtectedDuringRetry() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        var row = episode()
        try await EpisodeWriter.save(row,feed:feed,library:library,mode:.subtitles,subtitles:{_ in "这是需要保留的原文。"})
        let pending = try LibraryWriter.latest(loc,path:row.path)
        let workspace = Workspace(local:try await LocalLibrary.load(LocalLibrary.scan(loc)),defaults:nil)
        let jobs = try #require(workspace.jobs)
        row.needsSummary = true
        row.status = .stored
        jobs.subscriptions = [feed]
        jobs.presentedFeeds = [feed.id]
        jobs.results[feed.id] = [row]
        let path = row.path
        jobs.retrySummary(row,workspace:workspace,podcastPrompt:{ task, part in
            if task.contains("tldr") {
                try await MainActor.run {
                    try workspace.journal?.save(.init(id:"test",block:0,start:0,quote:"这是",
                        comment:"我的批注",total:1,before:"",after:"需要保留的原文。"),path:path)
                }
            }
            return try await PodcastEditionTests.mock(task,part)
        })
        await jobs.task?.value
        #expect(jobs.results[feed.id]?.first?.needsSummary == true)
        #expect(workspace.journal?.marks(path).first?.comment == "我的批注")
        #expect(try LibraryWriter.latest(loc,path:path) == pending)
    }
}
