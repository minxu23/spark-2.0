import Foundation
import XCTest
@testable import SparkMobile

final class StudyCitationVersionTests: XCTestCase {
    private func decision(_ action: StudyDecision.Action, claim: String = "A", citations: [Int]? = nil) -> StudyDecision {
        StudyDecision(id: UUID(), date: Date(), claim: claim, action: action,
                      text: "Judgment", reason: "Review", due: nil, citations: citations)
    }

    func testOnlyRevisionsOfTheSameClaimChangeEvidence() {
        let original = [1, 2, 3]
        var records = [decision(.keep), decision(.revise, claim: "B", citations: [2])]
        func current(_ claim: String) -> [Int]? {
            StudyDecision.currentCitations(for: claim, original: original, decisions: records)
        }
        XCTAssertEqual(current("A"), original)
        records.append(decision(.revise, citations: [1, 3]))
        for action in [StudyDecision.Action.keep, .tomorrow, .week, .evidence, .valid, .uncertain, .rejected] {
            records.append(decision(action))
            XCTAssertEqual(current("A"), [1, 3])
        }
        XCTAssertEqual(current("B"), [2])
        XCTAssertEqual(StudyDecision.revisionCitations(original: original, current: current("A"), toggled: []), [1, 3])
        XCTAssertEqual(StudyDecision.revisionCitations(original: original, current: current("A"), toggled: [1, 2]), [2, 3])
    }

    func testRestoreAppendsTheChosenSnapshotAndSeedsTheNextRevision() {
        let original = [1, 2, 3]
        let versionTwo = decision(.revise, citations: [3])
        var records = [versionTwo, decision(.revise, citations: [1]), decision(.revise, citations: versionTwo.citations)]
        records.append(decision(.week))
        let restored = StudyDecision.currentCitations(for: "A", original: original, decisions: records)
        XCTAssertEqual(restored, [3])
        XCTAssertEqual(StudyDecision.revisionCitations(original: original, current: restored, toggled: []), [3])
        records.append(decision(.revise, citations: original))
        XCTAssertEqual(StudyDecision.currentCitations(for: "A", original: original, decisions: records), original)
    }

    func testLegacyAndEmptySnapshotsNeverRepopulateEvidence() {
        let original = [1, 2]
        var records = [decision(.revise, citations: [1]), decision(.revise), decision(.keep)]
        let legacy = StudyDecision.currentCitations(for: "A", original: original, decisions: records)
        XCTAssertNil(legacy)
        XCTAssertEqual(StudyDecision.revisionCitations(original: original, current: legacy, toggled: []), [])
        XCTAssertEqual(StudyDecision.revisionCitations(original: original, current: legacy, toggled: [2]), [2])
        records.append(decision(.revise, citations: []))
        let empty = StudyDecision.currentCitations(for: "A", original: original, decisions: records)
        XCTAssertEqual(empty, [])
        XCTAssertEqual(StudyDecision.revisionCitations(original: original, current: empty, toggled: []), [])
        XCTAssertEqual(StudyDecision.revisionCitations(original: original, current: [1], toggled: [1]), [])
    }
}
