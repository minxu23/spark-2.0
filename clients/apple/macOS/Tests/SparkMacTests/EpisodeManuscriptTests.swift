import Testing
import Foundation
import os
import SparkMobile
@testable import SparkMac

struct EpisodeManuscriptTests {
    static let captions = "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nwe um we supply chips.\n\n00:00:05.000 --> 00:00:09.000\nCosts are falling.\n"
    static let body = "we um we supply chips.\n\nCosts are falling."

    static func answer(_ prompt:String) -> String {
        if prompt.contains("标注每一段发言") { return "1: Alex" }
        if prompt.contains("TLDR:") { return "TLDR: 芯片供应增加\n嘉宾: Alex\n话题: 芯片, 成本\n\n## 本期要点\n- 供应持续增加" }
        if prompt.contains("你是专业译者") { return "[1] ## 供应\n[2] **Alex**：我们供应芯片。成本在下降。" }
        return "## Supply\n\n**Alex**: We supply chips. Costs are falling."
    }

    private func episode(_ text:String = body) async throws -> (LibraryLocation,SparkMac.LocalLibrary,String,String) {
        let loc = try LibraryLocation(WorkflowTests().root())
        let path = "Spark/播客/test.md"
        let attachment = try EpisodeTranscript(OfflineCapture.Asset(data:Data(Self.captions.utf8),ext:"vtt",episodeTranscript:true))
        let original = "---\nkind: \"播客\"\nspark_summary: pending\nspark_subtitles: true\nspark_transcript: \"\(attachment.link)\"\ntldr: \"- Old\"\n---\n\n# Test\n\n## 内容摘要（原文摘录）\n\n- Old\n\n## 整理稿\n\n" + text + "\n"
        try LibraryWriter.write(loc,path:path,text:original)
        let file = loc.folder.appendingPathComponent("Spark/播客/" + attachment.link)
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(Self.captions.utf8).write(to:file)
        return (loc,try await SparkMac.LocalLibrary.load(SparkMac.LocalLibrary.scan(loc)),path,original)
    }

    /// Collection stores the captions after the library was scanned.
    @Test func captionsStoredAfterTheScanAreRead() async throws {
        let (loc,_,path,original) = try await episode()
        let link = try #require(TranscriptEvidence.reference(original))
        let file = loc.folder.appendingPathComponent("Spark/播客/" + link)
        try FileManager.default.removeItem(at:file)
        let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
        try Data(Self.captions.utf8).write(to:file)
        #expect(EpisodeManuscript.paragraphs(try EpisodeDraft(original),original:original,path:path,library:library) != nil)
    }

    @Test func aRefusalIsNotASummary() async throws {
        let (loc,library,path,original) = try await episode()
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",
                manuscriptAsk:{ prompt,_,_ in prompt.contains("TLDR:") ? "抱歉，我无法处理这段内容。" : Self.answer(prompt) })
        }
        #expect(try LibraryWriter.latest(loc,path:path) == original)
    }

    @Test func speakersSummaryAndEditedManuscript() async throws {
        let (loc,library,path,original) = try await episode()
        try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",
            manuscriptAsk:{ prompt,_,_ in Self.answer(prompt) })
        let text = try LibraryWriter.latest(loc,path:path)
        #expect(text.contains("spark_summary: complete\nspark_edition: podcast-v1"))
        #expect(text.contains("## 单集小结\n\n**芯片供应增加**") && text.contains("嘉宾：Alex"))
        // Headings of the model stay inside their part.
        #expect(text.contains("### 本期要点") && text.contains("### Supply"))
        #expect(text.contains("**Alex**: We supply chips. Costs are falling.\n\n> "))
        #expect(text.contains("## 原文摘录\n") && !text.contains("we um we"))
        let link = try #require(TranscriptEvidence.reference(original))
        #expect(try String(contentsOf:loc.folder.appendingPathComponent("Spark/播客/" + link),encoding:.utf8) == Self.captions)
    }

    @Test func editedTextKeepsTheShorterSteps() async throws {
        let (loc,library,path,original) = try await episode("My own notes.\n\nCosts are falling.")
        try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",
            podcastPrompt:PodcastEditionTests.mock,manuscriptAsk:{ _,_,_ in Issue.record("The captions are not this text"); return "" })
        #expect(try LibraryWriter.latest(loc,path:path).contains("My own notes."))
    }

    @Test func tryingAgainAsksOnlyForWhatIsMissing() async throws {
        let (loc,library,path,original) = try await episode()
        let root = try WorkflowTests().root()
        let asked = OSAllocatedUnfairLock(initialState:[String]())
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",translationRoot:root,
                manuscriptAsk:{ prompt,_,_ in
                    asked.withLock { $0.append(prompt) }
                    if prompt.contains("你是文字编辑") { throw URLError(.timedOut) }
                    return Self.answer(prompt)
                })
        }
        #expect(try LibraryWriter.latest(loc,path:path) == original)
        let first = asked.withLock { let all = $0; $0 = []; return all }
        try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",translationRoot:root,
            manuscriptAsk:{ prompt,_,_ in asked.withLock { $0.append(prompt) }; return Self.answer(prompt) })
        let second = asked.withLock { $0 }
        #expect(first.count == 3 && second.count == 2)
        #expect(!second.contains { $0.contains("TLDR:") })
    }
}

struct FeedBodyCodeTests {
    @Test func scriptsAndStylesAreNoText() throws {
        let xml = "<rss><channel><item><title>T</title><link>https://example.org/a</link><description><![CDATA[<p>Before.</p><style>p{}</style><script type=\"text/javascript\">if (a == b) { draw() }</script><noscript>Enable it</noscript><p>After.</p>]]></description></item></channel></rss>"
        let body = try #require(try FeedParser().parse(Data(xml.utf8)).first).body
        #expect(body.contains("Before.") && body.contains("After."))
        #expect(!body.contains("==") && !body.contains("draw") && !body.contains("p{}") && !body.contains("Enable"))
    }
}
