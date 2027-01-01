import Foundation
import SparkCore
import Testing
@testable import SparkMac

struct ResearchFollowUpIndexTests {
    @Test func scopedIndexNeverRanksHiddenDocuments() async throws {
        func article(_ id:String,_ title:String,_ text:String) -> Article {
            var a = ResearchRetrievalTests().article(id,title,text)
            a.documents = [.init(path:"public/"+id+".md",markdown:text)]
            return a
        }
        let source = article("first","Turbine study","turbine blade control baseline failure sample")
        let replica = article("other","Controlled experiment","a turbine control failure shown in baseline work sample")
        let hidden = (1...24).map { n in
            article("unapproved\(n)","turbine control sample \(n)","turbine control failure baseline sample \(n)")
        }
        let index = try await ResearchIndex.build(hidden+[source,replica])
        let capability = try await index.followUp(snapshot:"unit",allowed:["first","other"],selected:["first"])
        let records = try await capability.search(.init(claim:"C1.1",topic:"turbine",text:"turbine blade control",gap:"failure baseline sample",documents:["first"]))
        #expect(records.contains { $0.document == "other" })
        #expect(records.allSatisfy { ["first","other"].contains($0.document) })
    }
}

