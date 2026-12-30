import SparkCore
import Testing
@testable import SparkMobile

@Suite struct RelatedTests {
    @Test func addressesDoNotConnectLinkOnlyClips() {
        for address in ["links.example.app", "links.example.app:8443", "links.example.test"] {
            let focus = Related.Text(id: "a", title: address + "/gardening", opening: "")
            let others = [
                Related.Text(id: "b", title: address + "/astronomy", opening: ""),
                Related.Text(id: "c", title: "Gardening", opening: "")
            ]
            #expect(Related.find(focus, others).isEmpty, "\(address)")
        }
    }

    @Test func remoteReasonsNeedSubstantiveEvidence() {
        for reason in ["links.example.app", "links.example.dev.", "30 亿美元", "3.5 billion USD",
                       "500 MW", "USD", "million", "2026", "article", "市场"] {
            #expect(!Related.useful(reason), "\(reason)")
        }
        for reason in ["Majestic Labs", "Node.js", "数据中心", "液冷方案", "Wi-Fi 7"] {
            #expect(Related.useful(reason), "\(reason)")
        }
    }

    @Test func localArticlesDoNotMatchOnAmountWords() {
        let focus = Related.Text(id: "a", title: "Solar financing reaches 30 million USD", opening: "")
        let other = Related.Text(id: "b", title: "Bakery revenue jumps to 50 million USD", opening: "")
        #expect(Related.find(focus, [other]).isEmpty)
    }

    @MainActor @Test func remoteCardsWithoutUsefulReasonsAreDropped() async throws {
        let service = FakeService()
        await service.set {
            $0.abilities = ["library": ["version": 1, "related": true]]
            $0.answers["related"] = ["items": [
                ReadingTests.row("unrelated").merging(["words": ["links.example.app", "30 亿美元"]]) { _, new in new },
                ReadingTests.row("related").merging(["words": ["article", "Majestic Labs"]]) { _, new in new }
            ]]
        }
        let session = await connect(service)
        let connection = try #require(session.connection)
        let page = try await connection.page(.sample("focus", kind: "doc"))
        let found = await connection.related(to: page)
        #expect(found.map(\.item.id) == ["related"])
        #expect(found.first?.words == ["Majestic Labs"])
    }

    @Test func dottedTechnologyStillConnectsArticles() {
        let focus = Related.Text(id: "a", title: "Node.js 启动耗时", opening: "")
        let other = Related.Text(id: "b", title: "Node.js 内存诊断", opening: "")
        #expect(Related.find(focus, [other]).first?.words == ["node.js"])
    }
}
