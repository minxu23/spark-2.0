import Foundation
import Testing
@testable import SparkMobile

struct FeedShortsTests {
    private func kept(_ kind: String, _ old: String = "") throws -> Feed {
        let text = "{\"id\":\"11111111-1111-1111-1111-111111111111\",\"title\":\"甲\",\"kind\":\"\(kind)\",\"group\":\"\",\(old)\"address\":\"https://example.com\",\"added\":0,\"start\":0,\"seen\":[]}"
        return try JSONDecoder().decode(Feed.self, from: Data(text.utf8))
    }

    // What an older build wrote: false said nothing, true was chosen.
    @Test func aFeedOfBeforeTakesTheDefaultOfItsKind() throws {
        #expect(try kept("播客", "\"skipsShorts\":false,").leavesShorts && !kept("信息", "\"skipsShorts\":false,").leavesShorts)
        #expect(try !kept("会议", "\"skipsShorts\":false,").leavesShorts && kept("信息", "\"skipsShorts\":true,").leavesShorts)
        var feed = try kept("播客", "\"skipsShorts\":false,")
        feed.say(shorts: false)
        let again = try JSONDecoder().decode(Feed.self, from: JSONEncoder().encode(feed))
        #expect(!again.leavesShorts && again.saidShorts == false)
    }

    @Test func onlyWhatWasChosenTravels() {
        func row(_ skips: Bool, _ chosen: Bool?, _ kind: String = "播客") -> Bool? {
            MacShare.Feed(addresses: ["https://example.com"], title: "甲", kind: kind, group: "", skipsShorts: skips, shortsChosen: chosen).shorts
        }
        #expect(row(true, false) == nil && row(false, true) == false && row(true, true) == true)
        #expect(row(true, nil) == nil && row(false, nil) == nil && row(true, nil, "信息") == true)
    }
}
