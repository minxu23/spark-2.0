import Foundation
import Testing
@testable import SparkMac

struct ReviewReportExcerptTests {
    @Test func preservesShortParagraphsAndSamplesLongSources() {
        #expect(ReviewReport.reportExcerpt([]) == "")
        #expect(ReviewReport.reportExcerpt(["甲", "乙"]) == "甲\n乙")
        let part = String(repeating: "例", count: 1850)
        #expect(ReviewReport.reportExcerpt([part]) == part)
        let sample = ReviewReport.reportExcerpt(["开头", part, "反证", part, "末尾"])
        #expect(sample.hasPrefix("开头") && sample.contains("反证") && sample.hasSuffix("末尾"))
        #expect(sample.replacingOccurrences(of: "\n[…节选间隔…]\n", with: "").count == 1850)
    }
}
