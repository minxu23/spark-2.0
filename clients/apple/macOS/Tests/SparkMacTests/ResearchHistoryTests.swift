import Foundation
import Testing
import SparkCore
@testable import SparkMac

struct ResearchHistoryTests {
    @Test func publicSearchOnlyUsesExplicitQuery() throws {
        let query = "power & grid"
        let request = try ResearchReference.search(query)
        #expect(request.url?.host == "api.openalex.org")
        #expect(URLComponents(url:try #require(request.url),resolvingAgainstBaseURL:false)?.queryItems?.first?.value == query)
        #expect(request.httpBody == nil)
        #expect(throws:ResearchFailure.self) { try ResearchReference.search(" ") }
        let raw = #"{"results":[{"id":"https://openalex.org/W123","title":"Test","publication_year":2025,"abstract_inverted_index":{"interconnection":[1,3],"illustrative":[0,2]}},{"id":"https://bad.example/W123","title":"bad","abstract_inverted_index":{"interconnection":[0,1,2,3]}}]}"#
        let result = try ResearchReference.parse(Data(raw.utf8))
        #expect(result.count == 1)
        #expect(result.first?.abstract == "illustrative interconnection illustrative interconnection")
    }
    @Test func predictionsDoNotBecomeObservedFacts() {
        let c = ResearchArchive.Claim(id:"C1.1",chapter:"电网",paragraph:"【事实】预计增至 950 TWh [E2][E2]",pending:false)
        #expect(c.needsReview && c.kind == .hypothesis && c.citations == [2])
        let opinion = ResearchArchive.Claim(id:"C1.2",chapter:"容量",paragraph:"【观点】仍需查证 [E3]",pending:false)
        #expect(opinion.kind == .opinion && !opinion.needsReview)
    }
    @Test func laterObservationsAndLowerBoundsCannotOverwriteFacts() throws {
        let c = ResearchArchive.Claim(id:"C1",chapter:"容量",paragraph:"【事实】2025 年披露了容量 [E1]",pending:false)
        let o = ResearchArchive.Claim(id:"C2",chapter:"容量",paragraph:"【观点】关注交付 [E2]",pending:false)
        var note = ResearchArchive(question:"容量",markdown:"v1",claims:[c,o],baseline:[])
        let quote = "2026: more than 1.7 GW and more than 4.6 GW"
        let raw = #"[{"claim":"C1","effect":"overturns","quote":"2026: more than 1.7 GW","reason":"数据更新","proposed":"替换"},{"claim":"C2","effect":"supports","quote":"more than 1.7 GW and more than 4.6 GW","reason":"差额是2.9 GW","proposed":"交付不足"}]"#
        try note.record(raw,selected:[c,o],passage:quote,key:"latest",title:"q3",model:"local")
        #expect(note.reviews.first?.changes.map(\.effect) == [.differentPeriod,.insufficient])
        #expect(note.reviews.first?.changes.allSatisfy { $0.proposed.isEmpty } == true)
    }

    @Test func calibrationIsLocalVersionedAndBoundToQuotes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:dir) }
        let c = ResearchArchive.Claim(id:"C1.1",chapter:"电网",paragraph:"【假设】电网无法扩容 [E1]",pending:false)
        var note = ResearchArchive(question:"供电",markdown:"原判断",claims:[c],baseline:["old"])
        #expect(!note.unseen("old"))
        #expect(note.matches("电网动态增容").first?.id == c.id)
        #expect(note.matches("天气").isEmpty)
        let raw = #"[{"claim":"C1.1","effect":"weakens","quote":"电网可扩容","reason":"有条件","proposed":"需核实条件"}]"#
        for wrong in [raw.replacingOccurrences(of:"C1.1",with:"C1.2"),raw.replacingOccurrences(of:"电网可扩容",with:"不存在")] {
            #expect(throws:ResearchFailure.self) { try note.record(wrong,selected:[c],passage:"电网可扩容",key:"new",title:"补充",model:"本地") }
        }
        try note.record(raw,selected:[c],passage:"电网可扩容",key:"new",title:"补充",model:"本地")
        try note.save(in:dir)
        let saved = try #require(ResearchArchive.load(in:dir).first)
        #expect(!saved.unseen("new") && saved.markdown == "原判断")
        #expect(saved.reviews.first?.changes.first?.effect == .weakens)
        #expect(ResearchArchive.fingerprint("A",["a","b"]) != ResearchArchive.fingerprint("A",["ab"]))
    }
}
