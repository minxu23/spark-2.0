import Testing
import Foundation
@testable import SparkMac

struct PodcastArchiveRegressionTests {
    @Test func modelReceivesParagraphsInReadingOrder() async throws {
        let inputs = (1...12).map { "Line \"\\ \($0)." }
        let edition = try PodcastEdition(body:inputs.joined(separator:"\n\n"))
        let translations = try await edition.translations(store:nil,progress:{_ in}) { _, text in
            let pairs = try JSONDecoder().decode([String:String].self,from:Data(text.utf8))
            #expect(pairs.count == inputs.count)
            var cursor = text.startIndex
            for (index,line) in inputs.enumerated() {
                let key = String(index+1)
                #expect(pairs[key] == line)
                let match = try #require(text.range(of:"\"\(key)\":",range:cursor..<text.endIndex))
                cursor = match.upperBound
            }
            let output = pairs.mapValues { "译文" + $0 }
            return String(decoding:try JSONEncoder().encode(output),as:UTF8.self)
        }
        #expect(translations == inputs.map { "译文" + $0 })
    }

    @Test func isolatedNameIsPreservedWithoutAcceptingUntranslatedSentences() async throws {
        let edition = try PodcastEdition(body:"X Park.")
        let lines = try await edition.translations(store:nil,progress:{_ in}) { _,_ in
            #"{"1":"X Park."}"#
        }
        #expect(lines == ["原话为「X Park.」"])
        let mixed = try PodcastEdition(body:"J. Smith\n\nWelcome.")
        let names = try await mixed.translations(store:nil,progress:{_ in}) { _,_ in
            #"{"1":"约翰","2":"欢迎。"}"#
        }
        #expect(names == ["原话为「J. Smith」","欢迎。"])
        let sentence = try PodcastEdition(body:"I think.")
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await sentence.translations(store:nil,progress:{_ in}) { _,_ in
                #"{"1":"I think."}"#
            }
        }
    }

    @Test func topicsAreUniqueAndBounded() {
        let summary = PodcastEdition.Overview(tldr:"摘要",guests:[],
            topics:[" AI ","ai","","机器人","控制","训练","推理","迁移","测试"],points:[],views:[],predictions:nil)
        #expect(summary.displayTopics == ["AI","机器人","控制","训练","推理","迁移"])
    }

    @Test func leadUsesWholeShortAlternative() throws {
        let full = String(repeating:"甲",count:40)
        var summary = PodcastEdition.Overview(tldr:full,guests:[],topics:[],points:[],views:[],predictions:nil)
        try summary.selectLead()
        #expect(summary.tldr == full)
        summary.tldr += "。"
        #expect(throws: LibraryWriter.Failure.self) { try summary.selectLead() }
        summary.shortTldr = "符合条件时才成立。"
        try summary.selectLead()
        #expect(summary.tldr == "符合条件时才成立。")
    }

    @Test func longChineseTitleReservesSpaceForCollisionSuffix() {
        let title = String(repeating:"中",count:81)
        let stem = LibraryWriter.datedArchiveStem(title,day:"20261219",category:"播客")
        #expect(stem == "20261219_" + title.prefix(80))
        #expect((stem + "_10.md").utf8.count == 255)
        #expect(LibraryWriter.datedArchiveStem(title,day:"20261219") == "20261219_" + title.prefix(60))
    }

    @Test func oldSixtyCharacterStemIsStillRecognized() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let feed = Subscription(title:"TED",kind:"播客",url:URL(string:"https://www.youtube.com/@TED")!,format:"youtube")
        let name = String(repeating:"a",count:82)
        let day = "20261219"
        let key = "yt:video:Bl4Q2XecJsA"
        let first = feed.archivePlacement(lib,title:name,published:day,identity:key)
        #expect(first.path.hasSuffix(day+"_"+String(name.prefix(80))+".md"))
        let prior = lib.prefix+"播客/TED/"+day+"_"+String(name.prefix(60))+".md"
        try LibraryWriter.write(loc,path:prior,text:"---\nspark_video: Bl4Q2XecJsA\n---\n\n# Saved")
        let retry = feed.archivePlacement(lib,title:name,published:day,identity:key)
        #expect(retry.existing && retry.path == prior)
    }

    @Test func episodeTitleIsAvailableForLocalNameChecks() throws {
        let titles = [
            (#""Brenen Blair | \"TED\"""#, #"Brenen Blair | "TED""#),
            ("Brenen Blair | TED # legacy comment", "Brenen Blair | TED"),
            ("'Brenen Blair''s Talk #1' # legacy comment", "Brenen Blair's Talk #1")
        ]
        let invalid = ["", "null", "[]", "{name: Brenen Blair}", "- Brenen Blair", ">-", "|",
                       "name: Brenen Blair", "*title", "&title Brenen Blair", "!!str Brenen Blair",
                       "\"Unclosed", "'Unclosed", "'Unescaped apostrophe's'"]
        for (value, expected) in titles + invalid.map({ ($0, "") }) {
            let raw = """
            ---
            spark_summary: pending
            spark_subtitles: true
            title: \(value)
            ---

            # Episode

            ## 内容摘要（原文摘录）
            - Text

            ## 整理稿
            Brennan Blair.
            """
            let hint = try EpisodeDraft(raw).titleHint
            if expected.isEmpty {
                #expect(hint.isEmpty, "\(value)")
            } else {
                #expect(hint.hasSuffix("标题为「\(expected)」。"), "\(value)")
            }
        }
    }
}
