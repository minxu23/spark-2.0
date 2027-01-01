import Testing
import Foundation
@testable import SparkMac

struct PodcastEditionTests {
    static func mock(_ task:String, _ part:String) async throws -> String {
        if task.hasPrefix("逐句完整翻译") {
            let input = try JSONDecoder().decode([String:String].self,from:Data(part.utf8))
            return String(decoding:try JSONEncoder().encode(input.mapValues { "译文 " + $0 }),as:UTF8.self)
        }
        if task.contains("tldr") {
            return #"{"tldr":"芯片供应增加","guests":["Alex"],"topics":["芯片"],"points":["供应持续增加"],"views":["成本决定长期需求"]}"#
        }
        return #"{"title":"算力","points":["芯片供应增加"]}"#
    }

    @MainActor @Test func independentModel() throws {
        let suite = try #require(UserDefaults(suiteName:testSuite("podcast-tests."+UUID().uuidString)))
        let jobs = LibraryJobs(try LibraryLocation(WorkflowTests().root()),defaults:suite)
        jobs.model = "local-test"
        jobs.provider = .router
        jobs.model = "vendor/remote"
        #expect(jobs.episodeModel == "local-test")
        jobs.summaryModel = "episode-test"
        #expect(jobs.episodeModel == "episode-test")
    }

    @Test func pairedDocument() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let path = "Spark/播客/test.md"
        let body = "Alex: We supply chips.\n\nBob: Costs are falling."
        let original = "---\nkind: \"播客\"\nspark_summary: pending\nspark_subtitles: true\ntldr: \"Old\"\n---\n\n# Test\n\n[原文](<https://example.org>)\n\n## 内容摘要（原文摘录）\n\n- Old\n\n## 整理稿\n\n" + body + "\n"
        try LibraryWriter.write(loc,path:path,text:original)
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",podcastPrompt:{_,_ in "{}"})
        }
        #expect(try LibraryWriter.latest(loc,path:path) == original)
        try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",podcastPrompt:Self.mock)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let note = try #require(reopened.articles.first)
        let md = try #require(note.documents.first?.markdown)
        #expect(note.summary.contains("芯片供应增加"))
        #expect(md.contains("## 单集小结") && md.contains("### 本期要点") && md.contains("### 分段") && md.contains("### 观点与分歧"))
        #expect(md.contains("- Old") && !md.contains("### 预测与判断"))
        for line in body.components(separatedBy:"\n\n") {
            #expect(md.contains(line+"\n\n> 译文 "+line))
        }
        #expect(md.contains("[原文](<https://example.org>)"))
    }

    @Test func chapterTitlePromptRequestsShortSingleLineWithoutLosingMeaning() async throws {
        let body = "嘉宾认为 Nvidia 不会减少芯片供应。"
        let edition = try PodcastEdition(body:body)
        let title = "Nvidia不会减少芯片供应"
        var chapterRequests = 0
        var overviewRequests = 0

        let (_, sections) = try await edition.recap(progress:{_ in}) { task, part in
            if task.contains("tldr") {
                overviewRequests += 1
                return try await Self.mock(task,part)
            }
            chapterRequests += 1
            #expect(part == body)
            #expect(task.contains("shortTitle") && task.contains("compactTitle") && task.contains("anchors"))
            for instruction in ["单行短标题", "不含换行", "8–14 字", "具体话题", "保留主体、否定或方向", "可保留英文专名", "不为满足字数强行截断"] {
                #expect(task.contains(instruction))
            }
            return #"{"title":"\#(title)","points":["嘉宾预计芯片供应不会减少"]}"#
        }

        #expect(chapterRequests == 1)
        #expect(overviewRequests == 1)
        #expect(sections.map(\.title) == [title])
    }

    @Test func chapterLabelsPreserveScopeAndPolarity() {
        let title = "法律、医疗：工作量增加而非减少"
        func label(_ values: [String]) -> String? {
            ChapterLabel.select(title: title, anchors: ["法律", "工作量"], candidates: values)?.short
        }
        #expect(label(["法律工作量增加而非减少"]) == nil)
        #expect(label(["法律医疗工作量减而非增"]) == nil)
        #expect(label(["法律医疗工作量增加"]) == nil)
        #expect(label(["法律医疗工作量增而非减及其他观点", "法律医疗工作量增而非减"]) == "法律医疗工作量增而非减")
        #expect(label(["法律医疗\n工作量增而非减"]) == nil)
        #expect(ChapterLabel.select(title:"芯片供应",anchors:[],candidates:["芯片供应未来值得关注"]) == nil)
    }

    @Test func contractsOneCharacterWithoutLosingTheQualifier() {
        let title = "代币消耗与代币支出、编程之外的下一个应用"
        let label = ChapterLabel.select(title:title, anchors:["代币消耗","编程之外"],
                                        candidates:["代币消耗与支出、编程之外的应用"])
        #expect(label?.short == "代币消耗与支出、编程外的应用")
    }

    @Test func distinguishesLiteralAdoptionFromVerb() {
        let label = ChapterLabel.select(title:"企业与“平台”式采用", anchors:["企业","平台"],
                                        candidates:["企业与平台式采用", "企业如何推动平台采用", "企业为何逐步采用平台"])
        #expect(label?.short == "企业为何逐步采用平台")
    }

    @Test func roleQuestionKeepsBothExamples() {
        let title = "构建者与非构建者；PowerPoint与CRM的教训"
        func label(_ candidate: String) -> String? {
            ChapterLabel.select(title:title, anchors:["构建者","PowerPoint","CRM"], candidates:[candidate])?.short
        }
        #expect(label("PPT与CRM：谁是构建者") == nil)
        #expect(label("谁是销售者？看PPT与CRM") == nil)
        #expect(label("构建者与否；PPT与CRM") == "谁是构建者？看PPT与CRM")
        #expect(label("构建者与否；CRM与PPT") == nil)
        #expect(label("构建者与否；PPT与ERP") == nil)
        #expect(label("谁是构建者？看PPT与CRM") == "谁是构建者？看PPT与CRM")
        #expect(ChapterLabel.select(title:"生产者与非生产者：SDK与API的启示",
                                    anchors:["生产者","SDK","API"],
                                    candidates:["生产者与否；SDK与API"])?.short == "谁是生产者？看SDK与API")
    }

    @Test func rejectsSwapsAndMissingTerms() {
        #expect(ChapterLabel.select(title:"人工智能可能取代程序员", anchors:["人工智能","程序员"],
                                    candidates:["人工智能必然取代程序员"]) == nil)
        #expect(ChapterLabel.select(title:"公司海外业务实现盈利", anchors:["公司","海外业务"],
                                    candidates:["公司海外业务出现亏损"]) == nil)
        #expect(ChapterLabel.select(title:"企业收入增加、成本下降", anchors:["收入","成本"],
                                    candidates:["企业成本增加收入下降"]) == nil)
        #expect(ChapterLabel.select(title:"苹果收购微软的交易", anchors:["苹果","微软"],
                                    candidates:["微软收购苹果交易"]) == nil)
        #expect(ChapterLabel.select(title:"能源消耗与能源支出、产业应用", anchors:["能源","应用"],
                                    candidates:["能源消耗与产业应用"]) == nil)
        #expect(ChapterLabel.select(title:"设计者与使用者；PowerPoint与CRM的教训", anchors:["设计者","使用者"],
                                    candidates:["设计者与使用者的教训"]) == nil)
    }

    @Test func repairUsesExistingOverviewAndKeepsHeading() async throws {
        let edition = try PodcastEdition(body:"法律医疗的工作量增加。")
        var calls = 0
        let (overview,sections) = try await edition.recap(progress:{_ in}) { task,part in
            calls += 1
            if !task.contains("tldr") {
                return #"{"title":"法律、医疗：工作量增加","points":["工作量增加"],"shortTitle":"工作量增加","anchors":["工作量","增加"]}"#
            }
            #expect(task.contains("revisions"))
            return #"{"tldr":"工作量增加","guests":[],"topics":[],"points":["工作量增加"],"views":["工作量增加"],"revisions":[{"id":0,"shortTitle":"法律医疗工作量增加","anchors":["法律","医疗","增加"]},{"id":-1,"shortTitle":"非法序号","anchors":[]}]}"#
        }
        #expect(calls == 2)
        #expect(sections.first?.label?.short == "法律医疗工作量增加")
        let original = "---\nspark_summary: pending\nspark_subtitles: true\n---\n\n# Test\n\n## 内容摘要（原文摘录）\n\n- 示例\n\n## 整理稿\n\n法律医疗的工作量增加。"
        let rendered = try edition.document(original:original, overview:overview, sections:sections, translations:[])
        #expect(rendered.contains("spark_chapter_labels: ") && rendered.contains("#### 法律、医疗：工作量增加"))
    }

    @Test func repairNeedsAnUnambiguousDestination() {
        let fix = ChapterRepairs.Revision(id:0, shortTitle:"消费支出与产业应用", anchors:["消费","支出","应用"])
        let response = ChapterRepairs(revisions:[fix])
        let pending = [3:"消费支出与产业应用"]
        #expect(response.matched(to:pending)[3]?.shortTitle == fix.shortTitle)
        #expect(response.matched(to:[3:"消费支出与产业应用",4:"消费支出与产业应用分析"]).isEmpty)
        #expect(ChapterRepairs(revisions:[fix,fix]).matched(to:pending).isEmpty)
    }

    @Test func chineseNoDuplicate() async throws {
        let edition = try PodcastEdition(body:"今天聊创业和 AI。")
        let translations = try await edition.translations(store:nil,progress:{_ in}) { _,_ in
            Issue.record("中文播客不需要重复翻译")
            return ""
        }
        #expect(translations.isEmpty)
    }

    @Test func cutOffOrUnreadableSummaryIsAskedAgain() async throws {
        let edition = try PodcastEdition(body:"芯片供应增加。")
        var chapters = 0, overviews = 0
        let (overview,_) = try await edition.recap(progress:{_ in}) { task,part in
            if task.contains("tldr") {
                overviews += 1
                if overviews == 1 { return #"{"tldr":"芯片供"# }
                #expect(task.contains("上一次的回复"))
            } else {
                chapters += 1
                if chapters == 1 { throw ModelConnection.Truncated() }
            }
            return try await Self.mock(task,part)
        }
        #expect(chapters == 2 && overviews == 2)
        #expect(overview.tldr == "芯片供应增加")
    }

    @Test func summaryGivesUpAfterTwoCutOffReplies() async throws {
        let edition = try PodcastEdition(body:"芯片供应增加。")
        var calls = 0
        await #expect(throws:ModelConnection.Truncated.self) {
            _ = try await edition.recap(progress:{_ in}) { _,_ in calls += 1; throw ModelConnection.Truncated() }
        }
        #expect(calls == 2)
    }

    @Test func cutOffTranslationBatchIsSplit() async throws {
        let edition = try PodcastEdition(body:"First.\n\nSecond.")
        let lines = try await edition.translations(store:nil,progress:{_ in}) { task,part in
            let batch = try JSONDecoder().decode([String:String].self,from:Data(part.utf8))
            if batch.count > 1 { throw ModelConnection.Truncated() }
            return try await Self.mock(task,part)
        }
        #expect(lines == ["译文 First.","译文 Second."])
    }

    @Test func anEpisodeReplyHasRoomForReasoningAndTimeToArrive() throws {
        for provider in [ModelService.router, .claude] {
            let request = try ModelConnection(provider:provider,model:"sample",podcast:true)
                .episodeRequest("整理", token:"synthetic")
            let body = try #require(request.httpBody)
            let payload = try #require(try JSONSerialization.jsonObject(with:body) as? [String:Any])
            #expect(payload["max_tokens"] as? Int == 16000)
            #expect(request.timeoutInterval == 240)
        }
    }

    @Test func modelReplyIsCheckedBeforeItIsRead() throws {
        let cut = Data(#"{"choices":[{"finish_reason":"length","message":{"content":""}}]}"#.utf8)
        #expect(throws:ModelConnection.Truncated.self) { try ModelConnection.jsonReply(cut,provider:.router) }
        let claude = Data(#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"{"}]}"#.utf8)
        #expect(throws:ModelConnection.Truncated.self) { try ModelConnection.jsonReply(claude,provider:.claude) }
        let wrapped = Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"结果如下：{\"text\":\"好\"}"}}]}"#.utf8)
        #expect(try ModelConnection.jsonReply(wrapped,provider:.router) == #"{"text":"好"}"#)
    }

    @Test func resumeAfterBadBatch() async throws {
        let edition = try PodcastEdition(body:"A.\n\nB.")
        let loc = try LibraryLocation(WorkflowTests().root())
        let store = TranslationStore(root:try WorkflowTests().root(),location:loc,path:"one.md",model:"fixture",parts:edition.source)
        try store.save(.init(id:0,original:"A.",translation:"第一段"))
        let lines = try await edition.translations(store:store,progress:{_ in}) { _,text in
            #expect(!text.contains("A."))
            return #"{"1":"第二段"}"#
        }
        #expect(lines == ["第一段","第二段"])
    }
}

import AppKit
import SwiftUI
import WebKit

extension PodcastEditionTests {
    @MainActor static func checkReader(_ library:LocalLibrary, count:Int) async throws {
        _ = NSApplication.shared
        let article = try #require(library.articles.first)
        let prefs = try #require(UserDefaults(suiteName:testSuite("PodcastTest."+UUID().uuidString)))
        let ws = Workspace(local:library, defaults:prefs)
        ws.open(article)
        let reader = RichArticle(workspace:ws,article:article,library:library,style:.init(),green:false,night:false,jump:nil,
                                 pdf:.constant(nil),external:.constant(nil),failed:.constant(false))
        let c = reader.makeCoordinator()
        let web = c.makeView()
        web.frame = NSRect(x:0,y:0,width:820,height:580)
        let window = NSWindow(contentRect:web.frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { RichArticle.dismantleNSView(web,coordinator:c); window.close() }
        for _ in 0..<400 {
            if c.loaded { break }
            try await Task.sleep(for:.milliseconds(25))
        }
        try #require(c.loaded)
        let opened = try await web.evaluateJavaScript("""
        (() => {
          const summary = document.querySelector('[data-edition="note"]')
          const speech = document.querySelector('[data-edition="speech"]')
          if (!speech || summary?.getAttribute('aria-pressed') !== 'true') return false
          speech.click()
          return true
        })()
        """) as? Bool
        try #require(opened == true)
        for _ in 0..<100 where ws.bilingualArticleID != article.id {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ws.bilingualArticleID == article.id)
        let result = try await web.evaluateJavaScript("""
        (()=>{
          const english=[...document.querySelectorAll('.original-en')], chinese=[...document.querySelectorAll('.translated-zh')]
          const shown=e=>!!e.getClientRects().length
          if(english.length!==\(count) || chinese.length!==\(count)) return 'pairs '+english.length+' '+chinese.length
          for(const lang of ['zh','en','both']) {
            setLanguage(lang)
            if(!english.every(e=>shown(e)===(lang!=='zh')) || !chinese.every(e=>shown(e)===(lang!=='en'))) return lang
            if([...document.querySelectorAll('h2')].some(e=>shown(e)&&e.textContent.trim()==='单集小结'))return 'summary overlap'
          }
          if(document.querySelector('[data-edition="transcript"],#legacy-source')) return 'extra source tab'
          document.querySelector('[data-edition="note"]').click()
          if(![...document.querySelectorAll('h2')].some(e=>shown(e)&&e.textContent.trim()==='单集小结'))return 'summary'
          if(english.some(shown) || chinese.some(shown)) return 'speech overlap'
          return 'ok'
        })()
        """) as? String
        try #require(result == "ok")
    }

    @Test func podcastLanguageModes() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let body = (1...8).map { "Question \($0)?\n\n> 问题 \($0)？" }.joined(separator:"\n\n")
        try LibraryWriter.write(location,path:"Spark/播客/test.md",text:"# Test\n\n## 单集小结\n\n测试\n\n## 整理稿\n\n"+body)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        try await Self.checkReader(library,count:8)
    }
}

extension PodcastEditionTests {
    @Test func timestampsAreSourced() throws {
        let a = String(repeating:"Word ",count:1800)
        let b = String(repeating:"Second ",count:300)
        let timing = CaptionTimeline(lines:[a,b],seconds:[3,141],duration:190)
        #expect(timing.starts([a,b]) == [3,141])
        #expect(timing.starts([a,"unrelated"]) == [])
        #expect(CaptionTimeline.time("01:02:03.001") == 3723)
        let text = "---\nkind: \"播客\"\nspark_summary: pending\nspark_subtitles: true\nurl: \"https://youtu.be/V0000000000\"\n" + timing.metadata([a,b]) + "---\n\n# Test\n\n## 内容摘要（原文摘录）\n\n- Keep ==this==\n\n## 整理稿\n\n" + a + "\n\n" + b
        let draft = try EpisodeDraft(text)
        #expect(draft.duration == 190)
        #expect(draft.links.last == "[2:21](https://www.youtube.com/watch?v=V0000000000&t=141s)")
        let doc = try PodcastEdition(body:draft.transcript)
        let summary = PodcastEdition.Overview(tldr:"小结",guests:[],topics:[],points:["要点"],views:["观点"],predictions:nil)
        let result = try doc.document(original:text,overview:summary,sections:[.init(title:"甲",points:["一"]),.init(title:"乙",points:["二"])],translations:["译一","译二"])
        #expect(result.contains("Keep ==this==") && result.contains("&t=141s) 乙"))
    }
}

extension PodcastEditionTests {
    @Test func translatedButUnorganizedEpisodeCanStillBeOrganized() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let path = "Spark/播客/test.md"
        let captions = "Alex: We supply chips.\n\nBob: Costs are falling."
        let original = "---\nkind: \"播客\"\nspark_summary: pending\nspark_subtitles: true\nspark_transcript_sha256: "
            + LibraryWriter.hash(captions) + "\n---\n\n# Test\n\n## 内容摘要（原文摘录）\n\n- Old\n\n## 整理稿\n\n"
            + "Alex: We supply chips.\n\n> 旧译一\n\nBob: Costs are falling.\n\n> 旧译二\n"
        try LibraryWriter.write(loc,path:path,text:original)
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",podcastPrompt:Self.mock)
        let done = try LibraryWriter.latest(loc,path:path)
        #expect(done.contains("spark_summary: complete") && !done.contains("旧译"))
        #expect(done.contains("Alex: We supply chips.\n\n> 译文 Alex: We supply chips."))
    }
}
