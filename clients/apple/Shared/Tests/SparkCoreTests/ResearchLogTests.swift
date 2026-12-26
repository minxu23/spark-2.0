import Foundation
@testable import SparkCore
import Testing

struct ResearchLogTests {
    private func line(_ id: String, _ at: Int = 1) -> Data { Data(#"{"version":1,"id":"\#(id)","at":\#(at),"items":[]}"#.utf8) }

    @Test func onlyWhatIsLackingIsAdded() throws {
        let old = line("a") + Data("\n{半行".utf8)
        let new = try #require(ResearchLog.merge(old, [line("a", 2), line("b"), Data("垃圾".utf8)], replacing: false))
        #expect(new == line("a") + Data("\n{半行\n".utf8) + line("b") + Data("\n".utf8))
        #expect(ResearchLog.merge(new, [line("b")], replacing: false) == nil)
        #expect(ResearchLog.lines(new).map(\.id) == ["a", "b"])
    }

    @Test func aLineThatWasRewrittenTakesTheOldOnesPlace() throws {
        let new = try #require(ResearchLog.merge(line("a") + Data("\n".utf8), [line("a", 2)], replacing: true))
        #expect(new == line("a", 2) + Data("\n".utf8) && ResearchLog.mark(line("a")) != ResearchLog.mark(line("a", 2)))
    }
}
