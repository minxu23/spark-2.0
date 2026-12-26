import Testing
@testable import SparkMac

@Suite struct RoundupTests {
    @Test func onlyWhatLiesInTopicsOfAProgrammeSpeaksOfSeveralEpisodes() {
        func article(_ kind: String, _ path: String) -> Article {
            var value = Article(id: path, kind: kind, source: "乙", title: "题", summary: "", sections: [])
            value.documents = [.init(path: path, markdown: "")]
            return value
        }
        #expect(article("播客", "播客/乙/topics/题.md").isRoundup && article("播客", "Spark/播客/乙/topics/题.md").kindWord == "主题综述")
        #expect(!article("播客", "播客/乙/20261226_一期.md").isRoundup && !article("会议", "会议/甲/topics/题.md").isRoundup && !article("播客", "播客/乙/topics.md").isRoundup)
    }
}
