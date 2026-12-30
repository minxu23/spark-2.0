import Testing
@testable import SparkCore

struct ResearchCoverageTests {
    @MainActor @Test func firstRoundCoversEachSourceBeforeRepeats() {
        let ids = [1,1,2,3,4,5,6,7]
        let sources = [1:1,2:1,3:1,4:2,5:2,6:3,7:1]
        let result = ResearchPipeline.interleaveSources(ids) { sources[$0]! }
        #expect(result == [1,4,6,2,5,3,7])
    }
}

extension ResearchCoverageTests {
    @MainActor @Test func correctionsRequireExactClaimAndKnownEvidence() throws {
        let corpus = try ResearchCorpus([.init(title:"sample",paragraphs:["one"])])
        let pipeline = ResearchPipeline(question:"test",corpus:corpus,limit:8)
        func read(_ text: String) throws -> [String] {
            try pipeline.correctionNotes(text,keys:["C1.1"],available:[1])
        }
        #expect(try read(#"[{"C":"C1.1","E":"E1","text":"revise"}]"#) == ["C1.1 E1 revise"])
        #expect(try read(#"[{"C_ID":"C1.1","E_IDs":["E1"],"Correction":"revise"}]"#) == ["C1.1 E1 revise"])
        #expect(try read(#"[{"C":"C1.1","E":"E1","action":"revise","reason":"check"}]"#) == ["C1.1 E1 check"])
        #expect(throws: ResearchFailure.self) { try read(#"[{"C":"C1.1","E":"E1","action":"revise"}]"#) }
        let batch = #"[{"C":"C1.1","E":"E1, E2","text":"compare"}]"#
        #expect(try pipeline.correctionNotes(batch,keys:["C1.1"],available:[1,2]) == ["C1.1 E1,E2 compare"])
        #expect(throws: ResearchFailure.self) { try read(batch) }
        let duplicate = #"[{"C":"C1.1","E":"E1","text":"a"},{"C":"C1.1","E":"E1","text":"b"}]"#
        #expect(throws: ResearchFailure.self) { try read(duplicate) }
        #expect(throws: ResearchFailure.self) { try read(#"["C1.10 E1"]"#) }
        #expect(throws: ResearchFailure.self) { try read(#"["C1.1 E17"]"#) }
        #expect(throws: ResearchFailure.self) { try read(#"[{"C":"C1.1","E":"E17","text":"revise"}]"#) }
    }
}
