import Foundation
import SparkCore
import SparkMobile
import Testing
@testable import SparkMac

private let words = (0..<40).map { "This is synthetic line number \($0) about power grids and storage." }

private func captions() -> CaptionTimeline {
    let file = "WEBVTT\n\n" + words.enumerated().map { "00:\(String(format: "%02d", $0.offset)):00.000 --> 00:\(String(format: "%02d", $0.offset)):30.000\n\($0.element)" }.joined(separator: "\n\n") + "\n"
    return CaptionTimeline(lines: words, seconds: (0..<40).map { $0 * 60 }, original: .init(data: Data(file.utf8), ext: "vtt", episodeTranscript: true))
}

private func madeUp(_ instruction: String, _ text: String) throws -> String {
    if instruction.contains("逐句完整翻译") {
        let batch = try JSONDecoder().decode([String: String].self, from: Data(text.utf8))
        return String(decoding: try JSONEncoder().encode(batch.mapValues { "这是译文：" + $0 }), as: UTF8.self)
    }
    if instruction.contains("tldr") { return #"{"tldr":"本期讲电网","guests":[],"topics":[],"points":["电网与储能"],"views":["看好储能"]}"# }
    return #"{"title":"电网","points":["电网与储能"]}"#
}

/// An episode that a phone collected from a subscription of its own and hands to the Mac.
extension PersonalShareTests {
    private func catalog() async throws -> PersonalCatalog {
        let catalog = PersonalCatalog(try LibraryLocation(folder), store: store, caches: root.appendingPathComponent("Caches"), load: Self.offline) { PersonalNotes.all($0, in: ReadingJournal(try! LibraryLocation(self.folder), defaults: nil)) }
        try await catalog.refresh(always: true)
        return catalog
    }

    private func arrival(_ title: String, _ body: String, link: String?, published: Int? = nil, audio: String? = nil) -> MacShare.Change {
        var change = MacShare.Change(id: UUID().uuidString.lowercased(), request: UUID().uuidString, base: "")
        (change.title, change.body, change.category, change.source) = (title, body, "播客", "合成节目")
        (change.link, change.published, change.audio, change.summary) = (link, published, audio, "节目方的一段简介。")
        return change
    }

    private func markdown() throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.sorted()
    }

    private static let intro = "原网页：https://youtu.be/aaaaaaaaaaa\n\n节目方的一段简介。"
    private static let full = "原网页：https://youtu.be/aaaaaaaaaaa\n\n## 小结\n\n这一期讲电网。\n\n## 整理稿\n\n整理好的很多内容。"

    @Test func theSameVideoIsNotAddedAndFillsAFileThatHasOnlyTheExcerpt() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("播客/合成节目/一.md", "---\nspark_id: 11111111-1111-1111-1111-111111111111\ntitle: \"电脑上的题目\"\nkind: \"播客\"\ntldr: \"简介。\"\nurl: \"https://www.youtube.com/watch?v=aaaaaaaaaaa\"\n---\n\n# 电脑上的题目\n\n简介。\n")
        let catalog = try await catalog()
        let change = arrival("手机上的题目", Self.full, link: "https://youtu.be/aaaaaaaaaaa")
        let done = try await catalog.take(change)
        #expect(done.outcome == .passed && done.covers == true && done.same != nil)
        let text = try String(contentsOf: folder.appendingPathComponent("播客/合成节目/一.md"), encoding: .utf8)
        #expect(text.contains("简介。") && text.contains("## 整理稿") && text.contains("整理好的很多内容。") && EpisodeContent(text) == .summary)
        // The answer was lost, and the same request came again.
        #expect(try await catalog.take(change) == done)
        var again = change
        again.request = UUID().uuidString
        #expect(try await catalog.take(again).same == done.same)
        #expect(try markdown() == ["播客/合成节目/一.md"])
        #expect(try String(contentsOf: folder.appendingPathComponent("播客/合成节目/一.md"), encoding: .utf8) == text)
        // Marks that the phone sends under its own name reach the article.
        var note = MacShare.Note(id: change.id, request: UUID().uuidString)
        note.starred = true
        let noted = try await catalog.take(note) { ReadingJournal(try! LibraryLocation(self.folder), defaults: nil) }
        #expect(noted.missed.isEmpty)
    }

    @Test func whatTheMacHasIsNeverReplacedByLess() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = "---\nspark_id: 11111111-1111-1111-1111-111111111111\ntitle: \"一\"\nkind: \"播客\"\nurl: \"https://www.youtube.com/watch?v=aaaaaaaaaaa\"\n---\n\n## 小结\n\n电脑上的小结。\n\n## 整理稿\n\n电脑上的全文。\n"
        try put("播客/合成节目/一.md", mine)
        let done = try await catalog().take(arrival("一", Self.intro, link: "https://youtu.be/aaaaaaaaaaa"))
        #expect(done.same != nil && done.covers == true)
        #expect(try String(contentsOf: folder.appendingPathComponent("播客/合成节目/一.md"), encoding: .utf8) == mine)
    }

    // A show that names its own page as the link of every episode, and two of them on one day.
    @Test(arguments: ["another title", "same title, another sound", "the same one"]) func twoOfOneDayWithOneAddressStayApart(_ what: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("播客/合成节目/一.md", "---\nspark_id: 11111111-1111-1111-1111-111111111111\ntitle: \"甲\"\nkind: \"播客\"\npublished: \"2026-02-02T08:00:00Z\"\nurl: \"https://example.com/show\"\n---\n\n简介。\n\n[媒体](<https://example.com/a.mp3>)\n")
        let same = what == "the same one"
        let change = arrival(what == "another title" ? "乙" : "甲", Self.full.replacingOccurrences(of: "原网页：https://youtu.be/aaaaaaaaaaa\n\n", with: ""), link: "https://example.com/show",
                             published: 1_770_022_800, audio: same ? "https://example.com/a.mp3" : "https://example.com/b.mp3")
        let done = try await catalog().take(change)
        #expect((done.same != nil) == same && done.outcome == (same ? .passed : .written))
        #expect(try markdown().count == (same ? 1 : 2))
    }

    @Test func aSummaryAloneDoesNotCoverTheWords() {
        let short = EpisodeContent.Held("---\ntitle: \"一\"\n---\n\n## 小结\n\n很长很长很长很长很长很长很长很长的小结。\n")
        #expect(!short.covers(.init("## 整理稿\n\n全文。")))
        #expect(EpisodeContent.Held("## 小结\n\n小结。\n\n## 整理稿\n\n全文全文。").covers(.init("## 整理稿\n\n全文。")))
        #expect(!EpisodeContent.Held("## 整理稿\n\n短。").covers(.init("## 整理稿\n\n长得多的全文。")))
    }

    @Test func theSameSoundIsKnownByItsAddress() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("播客/合成节目/一.md", "---\nspark_id: 11111111-1111-1111-1111-111111111111\ntitle: \"一\"\nkind: \"播客\"\n---\n\n简介。\n\n[媒体](<https://example.com/a.mp3>)\n")
        let done = try await catalog().take(arrival("别的题目", "另一段简介。", link: "https://example.com/elsewhere", audio: "https://example.com/a.mp3"))
        #expect(done.same != nil)
        #expect(try markdown().count == 1)
    }

    @Test(arguments: ["same title only", "one address for every episode", "another video"]) func whatIsNotSurelyTheSameStaysApart(_ what: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let link = what == "another video" ? "https://www.youtube.com/watch?v=bbbbbbbbbbb" : what == "same title only" ? "https://example.com/old" : "https://example.com/show"
        try put("播客/合成节目/一.md", "---\nspark_id: 11111111-1111-1111-1111-111111111111\ntitle: \"周报\"\nkind: \"播客\"\npublished: \"2026-01-01T12:00:00Z\"\nurl: \"\(link)\"\n---\n\n简介。\n")
        let change = arrival("周报", "另一段简介。", link: what == "another video" ? "https://youtu.be/aaaaaaaaaaa" : what == "same title only" ? "https://example.com/new" : "https://example.com/show",
                             published: 1_770_000_000)
        let done = try await catalog().take(change)
        #expect(done.outcome == .written && done.same == nil)
        #expect(try markdown().count == 2)
    }
}

extension PersonalBatchWorkTests {
    /// What came from a phone with only the excerpt is not done: the words go into that file, and then the summary.
    @Test(arguments: [false, true]) func anEpisodeWithOnlyTheExcerptIsWorkedOn(_ arrivesInBetween: Bool) async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: testSuite("batch-intro-" + UUID().uuidString))), location = try LibraryLocation(root)
        let path = "Spark/播客/合成频道/一.md", file = root.appendingPathComponent(path)
        let stub = "---\nspark_id: 22222222-2222-2222-2222-222222222222\ntitle: \"合成视频\"\nkind: \"播客\"\nsource: \"合成频道\"\ntldr: \"节目方的一段简介。\"\nurl: \"https://www.youtube.com/watch?v=aaaaaaaaaaa\"\n---\n\n# 合成视频\n\n> 节目方的一段简介。\n"
        let arrive: @Sendable () throws -> Void = {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(stub.utf8).write(to: file)
        }
        var tools = PersonalBatchWork.Tools(), asked = 0, noWords = false
        if !arrivesInBetween { try arrive() }
        tools.subtitles = { _ in
            if arrivesInBetween { try arrive() }
            return captions()
        }
        tools.finish = { library, path, original, _, _ in
            asked += 1
            // The real step, with a model that is made up: the excerpt stands above the words and stays there.
            try await EpisodeWriter.completeSummary(library: library, path: path, original: original, model: "fixture", podcastPrompt: { try madeUp($0, $1) })
        }
        let item = BatchTask.Item(link: "https://www.youtube.com/watch?v=aaaaaaaaaaa", title: "合成视频", kind: "播客", source: "合成频道", video: "aaaaaaaaaaa")
        let outcome = await PersonalBatchWork(defaults: defaults, tools: tools).perform(item, .process, location)
        #expect(outcome == .done)
        #expect(asked == 1)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("> 节目方的一段简介。") && text.contains("spark_id: 22222222") && text.contains("## 整理稿") && text.contains("spark_summary: complete"))
        #expect(try await LocalLibrary.load(LocalLibrary.scan(location)).articles.count == 1)
    }

    // A line that a model wrote is not thrown away when the words are fetched.
    @Test func aLineOfItsOwnStaysInTheHead() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: testSuite("batch-tldr-" + UUID().uuidString))), location = try LibraryLocation(root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Spark/播客"), withIntermediateDirectories: true)
        let file = root.appendingPathComponent("Spark/播客/一.md")
        try Data("---\ntitle: \"合成视频\"\nkind: \"播客\"\ntldr: \"模型写过的一句话。\"\nurl: \"https://www.youtube.com/watch?v=aaaaaaaaaaa\"\n---\n\n简介。\n".utf8).write(to: file)
        var tools = PersonalBatchWork.Tools()
        tools.subtitles = { _ in captions() }
        let item = BatchTask.Item(link: "https://www.youtube.com/watch?v=aaaaaaaaaaa", title: "合成视频", kind: "播客", source: "合成频道", video: "aaaaaaaaaaa")
        #expect(await PersonalBatchWork(defaults: defaults, tools: tools).perform(item, .collect, location) == .done)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("tldr: \"模型写过的一句话。\"") && text.contains("## 整理稿"))
    }

    @Test func wordsThatCannotBeFetchedAreNeverCountedAsDone() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: testSuite("batch-nowords-" + UUID().uuidString))), location = try LibraryLocation(root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Spark/播客"), withIntermediateDirectories: true)
        try Data("---\ntitle: \"合成视频\"\nkind: \"播客\"\ntldr: \"简介。\"\nurl: \"https://www.youtube.com/watch?v=aaaaaaaaaaa\"\n---\n\n简介。\n".utf8).write(to: root.appendingPathComponent("Spark/播客/一.md"))
        var tools = PersonalBatchWork.Tools()
        tools.subtitles = { _ in throw LibraryWriter.Failure("未取得有效文字，请稍后重试。") }
        let item = BatchTask.Item(link: "https://www.youtube.com/watch?v=aaaaaaaaaaa", title: "合成视频", kind: "播客", source: "合成频道", video: "aaaaaaaaaaa")
        for action in [BatchTask.Action.collect, .process] {
            let outcome = await PersonalBatchWork(defaults: defaults, tools: tools).perform(item, action, location)
            #expect(outcome != .done)
        }
    }
}

@Test func whatAnEpisodeFileHolds() {
    func content(_ head: String, _ body: String) -> EpisodeContent { EpisodeContent("---\n" + head + "---\n\n" + body) }
    #expect(content("tldr: \"简介\"\n", "简介。") == .intro)
    #expect(content("", "## 小结\n\n讲了什么。\n\n## 整理稿\n\n很多内容。") == .summary)
    #expect(content("spark_subtitles: true\n", "## 整理稿\n\n很多内容。") == .words)
    #expect(content("tldr: \"简介\"\n", String(repeating: "长文。", count: 3000)) == .unclear)
}
