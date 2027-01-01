import Foundation
import SparkMobile
import Testing
@testable import SparkMac

@MainActor struct MacParityFixTests {
    private let target = ModelConnection(provider: .router, model: "fixture", podcast: true)
    private let prose = String(repeating: "The article discusses its experimental results. ", count: 6)
        .trimmingCharacters(in: .whitespaces)

    private func translate(_ body: String, answer: @escaping @Sendable (String) -> String) async throws -> String {
        let input = try #require(ArticleTranslationInput(body[...]))
        return try await input.translated(selected: target, approval: target, check: {}, progress: { _ in }) { _, prompt in
            let lines = try JSONDecoder().decode([String: String].self, from: Data(prompt.utf8))
            return String(decoding: try JSONEncoder().encode(lines.mapValues(answer)), as: UTF8.self)
        }
    }

    @Test func headingsAndShortParagraphsAreTranslatedAndOneBadAnswerLosesNothing() async throws {
        let body = "## Early results\n\n" + prose + "\n\nA short closing line."
        let output = try await translate(body) { source in
            if source.hasPrefix("Early") { return "早期结果。" }
            // A model that leaves one paragraph in its own language.
            if source.hasPrefix("A short") { return "A short closing line." }
            return "这篇文章讨论了它的实验结果。"
        }
        #expect(output.contains("> ## 早期结果\n"))
        #expect(output.contains("> 这篇文章讨论了它的实验结果。"))
        #expect(ArticleTranslation.missing(output) == 1)
        let again = try await translate(output) { _ in "简短的结束语。" }
        #expect(ArticleTranslation.missing(again) == 0)
    }

    @Test func oneParagraphIsAcceptedUnderAnotherNumber() async throws {
        let input = try #require(ArticleTranslationInput(prose[...]))
        let output = try await input.translated(selected: target, approval: target, check: {}, progress: { _ in }) { _, _ in
            "{\"1\":\"这篇文章讨论了它的实验结果。\"}"
        }
        #expect(output.contains("> 这篇文章讨论了它的实验结果。"))
    }

    @Test func nothingUsableSaysSo() async throws {
        await #expect(throws: ArticleTranslationInput.Unusable.self) { _ = try await translate(prose) { $0 } }
    }

    @Test func aPictureLeftOnTheWebIsKeptBesideTheText() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let address = "https://images.example.com/a.png"
        let path = "Spark/剪藏/带图.md"
        let text = "---\nkind: \"剪藏\"\n---\n# 带图\n\n![图](" + address + ")\n"
        try LibraryWriter.write(location, path: path, text: text)
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let article = try #require(library.articles.first)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        await #expect(throws: (any Error).self) {
            try await OfflineCapture.keepPicture("https://images.example.com/other.png", in: path, of: article,
                                                 library: library, load: { _ in png }, permits: { true })
        }
        try await OfflineCapture.keepPicture(address, in: path, of: article, library: library,
                                             load: { _ in png }, permits: { true })
        let saved = try LibraryWriter.latest(location, path: path)
        let name = OfflineCapture.Asset(data: png, ext: "png").name
        #expect(saved == text.replacingOccurrences(of: "](" + address + ")", with: "](<" + name + ">)"))
        #expect(FileManager.default.fileExists(atPath: location.folder.appendingPathComponent("Spark/剪藏/" + name).path))
    }

    @Test func onlyOnePageOfASiteThatAsksCanBeProved() {
        let note = "https://www.xiaohongshu.com/explore/0123456789abcdef01234567"
        #expect(CollectLinks.provable(LinkIntake(note))?.absoluteString == note)
        #expect(CollectLinks.provable(LinkIntake("https://mp.weixin.qq.com/s/abc123")) != nil)
        #expect(CollectLinks.provable(LinkIntake("https://example.com/a")) == nil)
        #expect(CollectLinks.provable(LinkIntake(note + "\nhttps://example.com/a")) == nil)
    }

    @Test func aWrongTopicRestsAWeekAndAPairCanBeKeptApart() throws {
        var state = Organization()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        state.callWrong("样例主题", now: now)
        #expect(state.isWrong("样例主题", now: now) && !state.isWrong("样例主题", now: now.addingTimeInterval(8 * 86_400)))
        #expect(state.wrongNow(now: now) == ["样例主题"])
        state.allowAgain("样例主题")
        #expect(!state.isWrong("样例主题", now: now) && state.wrongTopics == nil)
        state.setApart("甲", "乙", true)
        #expect(state.isApart("乙", "甲"))
        let kept = try JSONDecoder().decode(Organization.self, from: JSONEncoder().encode(state))
        #expect(kept.isApart("甲", "乙"))
        state.setApart("乙", "甲", false)
        #expect(state.apart == nil)
        // What an earlier version stored still reads.
        _ = try JSONDecoder().decode(Organization.self, from: Data(#"{"entries":{},"history":[]}"#.utf8))
    }

    @Test func aFoldedSourceIsRememberedAndAMonthReadsAsWritten() throws {
        var state = Organization()
        state.setFolded("样例来源", true)
        let kept = try JSONDecoder().decode(Organization.self, from: JSONEncoder().encode(state))
        #expect(kept.foldedSources == ["样例来源"])
        state.setFolded("样例来源", false)
        #expect(state.foldedSources == nil)
        #expect(ShelfTimeline.title("2026-03") == "2026年3月")
    }

    @Test func aWordToTheModelOnlyFillsInWhatCanBeDone() throws {
        let read = try #require(OrganizeRequest.read("```json\n{\"action\":\"稍后再读\",\"source\":\"样例来源\"}\n```"))
        #expect(read.action == "稍后再读" && read.source == "样例来源" && read.tag.isEmpty)
        #expect(OrganizeRequest.read(#"{"action":"删除","words":"甲"}"#) == nil)
        #expect(OrganizeRequest.read(#"{"action":"加标签","tag":""}"#) == nil)
        #expect(OrganizeRequest.read(#"{"action":"改标签名","words":"甲","tag":"甲"}"#) == nil)
        #expect(OrganizeRequest.read("做不了") == nil)
    }

    @Test func laterInABatchIsTakenBackAndAHandChoiceStays() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(location, path: "Spark/信息/甲.md", text: "# 样例甲\n\n内容")
        try LibraryWriter.write(location, path: "Spark/信息/乙.md", text: "# 样例乙\n\n内容")
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let workspace = Workspace(local: library, defaults: UserDefaults(suiteName: testSuite("organize-later-" + UUID().uuidString))!)
        let ids = Set(workspace.articles.map(\.id))
        workspace.applyOrganization(ids, action: "稍后再读", tag: "")
        #expect(workspace.later == ids)
        // One that the person then sets by hand is theirs.
        let one = try #require(workspace.articles.first)
        workspace.toggleFlag(one, star: false)
        workspace.toggleFlag(one, star: false)
        workspace.undoOrganization()
        #expect(workspace.later == [one.id])
    }

    @Test func aPartOfANameMeansOneSourceOrNone() {
        #expect(OrganizeRequest.resolve("ai", among: ["AI", "OpenAI Blog"]) == "AI")
        #expect(OrganizeRequest.resolve("Blog", among: ["AI", "OpenAI Blog"]) == "OpenAI Blog")
        #expect(OrganizeRequest.resolve("a", among: ["AI", "OpenAI Blog"]) == nil)
        #expect(OrganizeRequest.resolve("", among: ["AI"]) == "")
    }
}
