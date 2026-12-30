import Foundation
import Testing
@testable import SparkMac

struct BrainSectionRouteTests {
    @Test func methodAndBoundaryFoundUnderMatchingParent() async throws {
        var article = ResearchRetrievalTests().article("study","Turbine reliability","Overview")
        article.sections = [
            "# Turbine test", "## Production",
            String(repeating:"turbine production rate rose. ",count:12),
            "## Summary",String(repeating:"turbine production exceeded the prior records. ",count:8),
            "## Update",String(repeating:"turbine production output increased. ",count:9),
            "## Methods",String(repeating:"Both sites ran the same control. ",count:10),
            "## 局限",String(repeating:"停机期间的人工返工并未计入。",count:19),
            "# Unrelated", "## Failures", String(repeating:"This is unrelated. ",count:15)
        ]
        let index = try await ResearchIndex.build([article])
        let hit = try #require(try await index.search("turbine production",rerank:0).first)
        let windows = try ResearchRetrieval.windows(hit,query:"turbine production",questions:[],sectionRoutes:true)
        #expect(windows.count == 3)
        #expect(windows.contains { $0.text.contains("same control") })
        #expect(windows.contains { $0.text.contains("人工返工") })
        #expect(!windows.contains { $0.text.contains("unrelated") })
        let originals = try ResearchIndex.passages(article)
        #expect(windows.allSatisfy { originals.contains($0) })
    }
}
