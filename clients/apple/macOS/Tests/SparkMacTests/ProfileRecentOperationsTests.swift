import Foundation
import Testing
@testable import SparkMac

struct ProfileRecentOperationsTests {
    @Test func readsStoredTagChangeWithoutUsingCurrentTags() throws {
        let json = #"""
        {
          "id": "01234567-89AB-CDEF-0123-456789ABCDEF",
          "date": 0,
          "action": "加标签 · 技术 · 待复核",
          "before": {"article": {"tags": ["原标签"], "folded": true}},
          "previousStars": {}
        }
        """#
        let change = try JSONDecoder().decode(Organization.Change.self, from: Data(json.utf8))
        #expect(ProfileOrganizationChange.items(for: change) == [
            .init(id: "article", before: "整理标签 · 原标签", after: "整理标签 · 原标签、技术 · 待复核")
        ])
    }

    @Test func showsFoldAndUnfoldOnTheStoredPriorState() {
        let fold = Organization.Change(action: "折叠", before: ["b": .init(), "a": .init()], previousStars: [:])
        #expect(ProfileOrganizationChange.items(for: fold) == [
            .init(id: "a", before: "未折叠", after: "已折叠"),
            .init(id: "b", before: "未折叠", after: "已折叠")
        ])

        let unfold = Organization.Change(action: "展开", before: ["a": .init(folded: true)], previousStars: [:])
        #expect(ProfileOrganizationChange.items(for: unfold) == [
            .init(id: "a", before: "已折叠", after: "未折叠")
        ])
    }

    @Test func showsStarChangesWithoutAnOrganizationEntry() {
        let change = Organization.Change(action: "星标", before: [:], previousStars: ["article": false])
        #expect(ProfileOrganizationChange.items(for: change) == [
            .init(id: "article", before: "未加星标", after: "已加星标")
        ])
    }

    @Test func retainsPriorStateWhenTheOutcomeCannotBeReconstructed() {
        let change = Organization.Change(action: "未知操作", before: ["article": .init()],
                                         previousStars: ["article": true])
        #expect(ProfileOrganizationChange.items(for: change) == [
            .init(id: "article", before: "未折叠；没有整理标签；已加星标", after: nil)
        ])
    }
}
