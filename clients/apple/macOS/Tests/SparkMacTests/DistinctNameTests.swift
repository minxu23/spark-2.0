import Foundation
import Testing
@testable import SparkMac

@Suite struct DistinctNameTests {
    private let morning = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 9, minute: 5, second: 7))!

    @Test func aTakenNameIsToldApartBySourceTimeAndAMarkButNeverByANumber() {
        let names = DistinctName.candidates("剪藏/2027/20270102_同一标题", source: "示例（周刊）", time: morning, identity: "https://a.example.invalid")
        #expect(Array(names.prefix(4)) == ["剪藏/2027/20270102_同一标题.md", "剪藏/2027/20270102_同一标题（示例 周刊）.md",
                                           "剪藏/2027/20270102_同一标题（0905）.md", "剪藏/2027/20270102_同一标题（090507）.md"])
        #expect(names.count == 5 && names[4].wholeMatch(of: /剪藏\/2027\/20270102_同一标题（[0-9a-f]{8}）\.md/) != nil)
        #expect(names.allSatisfy { !$0.contains(/_[0-9]{1,3}\.md/) })
        // A day without hours says nothing, and neither does a source that the folder or the title already says.
        let midnight = Calendar(identifier: .gregorian).startOfDay(for: morning)
        #expect(DistinctName.candidates("播客/示例节目/20270102_题", source: "示例节目", time: midnight, identity: "x").count == 2)
    }

    @Test func namesOfBothKindsAreRecognizedAndOthersAreNot() {
        for file in ["20270102_题.md", "20270102_题_2.md", "20270102_题（来源）.md", "20270102_题（0905）.md"] {
            #expect(DistinctName.matches(file, stem: "20270102_题"), "\(file)")
        }
        for file in ["20270102_题目.md", "20270102_题_2026.md", "20270102_题 2.md", "20270102_题.txt"] {
            #expect(!DistinctName.matches(file, stem: "20270102_题"), "\(file)")
        }
    }

    @Test func aNameAtTheLimitStillFitsItsMark() {
        let long = "20270102_" + String(repeating: "长", count: 100)
        let names = DistinctName.candidates(long, time: morning, identity: "x")
        #expect(names.allSatisfy { $0.utf8.count <= 255 && $0.hasSuffix(".md") })
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { DistinctName.matches($0, stem: long) })
    }
}
