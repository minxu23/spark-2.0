import Testing
import Foundation
@testable import SparkMac

struct SpeakerMarksTests {
    static let article = "---\nkind: \"播客\"\n---\n\n# Test\n\n## 单集小结\n\n**结论**\n\n## 整理稿\n\nWe supply chips.\n\n> 我们供应芯片。\n\nThey are cheap.\n\n> 很便宜。\n\nCosts are falling.\n\n> 成本在下降。\n"

    @Test func namesStandWhereTheSpeakerChanges() async throws {
        let marked = try await SpeakerMarks.added(to:Self.article) { _,_,_ in "1: Alex\n2: Alex\n3: Bob" }
        #expect(marked == Self.article
            .replacingOccurrences(of:"We supply",with:"**Alex**：We supply").replacingOccurrences(of:"> 我们",with:"> **Alex**：我们")
            .replacingOccurrences(of:"Costs are",with:"**Bob**：Costs are").replacingOccurrences(of:"> 成本",with:"> **Bob**：成本"))
    }

    @Test func nothingChangesWhenTheSpeakersCannotBeTold() async throws {
        let marked = try await SpeakerMarks.added(to:Self.article) { _,_,_ in "抱歉，我无法判断。" }
        #expect(marked == Self.article)
        #expect(SpeakerMarks.marked(Self.article,speakers:["Alex"]) == Self.article)
    }

    @Test func organizingAPodcastKeepsItsFormAndNamesTheSpeakers() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let path = "Spark/播客/test.md"
        let original = "---\nkind: \"播客\"\nspark_summary: pending\nspark_subtitles: true\ntldr: \"Old\"\n---\n\n# Test\n\n## 内容摘要（原文摘录）\n\n- Old\n\n## 整理稿\n\nWe supply chips.\n\nCosts are falling.\n"
        try LibraryWriter.write(loc,path:path,text:original)
        let library = try await SparkMac.LocalLibrary.load(SparkMac.LocalLibrary.scan(loc))
        try await EpisodeWriter.completeSummary(library:library,path:path,original:original,model:"fixture",
            podcastPrompt:PodcastEditionTests.mock,speakerAsk:{ _,_,_ in "1: Alex\n2: Bob" })
        let text = try LibraryWriter.latest(loc,path:path)
        #expect(text.contains("### 本期要点") && text.contains("### 分段"))
        #expect(text.contains("**Alex**：We supply chips.\n\n> **Alex**：译文 We supply chips."))
        #expect(text.contains("**Bob**：Costs are falling."))
    }
}
