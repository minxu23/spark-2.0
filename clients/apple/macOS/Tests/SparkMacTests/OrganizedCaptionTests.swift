import Foundation
import Testing
@testable import SparkMac

struct OrganizedCaptionTests {
  @Test func migratedQualityWarningsSurviveWithoutCreatingManualQuestions() {
    let path = "播客/Example/test.md"
    var a = Article(id: "local:" + path, kind: "播客", source: "Test", title: "Example",
                    summary: "", sections: ["摘要和整理稿"])
    let raw = "---\n体检说明: [\"节目简介截断\", \"同场单人演讲存在不同署名\"]\n---\n\n# Example"
    a.documents = [.init(path: path, markdown: raw)]
    a.originals[path] = raw
    var src = ResearchInspection()
    src.observe(a)
    #expect(src.problems[a.id] == [.shortDescription])
  }

  @Test func onlyFlatOrDedicatedSubtitlesAreEligible() {
    let name = String(repeating: "a", count: 64) + ".spark.txt"
    for folder in ["attachments/", "attachments/subtitles/"] {
      let path = folder + name
      let source = "---\nspark_transcript: \"\(path)\"\n---\n\n# A"
      #expect(TranscriptEvidence.reference(source) == path)
      #expect(TranscriptEvidence.permitted("会议/场次/" + path))
    }
    for folder in ["subtitles/", "attachments/images/", "attachments/subtitles/sub/", "attachments/../subtitles/"] {
      let path = folder + name
      #expect(TranscriptEvidence.reference("---\nspark_transcript: \"\(path)\"\n---\n") == nil)
      #expect(!TranscriptEvidence.permitted(path))
    }
    #expect(!TranscriptEvidence.permitted("attachments/subtitles/notes.txt"))
  }
}
