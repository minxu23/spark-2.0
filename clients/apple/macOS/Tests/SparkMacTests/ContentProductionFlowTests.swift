import Foundation
import SparkIngestion
import Testing
@testable import SparkMac

@MainActor struct ContentProductionFlowTests {
    private enum Interrupted: Error { case model }

    private actor PodcastModel {
        let attempt: Int
        private(set) var requests = [String]()

        init(_ attempt: Int) { self.attempt = attempt }

        func respond(_ instruction: String, _ text: String) throws -> String {
            if instruction.contains("逐句完整翻译") {
                let batch = try JSONDecoder().decode([String:String].self,from:Data(text.utf8))
                let paragraphs = batch.values.sorted()
                requests.append(contentsOf:paragraphs)
                if attempt == 1 && batch.count > 1 { return "{}" }
                if attempt == 1 && paragraphs.contains(where:{$0.contains("Bob")}) { throw Interrupted.model }
                let reply = batch.mapValues { $0.contains("Alice") ? "爱丽丝提到 12 笔交易。" : "鲍勃提到 USD 7 million。" }
                return String(decoding:try JSONEncoder().encode(reply),as:UTF8.self)
            }
            if instruction.contains("tldr") {
                requests.append("overview")
                if attempt == 2 { throw Interrupted.model }
                #expect(text.contains("12") && text.contains("USD 7 million"))
                return #"{"tldr":"本期讨论两种交易指标","guests":[],"topics":[],"points":["爱丽丝提到12笔交易"],"views":["鲍勃关注金额"]}"#
            }
            requests.append("chapter")
            #expect(text.contains("Alice") && text.contains("Bob"))
            return #"{"title":"笔数与金额","points":["爱丽丝提到12笔，鲍勃提到 USD 7 million"]}"#
        }
    }

    @Test func savedCaptionsResumeThroughBilingualReader() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let cache = try WorkflowTests().root()
        let blank = try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed = Subscription(title:"Synthetic",kind:"播客",url:URL(string:"https://www.youtube.com/@fixture")!,format:"youtube")
        let entry = FeedParser.Entry(title:"Two speakers",link:"https://youtu.be/V0000000001",key:"yt:video:V0000000001")
        func result(in library: LocalLibrary) throws -> FeedResult {
            try #require(VideoRefresh(feed:feed,entries:[entry],previous:[],library:library,index:EpisodeIndex(library)).rows.first)
        }
        let row = try result(in:blank)
        let first = "Alice: We counted 12 transactions."
        let last = "Bob: We recorded USD 7 million."
        try await EpisodeWriter.save(row,feed:feed,library:blank,mode:.subtitles,subtitles:{_ in first + " >> " + last},
            transcribe:{_ in Issue.record("保存的字幕无需转写");throw Interrupted.model})
        let stored = try LibraryWriter.latest(location,path:row.path)
        let transcript = try EpisodeDraft(stored).transcript
        let paragraphs = [first,last]
        #expect(transcript.trimmingCharacters(in:.newlines) == paragraphs.joined(separator:"\n\n"))
        let timing = CaptionTimeline(lines:paragraphs,seconds:[3,141],duration:190).metadata(paragraphs)
        let original = "---\n" + timing + stored.dropFirst(4)
        try LibraryWriter.write(location,path:row.path,text:original,expected:stored)

        for attempt in 1...3 {
            let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
            #expect(try result(in:reopened).needsSummary == true)
            let model = PodcastModel(attempt)
            do {
                try await EpisodeWriter.completeSummary(library:reopened,path:row.path,original:original,model:"fixture",
                    translationRoot:cache,podcastPrompt:{try await model.respond($0,$1)})
                #expect(attempt == 3)
            } catch Interrupted.model {
                #expect(attempt < 3)
                #expect(try LibraryWriter.latest(location,path:row.path) == original)
            }
            let requests = await model.requests
            if attempt == 2 { #expect(requests == [last,"chapter","overview"]) }
            if attempt == 3 { #expect(requests == ["overview"]) }
        }

        let completed = try await LocalLibrary.load(LocalLibrary.scan(location))
        let item = try #require(completed.articles.first)
        let text = try LibraryWriter.latest(location,path:row.path)
        #expect(completed.articles.count == 1 && item.documents.first?.path == row.path)
        #expect(try result(in:completed).needsSummary != true)
        #expect(text.contains(timing) && text.contains("&t=3s)"))
        #expect(text.contains(first + "\n\n> 爱丽丝提到 12 笔交易。\n\n" + last + "\n\n> 鲍勃提到 USD 7 million。"))
        try await PodcastEditionTests.checkReader(completed,count:2)
    }

    @Test func editedTranscriptKeepsTextWithoutReusingCaptionTimes() throws {
        let source = "鲍勃：这是修改后的原稿。  \n\n\n"
        let original = """
            ---
            kind: "播客"
            spark_summary: pending
            spark_subtitles: true
            spark_chapter_times: [141]
            spark_transcript_sha256: \(LibraryWriter.hash("旧字幕"))
            url: "https://youtu.be/V0000000001"
            ---

            # 播客

            ## 内容摘要（原文摘录）

            - ==保留摘录==

            ## 整理稿

            \(source)
            """
        let draft = try EpisodeDraft(original)
        let edition = try PodcastEdition(body:draft.transcript)
        let overview = PodcastEdition.Overview(tldr:"小结",guests:[],topics:[],points:["要点"],views:["观点"],predictions:nil)
        let output = try edition.document(original:original,overview:overview,sections:[.init(title:"分段",points:["要点"])],translations:[])
        #expect(output.hasSuffix("## 整理稿\n" + draft.transcript))
        #expect(output.contains("==保留摘录==") && output.contains("spark_chapter_times: [141]"))
        #expect(!output.contains("&t=141s"))
    }

    @Test func localRetryRejectsAReplacementAtTheSamePath() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let cache = try WorkflowTests().root()
        let feed = Subscription(title:"Synthetic",kind:"播客",url:URL(string:"https://www.youtube.com/@fixture")!,format:"youtube")
        let video = "V0000000001"
        let path = "Spark/播客/Synthetic.md"
        func pending(video:String,body:String) -> String {
            let raw = LibraryWriter.document("Synthetic",kind:"播客",source:feed.title,
                body:"## 内容摘要（原文摘录）\n\n- Original excerpt\n\n## 整理稿\n\n" + body,
                link:"https://youtu.be/" + video)
            return "---\nspark_video: \(video)\nspark_subtitles: true\nspark_summary: pending\n" + raw.dropFirst(4)
        }
        let original = pending(video:video,body:"Alice: We counted 12 transactions.\n\nBob: We recorded USD 7 million.")
        try LibraryWriter.write(location,path:path,text:original)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let workspace = Workspace(local:library,defaults:nil)
        let jobs = try #require(workspace.jobs)
        jobs.translationRoot = cache
        let entry = FeedParser.Entry(title:"Synthetic",link:"https://youtu.be/" + video,key:"yt:video:" + video)
        var row = FeedResult(entry,path:path,video:video,status:.known)
        row.episodeSparkID = try #require(library.records[path]?.article.sparkID)
        row.needsSummary = true
        jobs.subscriptions = [feed]
        jobs.presentedFeeds = [feed.id]
        jobs.results[feed.id] = [row]

        let replacement = pending(video:"V0000000002",body:"Different saved subtitles.")
        // 模拟外部换稿。Spark 的常规编辑会保留原稿的 spark_id。
        let file = location.folder.appendingPathComponent(path)
        try Data(replacement.utf8).write(to:file,options:.atomic)
        for refreshed in [false,true] {
            if refreshed { workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(location))) }
            jobs.retrySummary(row,workspace:workspace,podcastPrompt:{_,_ in
                Issue.record("同路径的另一篇待整理稿不能交给模型")
                throw Interrupted.model
            })
            await jobs.task?.value
            #expect(jobs.results[feed.id]?.first?.needsSummary == true)
            #expect(jobs.results[feed.id]?.first?.error != nil)
            #expect(try LibraryWriter.latest(location,path:path) == replacement)
        }

        try Data(original.utf8).write(to:file,options:.atomic)
        workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(location)))
        let model = PodcastModel(3)
        // Several are gone on with together: one that cannot start does not keep the others from it.
        var gone = row
        gone.episodeSparkID = UUID().uuidString.lowercased()
        jobs.retrySummaries([gone,row],workspace:workspace,podcastPrompt:{try await model.respond($0,$1)})
        while !jobs.importSummary.hasPrefix("继续整理") { try await Task.sleep(for:.milliseconds(20)) }
        #expect(jobs.importSummary == "继续整理2期 · 补齐1 · 未完成1")
        #expect(jobs.board.runs.first?.state == .done && jobs.board.runs.first?.done == 1)
        #expect(jobs.results[feed.id]?.first?.needsSummary == false)
        #expect(try LibraryWriter.latest(location,path:path).contains("spark_summary: complete"))
    }

    @Test func shortEnglishEchoCannotCompleteOrResumeTranslation() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let cache = try WorkflowTests().root()
        let edition = try PodcastEdition(body:"Hello.\n\nYes.")
        let store = TranslationStore(root:cache,location:location,path:"episode.md",model:"fixture",parts:edition.source)
        await #expect(throws:LibraryWriter.Failure.self) {
            _ = try await edition.translations(store:store,progress:{_ in}) { @Sendable _, input in input }
        }
        #expect(try store.restore().isEmpty)

        try store.save(.init(id:0,original:"Hello.",translation:"你好。"))
        try store.save(.init(id:1,original:"Yes.",translation:"Yes."))
        let translations = try await edition.translations(store:store,progress:{_ in}) { @Sendable _, input in
            let batch = try JSONDecoder().decode([String:String].self,from:Data(input.utf8))
            #expect(batch == ["1":"Yes."])
            return #"{"1":"是的。"}"#
        }
        #expect(translations == ["你好。","是的。"])
        #expect(try store.restore().map(\.translation) == translations)
    }

    @Test func legacyPodcastEvidenceToReportAndBack() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let base = "Spark/旧版节目/"
        let title = "20260101 合成 #1.md"
        let note = base + "notes/" + title
        let speech = base + "speech/" + title
        let cue = "Alice: EVIDENCETOKEN counted 12 transactions."
        let script = "# 合成节目\n\n## 演讲稿\n\n" + cue + "\n\n> 爱丽丝统计了 12 笔交易。\n"
        try LibraryWriter.write(location,path:note,text:"# 合成节目\n\n[整理稿](<../speech/" + title + ">)\n\n节目小结")
        try LibraryWriter.write(location,path:speech,text:script)
        let secondPath = "Spark/信息/合成对照.md"
        try LibraryWriter.write(location,path:secondPath,text:"# 合成对照\n\nEVIDENCETOKEN corroborating result.")
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let workspace = Workspace(local:library,defaults:nil)
        let episode = try #require(library.articles.first { $0.kind == "播客" })
        #expect(episode.documents.map(\.path) == [note,speech])
        workspace.selection = Set(library.articles.map(\.id))
        workspace.go(.review)
        var anchors = [String:EvidenceAnchor]()
        let answer = try await ReviewAgent.answer("EVIDENCETOKEN",workspace:workspace,references:{anchors=$0},progress:{_ in}) { _, prompt in
            guard !prompt.isEmpty else {return "EVIDENCETOKEN"}
            let labels = prompt.matches(of:/\[(\d+(?:\.\d+)?)\] (?:Alice: |)EVIDENCETOKEN/).map { "[\($0.1)]" }
            #expect(labels.count == 2)
            return "核对笔数 " + labels.joined(separator:" ")
        }
        let turn = ReviewTurn(text:answer.0,sources:answer.1.map(\.id),references:anchors)
        let anchor = try #require(anchors.values.first{$0.documentPath==speech})
        let position = try #require(anchor.locate(in:episode))
        #expect(position.part == 1 && position.text == cue)
        workspace.cite(episode,position)
        #expect(workspace.pendingCitation?.text == cue)
        workspace.back()
        #expect(workspace.selected == nil && workspace.route.space == .review)
        #expect(workspace.selectedMaterials.count == 2)

        let reportPath = LibraryWriter.path(library,kind:"报告",title:"合成复盘")
        let body = ReviewReport.draft(answer.1,workspace:workspace,turn:turn,path:reportPath)
        try LibraryWriter.write(location,path:reportPath,text:LibraryWriter.document("合成复盘",kind:"报告",source:"本机",body:body))
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        let links = body.matches(of:/\[打开原文\]\(<([^>]+)>\)/).map { String($0.1) }
        #expect(links.count == 2)
        #expect(links.contains { reopened.linkedDocument($0,from:reportPath)?.1 == 1 })
        #expect(reopened.articles.contains { $0.kind == "报告" && $0.matches("核对笔数") })

        try LibraryWriter.write(location,path:speech,text:script.replacingOccurrences(of:cue,with:"Alice: Revised passage."),expected:script)
        workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(location),replacing:reopened))
        let afterEdit = ReviewReport.draft(answer.1,workspace:workspace,turn:turn,path:reportPath)
        #expect(afterEdit.contains("原文位置待核对"))
        #expect(!afterEdit.contains("/speech/"))
    }

    @Test func briefUsesCaptureDateAndCarriesLateArrivals() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let calendar = Calendar.current
        let day = calendar.startOfDay(for:.now)
        let next = try #require(calendar.date(byAdding:.day,value:1,to:day))
        let firstIssue = day.addingTimeInterval(12*3600)
        let evening = day.addingTimeInterval(18*3600)
        let old = "2025-01-01"

        func capture(_ title:String,_ stamp:Date?,field:String="captured_at") throws {
            let document = LibraryWriter.document(title,kind:"信息",source:"合成",body:"材料内容",published:old)
            let text = stamp.map { "---\n\(field): \($0.ISO8601Format())\n" + document.dropFirst(4) } ?? document
            try LibraryWriter.write(location,path:"Spark/信息/\(title).md",text:text)
        }

        try capture("旧文复制",nil)
        try capture("正常收录",day.addingTimeInterval(3600),field:"clipped_at")
        try capture("折叠材料",day.addingTimeInterval(7200))
        var library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let oldCopy = try #require(library.articles.first{$0.title=="旧文复制"})
        #expect(oldCopy.meta.collected == nil)
        let folded = Set(library.articles.filter{$0.title=="折叠材料"}.map(\.id))
        #expect(try PeriodicReview.generate(library,weekly:false,now:firstIssue,folded:folded))
        library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let issue = try #require(library.articles.first{$0.kind=="简报"})
        let issuePath = try #require(issue.documents.first?.path)
        let initial = try LibraryWriter.latest(location,path:issuePath)
        #expect(initial.contains("正常收录") && !initial.contains("旧文复制") && !initial.contains("折叠材料"))

        try capture("晚到材料",evening)
        try capture("补同步材料",day.addingTimeInterval(3600))
        library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let inputs = library.articles.filter{$0.kind=="信息" && !folded.contains($0.id)}
        let tied = inputs.filter { ["补同步材料","正常收录"].contains($0.title) }
        #expect(BriefScope(inputs,now:evening).fresh.map(\.title) == ["晚到材料"] + tied.map(\.title))
        #expect(BriefScope(Array(tied.reversed()),now:evening).fresh.map(\.id) == tied.reversed().map(\.id))
        #expect(try !PeriodicReview.generate(library,weekly:false,now:evening,folded:folded))
        #expect(try LibraryWriter.latest(location,path:issuePath) == initial)

        #expect(try PeriodicReview.generate(library,weekly:false,now:next.addingTimeInterval(3600),folded:folded))
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        let nextIssue = try #require(reopened.articles.first{$0.kind=="简报" && $0.id != issue.id})
        let nextPath = try #require(nextIssue.documents.first?.path)
        let text = try LibraryWriter.latest(location,path:nextPath)
        #expect(text.contains("晚到材料") && text.contains("补同步材料"))
        #expect(!text.contains("正常收录") && !text.contains("旧文复制"))
        let link = try #require(text.firstMatch(of:/\[打开原文\]\(<([^>]+)>\)/))
        #expect(reopened.linkedDocument(String(link.1),from:nextPath)?.0.title == "晚到材料")
    }
}
