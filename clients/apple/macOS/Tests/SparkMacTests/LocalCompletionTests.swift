import Testing
import Foundation
@testable import SparkMac

struct LocalCompletionTests {
    @Test func reopenTranslation() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let other = try LibraryLocation(WorkflowTests().root())
        let root = try WorkflowTests().root()
        let notes = EpisodeNotes(String(repeating:"A line of testimony. ",count:200))
        func store(_ target:LibraryLocation, _ model:String) -> TranslationStore {
            TranslationStore(root:root,location:target,path:"episode.md",model:model,notes:notes)
        }
        let original = store(loc,"a")
        try original.save(.init(id:0,original:original.parts[0],translation:"第一段"))
        #expect(try store(loc,"a").restore().first?.translation == "第一段")
        let revised = EpisodeNotes(String(repeating:"A line of testimony. ",count:200)+"An edit.")
        let updated = TranslationStore(root:root,location:loc,path:"episode.md",model:"a",notes:revised)
        #expect(updated.parts[0] == original.parts[0])
        #expect(try updated.restore().isEmpty)
        let files = try #require(FileManager.default.enumerator(at:root,includingPropertiesForKeys:nil))
        let part = try #require(files.compactMap{$0 as? URL}.first{$0.pathExtension=="txt"})
        try Data("broken".utf8).write(to:part)
        #expect(try original.restore().isEmpty)
        try original.save(.init(id:0,original:original.parts[0],translation:"恢复"))
        #expect(try original.restore().first?.translation == "恢复")
        #expect(try store(loc,"b").restore().isEmpty)
        #expect(try store(other,"a").restore().isEmpty)
        let changed = TranslationStore(root:root,location:loc,path:"episode.md",model:"a",notes:EpisodeNotes("Changed."))
        #expect(try changed.restore().isEmpty)
        #expect(throws:LibraryIssue.self) {try original.save(.init(id:0,original:"wrong",translation:"错误"))}
    }

    @Test func anonymousTurns() throws {
        let input = #"{"text":"aaa","speaker_segments":[{"start":2,"end":3,"speaker":"A","text":"三"},{"start":0,"end":1,"speaker":"A","text":"一"},{"start":1,"end":2,"speaker":"B","text":"二"}]}"#
        let doc = try JSONDecoder().decode(SpeakerTranscript.self,from:Data(input.utf8))
        let turns = try SpeakerTranscript.render(doc.speaker_segments ?? [])
        #expect(turns == "发言人 1　一\n\n发言人 2　二\n\n发言人 1　三")
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_STEREO_TEST"] != nil))
    func splitChannels() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_STEREO_TEST"])
        let text = try await Transcription.recognize(URL(fileURLWithPath:path),mode:.channels)
        #expect(text.contains("发言人 1") && text.contains("发言人 2"))
        #expect(text.lowercased().components(separatedBy:"library").count >= 3)
    }
}
