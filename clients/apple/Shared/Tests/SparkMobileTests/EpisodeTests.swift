import Foundation
import os
import SparkCore
import Testing
@testable import SparkMobile

/// Summaries that the phone writes by itself. Nothing here goes to a network, to a model or to a microphone.
@MainActor @Suite final class EpisodeTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-episodes-" + UUID().uuidString)
    private let world = World(), keys = Keys()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func session() -> MobileSession {
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, loadFeed: world.load, keys: keys, askModel: world.model,
                                    hear: { _, _, _ in [.init(at: 0, text: String(repeating: "我们今天谈谈读书。", count: 30))] }, send: FakeService().send)
        held.append(session)
        session.showLibrary()
        return session
    }

    private func choose(_ session: MobileSession) throws {
        #expect(try #require(session.episodes).assistant.save(ModelChoice(provider: .openRouter, model: "maker/model"), key: "synthetic") == nil)
    }

    private nonisolated static let spoken = String(repeating: "这一段说的是怎样安排时间。", count: 12)
    private static let video = "abcdefghijk"

    private func offerCaptions() {
        let player: [String: Any] = ["playabilityStatus": ["status": "OK"],
                                     "videoDetails": ["title": "一期节目", "author": "书房", "lengthSeconds": "1200", "shortDescription": "嘉宾：小林"],
                                     "captions": ["playerCaptionsTracklistRenderer": ["captionTracks": [["baseUrl": "https://www.youtube.com/api/timedtext?v=1", "languageCode": "zh-Hans"]]]]]
        world.page("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", String(decoding: try! JSONSerialization.data(withJSONObject: player), as: UTF8.self))
        world.page("https://www.youtube.com/api/timedtext?v=1&fmt=vtt",
                   "WEBVTT\n\n00:00:01.000 --> 00:00:05.000\n\(Self.spoken)\n\n00:01:00.000 --> 00:01:05.000\n\(Self.spoken)尾声。\n")
    }

    private nonisolated static let good: @Sendable (String) throws -> String = { prompt in
        if prompt.contains("单集标题：") { return "TLDR: 时间要留白\n嘉宾: 小林（编辑）\n话题: 时间, 读书\n\n### 本期要点\n- 先留白 [1:00]" }
        if prompt.contains("你是资讯编辑") { return "TLDR: 一句话\n- 要点一" }
        if prompt.contains("你是转写编辑") { return "1: 主持人\n2: 小林" }
        return "**主持人**：整理好的正文。" + spoken + spoken
    }

    /// A video that the person collected.
    private func collected(_ session: MobileSession) async throws -> String {
        let item = InboxItem(title: "https://www.youtube.com/watch?v=" + Self.video, address: "https://www.youtube.com/watch?v=" + Self.video)
        try await session.library!.collect(item, files: [])
        return item.id.uuidString.lowercased()
    }

    private func body(_ session: MobileSession, _ id: String) async throws -> ReaderDocument {
        try await #require(session.local).client.reader(kind: .doc, id: id)
    }

    @Test func aVideoGetsItsSummaryAndItsEditedText() async throws {
        offerCaptions()
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session)
        await episodes.look(id)
        #expect(episodes.offers[id]?.kind == .episode && episodes.offers[id]?.writer == nil)
        episodes.start(id, title: "链接")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done, "\(episodes.job(id)?.words ?? "")")
        let document = try await body(session, id)
        #expect(document.title == "一期节目")
        #expect(document.body.contains("## 小结\n\n**时间要留白**") && document.body.contains("嘉宾：小林（编辑）") && document.body.contains("## 整理稿"))
        #expect(document.body.contains("[1:00](https://www.youtube.com/watch?v=abcdefghijk&t=60s)"))
        #expect(!document.body.contains(LocalLibrary.placeholder) && document.body.hasPrefix("原网页："))
        #expect(episodes.offers[id]?.hasWords == true && episodes.offers[id]?.writer != nil)
        #expect(await episodes.words(of: id)?.parts.count == 2)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Local/Documents/\(id)/Answers").path))
        await session.local?.shelf.reload()
        let row = try #require(session.local?.shelf.items.first)
        #expect(row.category == "播客" && row.source == "书房")

        // Doing it again puts the new summary in the place of the old one.
        world.answers { try Self.good($0).replacing("时间要留白", with: "换了一句") }
        episodes.start(id, title: "一期节目")
        await episodes.finished()
        let again = try await body(session, id).body
        #expect(again.contains("换了一句") && !again.contains("时间要留白") && again.components(separatedBy: "## 小结").count == 2)
    }

    @Test func aLostNetworkCostsNothingTwice() async throws {
        offerCaptions()
        world.answers { prompt in
            guard prompt.contains("单集标题：") else { throw URLError(.notConnectedToInternet) }
            return try Self.good(prompt)
        }
        var session = session()
        try choose(session)
        let id = try await collected(session)
        session.episodes!.start(id, title: "链接")
        await session.episodes!.finished()
        #expect(session.episodes!.job(id)?.state == .waiting && session.episodes!.halt == nil)
        world.answers(Self.good)
        // As after a restart.
        session = self.session()
        session.episodes!.resume()
        await session.episodes!.finished()
        #expect(session.episodes!.job(id)?.state == .done)
        #expect(world.asked.filter { $0.contains("单集标题：") }.count == 1)
    }

    @Test func withoutAModelTheWordsAreKeptAndNothingIsAsked() async throws {
        offerCaptions()
        let session = session(), episodes = try #require(session.episodes), id = try await collected(session)
        episodes.start(id, title: "链接")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done && world.asked.isEmpty)
        #expect(await episodes.words(of: id)?.origin == .published)
    }

    private func podcast(_ session: MobileSession, audio: Bool = true, text: String = "节目简介。", seconds: Int = 1800) async throws -> String {
        var item = FeedItem(title: "只有声音的一期", link: "https://example.com/1", text: text, key: "1", audio: audio ? "https://example.com/1.mp3" : "", seconds: seconds)
        item.published = .now
        return try #require(try await session.library!.take(item, of: Feed(title: "电台", kind: "播客", address: "https://example.com/feed", start: 1), at: .now))
    }

    @Test(arguments: [179, 180]) func aBriefGetsOnlyAnEditedTranscript(_ seconds: Int) async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await podcast(session, seconds: seconds)
        episodes.start(id, title: "一期", listens: "zh")
        await episodes.finished()
        let text = try await body(session, id).body
        #expect(text.contains("## 整理稿"))
        #expect(text.contains("## 小结") == (seconds == 180))
        let groups = try await session.local?.gathered("播客")
        #expect(groups?.first?.shorts.count == (seconds < 180 ? 1 : 0))
    }

    @Test func audioIsOnlyHeardWhenThePersonAsks() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await podcast(session)
        await episodes.look(id)
        #expect(episodes.offers[id]?.kind == .audio && episodes.offers[id]?.seconds == 1800)
        episodes.start(id, title: "一期")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed && world.asked.isEmpty)
        episodes.start(id, title: "一期", listens: "zh")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done, "\(episodes.job(id)?.words ?? "")")
        let text = try await body(session, id).body
        #expect(text.contains("本机转写的文字") && text.contains("## 节目简介\n\n节目简介。"))
    }

    @Test func aTextOfThePodcastComesBeforeItsAudio() async throws {
        let feed = "<rss><channel><title>电台</title><item><title>一期</title><guid>1</guid><enclosure url=\"https://example.com/1.mp3\" type=\"audio/mpeg\"/><podcast:transcript url=\"https://example.com/1.html\" type=\"text/html\"/><podcast:transcript url=\"https://example.com/1.srt\" type=\"application/x-subrip\"/></item></channel></rss>"
        let item = try #require(FeedReader.read(Data(feed.utf8), from: URL(string: "https://example.com/feed")!)?.items.first)
        #expect(item.transcript == "https://example.com/1.srt")
    }

    @Test func anEditedSummaryIsNotLost() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let item = FeedItem(title: "文章", link: "https://example.com/a", text: String(repeating: "这是一句正文。", count: 100), key: "a")
        let id = try #require(try await session.library!.take(item, of: Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1), at: .now))
        episodes.start(id, title: "文章")
        await episodes.finished()
        let first = try await body(session, id)
        #expect(first.body.contains("**一句话**") && first.body.contains("## 原文"))
        let editor = try #require(session.local).page(kind: .doc, id: id, title: "文章", updated: 0)
        await editor.open()
        var request = URLRequest(url: URL(string: "https://library.invalid/api/v1/put")!)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["id": id, "base": first.rev, "request": "r1", "title": "文章", "body": first.body.replacing("一句话", with: "我改的话")])
        _ = try await session.library!.send { [:] }(request, nil, .init(idle: 1, total: 1))
        episodes.start(id, title: "文章")
        await episodes.finished()
        let second = try await body(session, id).body
        #expect(second.contains("**一句话**") && second.contains("我改的话"))
    }

    @Test func threeFailuresInARowStopTheRest() async throws {
        world.answers { _ in throw URLError(.badServerResponse) }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        for name in ["a", "b", "c", "d"] {
            let item = FeedItem(title: name, link: "https://example.com/" + name, text: String(repeating: "这是一句正文。", count: 100), key: name)
            let id = try #require(try await session.library!.take(item, of: Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1), at: .now))
            episodes.start(id, title: name)
        }
        await episodes.finished()
        #expect(episodes.jobs.map(\.state) == [.failed, .failed, .failed, .waiting] && episodes.halt != nil)
    }

    @Test func aSecondTryThatFailsKeepsTheOldText() async throws {
        offerCaptions()
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session)
        episodes.start(id, title: "链接")
        await episodes.finished()
        let first = try await body(session, id).body
        world.answers { prompt in
            guard prompt.contains("单集标题：") || prompt.contains("你是转写编辑") else { throw URLError(.timedOut) }
            return try Self.good(prompt)
        }
        episodes.start(id, title: "一期节目")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed)
        #expect(try await body(session, id).body == first)
    }

    @Test func aFirstTryKeepsItsSummaryAndPaysOnlyForTheRest() async throws {
        offerCaptions()
        world.answers { prompt in
            guard prompt.contains("单集标题：") || prompt.contains("你是转写编辑") else { throw URLError(.timedOut) }
            return try Self.good(prompt)
        }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session)
        episodes.start(id, title: "链接")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed)
        #expect(try await body(session, id).body.contains("## 小结"))
        world.answers(Self.good)
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done && world.asked.filter { $0.contains("单集标题：") }.count == 1)
        #expect(try await body(session, id).body.contains("## 整理稿"))
    }

    @Test func stoppingAndStartingAtOnceGoesOn() async throws {
        offerCaptions()
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session)
        episodes.start(id, title: "链接")
        while !episodes.isWorking { await Task.yield() }
        episodes.remove(id)
        episodes.start(id, title: "链接")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done, "\(episodes.job(id)?.words ?? "")")
    }

    @Test func anArticleInTheTrashDoesNotStopTheOthers() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        for name in ["a", "b"] {
            let item = FeedItem(title: name, link: "https://example.com/" + name, text: String(repeating: "这是一句正文。", count: 100), key: name)
            let id = try #require(try await session.library!.take(item, of: Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1), at: .now))
            if name == "a" {
                let page = try #require(session.local).page(kind: .doc, id: id, title: name, updated: 0)
                await page.open()
                #expect(await page.archive() == nil)
            }
            episodes.start(id, title: name)
        }
        await episodes.finished()
        #expect(episodes.jobs.map(\.state) == [.done, .done] && world.asked.count == 1, "\(episodes.jobs.map(\.words)) \(world.asked.count)")
    }

    @Test func aBlockedVideoWaitsAndTheHaltOutlivesARestart() async throws {
        world.page("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#)
        world.answers { _ in throw URLError(.badServerResponse) }
        var session = session()
        try choose(session)
        let id = try await collected(session)
        session.episodes!.start(id, title: "视频")
        for name in ["a", "b", "c", "d"] {
            let item = FeedItem(title: name, link: "https://example.com/" + name, text: String(repeating: "这是一句正文。", count: 100), key: name)
            session.episodes!.start(try #require(try await session.library!.take(item, of: Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1), at: .now)), title: name)
        }
        await session.episodes!.finished()
        #expect(session.episodes!.jobs.map(\.state) == [.waiting, .failed, .failed, .failed, .waiting] && session.episodes!.halt != nil)
        let asked = world.asked.count
        session = self.session()
        session.episodes!.resume()
        await session.episodes!.finished()
        #expect(session.episodes!.halt != nil && world.asked.count == asked)
    }

    @Test func aRefusalOfYouTubeHoldsEveryVideoAndNothingElse() async throws {
        let player = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"
        world.page(player, #"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#)
        world.answers(Self.good)
        var session = session()
        try choose(session)
        let first = try await collected(session)
        let item = InboxItem(title: "第二个", address: "https://www.youtube.com/watch?v=bbbbbbbbbbb")
        try await session.library!.collect(item, files: [])
        let second = item.id.uuidString.lowercased()
        session.episodes!.start(first, title: "一")
        session.episodes!.start(second, title: "二")
        await session.episodes!.finished()
        var asked: Int { world.visited.filter { $0 == player }.count }
        // Three programs asked about one video, and none about the other.
        #expect(asked == 3 && session.episodes!.isHeldByYouTube)
        #expect(session.episodes!.jobs.allSatisfy { $0.awaitsYouTube && $0.words.contains("再试") })
        // The network changes, the page of tasks opens, Spark starts again.
        session.episodes!.resume()
        await session.episodes!.finished()
        session = self.session()
        session.episodes!.resume()
        await session.episodes!.finished()
        #expect(asked == 3)
        let until = try #require(session.episodes!.youtube?.until)
        #expect((100...120).contains(until.timeIntervalSinceNow))
        // One try for another network, and no more within the same pause.
        for _ in 0..<2 {
            session.episodes!.networkChanged()
            await session.episodes!.finished()
        }
        #expect(asked == 6 && session.episodes!.youtube?.until == until)
        session.episodes!.retryYouTube()
        await session.episodes!.finished()
        #expect(asked == 9 && (280...300).contains(session.episodes!.youtube!.until.timeIntervalSinceNow))
        session.episodes!.stopYouTube()
        session.episodes!.resume()
        await session.episodes!.finished()
        #expect(asked == 9 && session.episodes!.youtube?.isStopped == true)
        offerCaptions()
        session.episodes!.retryYouTube()
        await session.episodes!.finished()
        #expect(session.episodes!.youtube == nil && session.episodes!.jobs.map(\.state) == [.done, .done], "\(session.episodes!.jobs.map(\.words))")
    }

    @Test func aQuestionAboutTheAgeIsAboutTheVideoAlone() {
        #expect(!Captions.asksForSignIn("LOGIN_REQUIRED", "Sign in to confirm your age"))
    }

    @Test func impossibleTimesAndHostileTextDoNoHarm() throws {
        let text = String(repeating: "word ", count: 60)
        let json = #"[{"startTime":1e20,"body":"\#(text)"},{"startTime":-5,"body":"\#(text)"}]"#
        let words = try #require(Transcript.published(Data(json.utf8), language: "en"))
        #expect(words.parts.allSatisfy { (0...359_999).contains($0.at) })
        #expect(!EpisodePrompt.episode(title: "t", seconds: 0, paragraphs: words.paragraphs).isEmpty)
        let lines = Transcript.cues("99999999999999999999:00:00.000 --> 1\na\n\n1e999 --> 2\nb\n")
        #expect(lines.allSatisfy { $0.at.isFinite } && (try? JSONEncoder().encode(Transcript.parts(lines))) != nil)
        let start = Date.now
        _ = Transcript.cues("00:01 --> 00:02\n" + String(repeating: "<v ", count: 200_000))
        #expect(Date.now.timeIntervalSince(start) < 10)
    }

    // MARK: What must not be paid for

    private func podcast(_ session: MobileSession, words: String) async throws -> String {
        world.page("https://example.com/words.vtt", words)
        let item = FeedItem(title: "一期播客", link: "https://example.com/1", text: "简介。", key: "one", audio: "https://example.com/1.mp3", transcript: "https://example.com/words.vtt")
        return try #require(try await session.library!.take(item, of: Feed(title: "播客", kind: "播客", address: "https://example.com/feed", start: 1), at: .now))
    }

    @Test func aHugeFileCostsOneQuestion() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await podcast(session, words: String(repeating: "这是很长的一句话，没有人会读完它。\n\n", count: 40_000))
        episodes.start(id, title: "一期播客")
        await episodes.finished()
        #expect(episodes.job(id)?.words == "文字太长，只写了小结" && world.asked.count == 1, "\(world.asked.count)")
    }

    @Test func thousandsOfTinyTurnsAreNotAskedAbout() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await podcast(session, words: "WEBVTT\n\n" + (0..<4500).map { "00:\(String(format: "%02d", $0 / 60 % 60)):\(String(format: "%02d", $0 % 60)).000 --> 00:59:59.000\n>> 好的\($0)\n\n" }.joined())
        episodes.start(id, title: "一期播客")
        await episodes.finished()
        #expect(world.asked.filter { $0.contains("你是转写编辑") }.isEmpty && episodes.job(id)?.state == .done)
    }

    @Test func aTextWithoutParagraphsIsCutAtSentences() {
        let words = Transcript(parts: [.init(at: 5, text: String(repeating: "一句话。", count: 10_000), speaker: "甲"), .init(at: 9, text: "短。")], language: "zh", origin: .published)
        let pieces = words.inPieces()
        #expect(pieces.parts.count > 10 && pieces.parts.allSatisfy { $0.text.count <= 3000 && $0.text.hasSuffix("。") })
        #expect(pieces.parts.map(\.text).joined() == words.parts.map(\.text).joined() && pieces.parts.dropLast().allSatisfy { $0.speaker == "甲" && $0.at == 5 })
        #expect(Transcript(parts: [.init(at: 0, text: String(repeating: "字", count: 20_000))], language: "zh", origin: .heard).inPieces().parts.count == 7)
    }

    @Test func switchingAutomaticWorkOffStopsWhatWaits() async throws {
        offerCaptions()
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        episodes.assistant.isAutomatic = true
        let mine = try await collected(session), other = try await podcast(session, words: String(repeating: Self.spoken, count: 3))
        episodes.arrived(other, title: "一期播客")
        episodes.arrived(mine, title: "视频")
        // Asking for it by hand makes it the person's own.
        episodes.start(mine, title: "视频")
        episodes.assistant.isAutomatic = false
        #expect(episodes.jobs.map(\.id) == [mine] && episodes.job(mine)?.isAutomatic == false)
        await episodes.finished()
        #expect(episodes.job(mine)?.state == .done && !world.asked.contains { $0.contains("一期播客") })

        episodes.assistant.isAutomatic = true
        episodes.assistant.removeKey(.openRouter)
        #expect(!episodes.assistant.isAutomatic)
    }

    @Test func aConnectionThatAlwaysBreaksIsNotPaidForEveryTime() async throws {
        offerCaptions()
        world.answers { _ in throw URLError(.networkConnectionLost) }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session)
        episodes.start(id, title: "链接")
        for _ in 0..<10 { await episodes.finished(); episodes.resume() }
        await episodes.finished()
        #expect(world.asked.count == 3 && episodes.job(id)?.state == .failed, "\(world.asked.count)")
        world.answers(Self.good)
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done)
    }

    @Test func anAnswerThatCannotBeKeptStopsTheWork() async throws {
        offerCaptions()
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session), folder = root.appending(path: "Local/Documents/\(id)/Answers")
        world.answers { prompt in
            try? FileManager.default.removeItem(at: folder)
            try? Data().write(to: folder)
            return try Self.good(prompt)
        }
        episodes.start(id, title: "链接")
        for _ in 0..<5 { await episodes.finished(); episodes.resume() }
        #expect(world.asked.count == 1 && episodes.halt != nil && episodes.job(id)?.state == .waiting, "\(world.asked.count)")
    }

    @Test func onlyTheUselessAnswerIsAskedForAgain() async throws {
        world.answers { prompt in
            if prompt.contains("单集标题：") || prompt.contains("你是转写编辑") { return try Self.good(prompt) }
            return String(repeating: "全都翻译成了中文。", count: 40)
        }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await podcast(session, words: String(repeating: "We talk about how to plan a quiet day and what to leave out of it.\n\n", count: 20))
        episodes.start(id, title: "一期播客")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed)
        let first = world.asked.count
        for _ in 0..<2 { episodes.retry(id); await episodes.finished() }
        let later = world.asked.dropFirst(first)
        #expect(later.count == 4 && !later.contains { $0.contains("单集标题：") || $0.contains("你是转写编辑") }, "\(later.count)")
    }

    @Test func aRefusalEndsTheTranslation() async throws {
        let count = Counter()
        let paragraphs = (0..<60).map { "Paragraph \($0) " + String(repeating: "tells something about a quiet day. ", count: 20) }
        let found = try await SpeechScript.translate(paragraphs, langName: "英文") { prompt, _, _ in
            if await count.next() == 1 {
                return prompt.matches(of: /(?m)^\[(\d+)\] Paragraph/).map { "[\($0.1)] " + String(repeating: "这一段说的是安静的一天。", count: 22) }.joined(separator: "\n\n")
            }
            throw ModelClient.Failure("额度不足", isRefusal: true)
        }
        let asked = await count.value
        #expect(asked <= 8 && found.count < 60, "\(asked)")
    }

    private actor Counter { private(set) var value = 0; func next() -> Int { value += 1; return value } }

    @Test func aModelThatAlwaysThinksGetsRoomAtOnce() async throws {
        let limits = Limits()
        let client = ModelClient(choice: ModelChoice(provider: .openRouter, model: "m"), key: "synthetic") { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any], limit = body["max_tokens"] as! Int
            await limits.add(limit)
            if body["reasoning"] != nil { return (Data("{}".utf8), 400) }
            return (try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": limit < 20_000 ? "length" : "stop", "message": ["content": "好"]]]]), 200)
        }
        #expect(try await client.complete("问", limit: 4000) == "好")
        #expect(await limits.all == [4000, 20_000])
    }

    private actor Limits { private(set) var all = [Int](); func add(_ limit: Int) { all.append(limit) } }

    @Test func aTextThatLeavesEverythingOpenHasItsLimit() async throws {
        world.answers { prompt in
            if prompt.contains("单集标题：") || prompt.contains("你是转写编辑") { return try Self.good(prompt) }
            // Nothing that can be used, so every paragraph would be asked for by itself.
            return prompt.contains("你是专业译者") ? "没有编号。" : (0..<700).map { "This is the edited paragraph number \($0) of the talk." }.joined(separator: "\n\n")
        }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await podcast(session, words: (0..<900).map { "This is what somebody says in paragraph \($0), and it goes on for some words." }.joined(separator: "\n\n"))
        episodes.start(id, title: "一期播客")
        await episodes.finished()
        #expect(world.asked.count == Episodes.mostQuestions && episodes.job(id)?.state == .failed && episodes.job(id)?.words.contains("400次") == true, "\(world.asked.count) \(episodes.job(id)?.words ?? "")")
        // What is there stays, and only another wish of the person goes on.
        #expect(try await body(session, id).body.contains("## 整理稿"))
        episodes.resume()
        await episodes.finished()
        #expect(world.asked.count == Episodes.mostQuestions)
        #expect(episodes.job(id)?.words.contains("停在「") == true)
        // What was paid for is not asked again, also when a question came twice in one attempt.
        episodes.retry(id)
        await episodes.finished()
        #expect(world.asked.count == 2 * Episodes.mostQuestions && Set(world.asked).count > Episodes.mostQuestions + 100, "\(world.asked.count) \(Set(world.asked).count)")
    }

    /// Nobody taps anything when a network comes back.
    @Test func anInterruptionGivesNoNewQuestions() async throws {
        let lost = OSAllocatedUnfairLock(initialState: 0)
        world.answers { prompt in
            if lost.withLock({ $0 += 1; return $0 % 150 == 0 }) { throw URLError(.notConnectedToInternet) }
            if prompt.contains("单集标题：") || prompt.contains("你是转写编辑") { return try Self.good(prompt) }
            return prompt.contains("你是专业译者") ? "没有编号。" : (0..<700).map { "This is the edited paragraph number \($0) of the talk." }.joined(separator: "\n\n")
        }
        var session = session()
        try choose(session)
        let id = try await podcast(session, words: (0..<900).map { "This is what somebody says in paragraph \($0), and it goes on for some words." }.joined(separator: "\n\n"))
        session.episodes!.start(id, title: "一期播客")
        for _ in 0..<8 {
            await session.episodes!.finished()
            // As after a restart.
            session = self.session()
            session.episodes!.resume()
        }
        await session.episodes!.finished()
        // Every 150th never left the phone.
        #expect(world.asked.count - world.asked.count / 150 == Episodes.mostQuestions && session.episodes!.job(id)?.state == .failed, "\(world.asked.count) \(session.episodes!.job(id)?.words ?? "")")
    }

    @Test func aSecondAnswerToTheSameQuestionIsKeptToo() async throws {
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session), number = OSAllocatedUnfairLock(initialState: 0)
        world.answers { _ in number.withLock { $0 += 1; return "回答\($0)" } }
        let client = try episodes.chosen(), first = episodes.ask(.article(id), client)
        let one = try await [first("问", 100, 1), first("问", 100, 1)]
        #expect(one == ["回答1", "回答2"], "\(one)")
        let again = episodes.ask(.article(id), client)
        let two = try await [again("问", 100, 1), again("问", 100, 1), again("问", 100, 1)]
        #expect(two == ["回答1", "回答2", "回答3"], "\(two)")
        // One that got no answer leaves its place to the next.
        world.answers { _ in if number.withLock({ $0 += 1; return $0 == 4 }) { throw URLError(.timedOut) }; return "另一个" }
        let third = episodes.ask(.article(id), client)
        await #expect(throws: (any Error).self) { try await third("再问", 100, 1) }
        #expect(try await third("再问", 100, 1) == "另一个")
        let asked = world.asked.count, fourth = episodes.ask(.article(id), client)
        #expect(try await fourth("再问", 100, 1) == "另一个" && world.asked.count == asked)
    }

    @Test func automaticWorkHasADailyLimit() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes), feed = Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1)
        try choose(session)
        episodes.assistant.isAutomatic = true
        func new(_ name: String) async throws -> String {
            try #require(try await session.library!.take(FeedItem(title: name, link: "https://example.com/" + name, text: String(repeating: "这是一句正文。", count: 100), key: name), of: feed, at: .now))
        }
        // One without its captions costs nothing and takes no place.
        world.fail("https://www.youtube.com/youtubei/v1/player?prettyPrint=false", FeedSource.Refused(status: 500))
        episodes.arrived(try await collected(session), title: "没有字幕")
        for number in 0..<32 { episodes.arrived(try await new("a\(number)"), title: "a\(number)") }
        episodes.resume()
        await episodes.finished()
        #expect(world.asked.count == 30 && episodes.halt?.contains("30篇") == true && episodes.jobs.count { $0.state == .waiting } == 3)
        // The person's own wish goes on, and so does the rest after a tap.
        let mine = try await new("mine")
        episodes.start(mine, title: "mine")
        await episodes.finished()
        #expect(episodes.job(mine)?.state == .done && world.asked.count == 31 && episodes.halt != nil)
        // Also after its network was lost, by itself and without the rest.
        world.answers { _ in throw URLError(.notConnectedToInternet) }
        let other = try await new("other")
        episodes.start(other, title: "other")
        await episodes.finished()
        #expect(episodes.job(other)?.state == .waiting)
        world.answers(Self.good)
        episodes.resume()
        await episodes.finished()
        #expect(episodes.job(other)?.state == .done && world.asked.count == 33 && episodes.isFull)
        // The limit outlives a restart.
        let later = self.session()
        #expect(later.episodes!.loadList() && later.episodes!.isFull)
        let list = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: root.appending(path: "Local/jobs.json"))) as? [String: Any])
        #expect((list["spent"] as? [Any])?.count == 30)
        episodes.goOn()
        await episodes.finished()
        #expect(world.asked.count == 35 && episodes.halt == nil)
    }

    /// The day counts from each article, also when Spark was opened again in between.
    @Test func thePlacesOfYesterdayAreFreeAgain() async throws {
        world.answers(Self.good)
        let folder = root.appending(path: "Local"), feed = Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func work(_ name: String, _ ages: [Double]) async throws -> Episodes {
            let spent = ages.map { String(Date(timeIntervalSinceNow: -$0).timeIntervalSinceReferenceDate) }.joined(separator: ",")
            try Data(#"{"jobs":[],"spent":[\#(spent)]}"#.utf8).write(to: folder.appending(path: "jobs.json"))
            let session = session(), episodes = try #require(session.episodes)
            try choose(session)
            episodes.assistant.isAutomatic = true
            let id = try #require(try await session.library!.take(FeedItem(title: name, link: "https://example.com/" + name, text: String(repeating: "这是一句正文。", count: 100), key: name), of: feed, at: .now))
            episodes.arrived(id, title: name)
            episodes.resume()
            await episodes.finished()
            return episodes
        }
        #expect(try await work("a", Array(repeating: 3600, count: 30)).isFull && world.asked.isEmpty)
        let free = try await work("b", Array(repeating: 90_000, count: 5) + Array(repeating: 3600, count: 29))
        #expect(!free.isFull && world.asked.count == 1)
    }

    @Test func theNamesOfAnEarlierTryStay() async throws {
        offerCaptions()
        // The names do not come the first time, which says nothing about the speakers.
        world.answers { prompt in
            guard !prompt.contains("你是转写编辑") else { throw URLError(.timedOut) }
            return try Self.good(prompt)
        }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        world.page("https://example.com/feed", "")
        let id = try #require(try await session.library!.take(FeedItem(title: "一期", link: "https://www.youtube.com/watch?v=" + Self.video, text: "", key: "v", video: Self.video),
                                                              of: Feed(title: "播客", kind: "播客", address: "https://example.com/feed", start: 1), at: .now))
        episodes.start(id, title: "一期")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed && world.asked.count == 2, "\(world.asked.count) \(episodes.job(id)?.words ?? "")")
        #expect(try await body(session, id).body.contains("## 小结"))
        // Now the names come, but not the text.
        world.answers { prompt in
            guard prompt.contains("你是转写编辑") else { throw URLError(.timedOut) }
            return "1: 主持人\n2: 小林"
        }
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed)
        // Another title and other names would ask for everything once more.
        let now = try await body(session, id)
        _ = try await #require(session.local).writer.save(id: id, base: now.rev, request: UUID().uuidString, title: "换了标题", body: now.body)
        world.answers { prompt in prompt.contains("你是转写编辑") ? "1: 别人\n2: 另一个" : try Self.good(prompt) }
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done && world.asked.count { $0.contains("你是转写编辑") } == 2 && world.asked.count { $0.contains("单集标题：") } == 1,
                "\(episodes.job(id)?.words ?? "") \(world.asked.map { $0.prefix(30) })")
        #expect(world.asked.last?.contains("主持人、小林") == true && world.asked.last?.contains("换了标题") == false)
    }

    /// A service that failed says nothing about the speakers, however often it does.
    @Test func aServiceThatFailsTwiceDoesNotTakeTheNamesForGood() async throws {
        offerCaptions()
        world.answers { prompt in
            guard prompt.contains("单集标题：") else { throw URLError(.timedOut) }
            return try Self.good(prompt)
        }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try #require(try await session.library!.take(FeedItem(title: "一期", link: "https://www.youtube.com/watch?v=" + Self.video, text: "", key: "v", video: Self.video),
                                                              of: Feed(title: "播客", kind: "播客", address: "https://example.com/feed", start: 1), at: .now))
        episodes.start(id, title: "一期")
        await episodes.finished()
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed && world.asked.count { $0.contains("你是转写编辑") } == 2, "\(world.asked.map { $0.prefix(20) })")
        world.answers(Self.good)
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done && world.asked.last?.contains("主持人、小林") == true)
    }

    /// What was written without names is paid for, so the rest is asked for without them too.
    @Test func aTextWithoutNamesIsNotPaidForTwice() async throws {
        let talk = (0..<30).map { "This is what somebody says in paragraph \($0), and it goes on for some more words." }.joined(separator: "\n\n")
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await podcast(session, words: talk)
        world.answers { prompt in
            if prompt.contains("你是转写编辑") || prompt.contains("你是专业译者") { throw URLError(.timedOut) }
            return prompt.contains("单集标题：") ? try Self.good(prompt) : talk
        }
        episodes.start(id, title: "一期")
        await episodes.finished()
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.words.contains("译文没有写全") == true, "\(episodes.job(id)?.words ?? "")")
        let before = world.asked.count
        world.answers { prompt in
            if prompt.contains("你是转写编辑") { return "1: 主持人\n2: 小林" }
            return prompt.matches(of: /(?m)^\[(\d+)\] This/).map { "[\($0.1)] 这一段说的是怎样安排时间，也说了读书。" }.joined(separator: "\n\n")
        }
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done && world.asked[before...].allSatisfy { $0.contains("你是专业译者") }, "\(episodes.job(id)?.words ?? "") \(world.asked[before...].map { $0.prefix(20) })")
    }

    @Test func anArticleThatEndsSparkIsNotTriedForEver() async throws {
        let file = root.appending(path: "Local/jobs.json"), asked = OSAllocatedUnfairLock(initialState: 0), text = String(repeating: "这是一句正文。", count: 100)
        /// Leaves Spark in the middle of a question, `before` it was answered or after its first answer. The list on the disk is what the next start finds.
        func ended(_ session: MobileSession, _ id: String, away: Bool = false) async throws {
            world.answers { _ in asked.withLock { $0 += 1 }; Thread.sleep(forTimeInterval: 0.3); throw URLError(.notConnectedToInternet) }
            let before = asked.withLock { $0 }
            #expect(await until { asked.withLock { $0 } > before })
            if away { session.episodes!.leave() }
            let list = try Data(contentsOf: file)
            await session.episodes!.finished()
            try list.write(to: file)
        }
        var session = session()
        try choose(session)
        let item = InboxItem(title: "坏的", text: text), id = item.id.uuidString.lowercased()
        try await session.library!.collect(item, files: [])
        session.episodes!.start(id, title: "坏的")
        try await ended(session, id)
        // Ended while nobody looked at it: that happens to every app.
        for _ in 0..<4 {
            session = self.session()
            session.episodes!.resume()
            try await ended(session, id, away: true)
        }
        for _ in 0..<2 {
            session = self.session()
            session.episodes!.resume()
            try await ended(session, id)
        }
        session = self.session()
        session.episodes!.resume()
        #expect(session.episodes!.job(id)?.state == .failed && session.episodes!.job(id)?.words.contains("3次") == true && !session.episodes!.isWorking)
        // Back on the screen it counts again.
        world.answers { _ in Thread.sleep(forTimeInterval: 0.3); throw URLError(.notConnectedToInternet) }
        session.episodes!.retry(id)
        #expect(await until { session.episodes!.job(id)?.begun == 1 })
        session.episodes!.leave()
        #expect(session.episodes!.job(id)?.begun == 0)
        session.episodes!.comeBack()
        #expect(session.episodes!.job(id)?.begun == 1)
        await session.episodes!.finished()
        // The person may still want it.
        world.answers(Self.good)
        session.episodes!.retry(id)
        await session.episodes!.finished()
        #expect(session.episodes!.job(id)?.state == .done)
    }

    @Test func anAnswerPutsWhatEndedSparkBehindIt() async throws {
        offerCaptions()
        let folder = root.appending(path: "Local"), item = InboxItem(title: "https://www.youtube.com/watch?v=" + Self.video, address: "https://www.youtube.com/watch?v=" + Self.video), id = item.id.uuidString.lowercased()
        try await LocalLibrary(folder).collect(item, files: [])
        try Data(#"{"jobs":[{"id":"\#(id)","wish":"5B1E7C0E-0F0B-4C58-9E0D-1B9A3C1D2E3F","title":"一期","state":"running","words":"正在写小结","isAutomatic":false,"isWordless":false,"changed":800000000,"begun":2}]}"#.utf8).write(to: folder.appending(path: "jobs.json"))
        let session = session(), episodes = try #require(session.episodes), seen = OSAllocatedUnfairLock(initialState: [Int]())
        world.answers { prompt in
            let list = try! JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "jobs.json"))) as! [String: Any]
            let begun = (list["jobs"] as! [[String: Any]])[0]["begun"] as? Int ?? 0
            seen.withLock { $0.append(begun) }
            return try Self.good(prompt)
        }
        try choose(session)
        episodes.resume()
        await episodes.finished()
        // The words alone are worth something, because they are not fetched again.
        #expect(episodes.job(id)?.state == .done && seen.withLock { Set($0) } == [1])
    }

    @Test func workThatEndsInOrderIsNotCounted() async throws {
        offerCaptions()
        world.answers { _ in throw URLError(.notConnectedToInternet) }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let id = try await collected(session)
        episodes.start(id, title: "链接")
        for _ in 0..<5 { await episodes.finished(); episodes.resume() }
        await episodes.finished()
        #expect(episodes.job(id)?.state == .waiting && episodes.job(id)?.begun == nil)
    }

    @Test func namesAreShortAndFew() async throws {
        let answer = (1...200).map { "\($0): " + String(repeating: "名", count: 500) + "\($0)" }.joined(separator: "\n")
        #expect(SpeakerLabels.parse(answer, lo: 1, hi: 200).allSatisfy { $0.1.unicodeScalars.count <= 60 })
        actor Asked { var all = [String](); func add(_ prompt: String) -> Int { all.append(prompt); return all.count } }
        let asked = Asked()
        _ = try await SpeakerLabels.infer(paragraphs: (0..<400).map { (0, "第 \($0) 段") }, title: "题", description: "", showTitle: "", hostName: "") { prompt, _, _ in
            let first = await asked.add(prompt) == 1
            return (first ? 1...200 : 201...400).map { "\($0): 人\($0)" }.joined(separator: "\n")
        }
        let second = await asked.all[1]
        #expect(second.contains("人40）") && !second.contains("人41"))
        #expect(!SpeakerLabels.instruction(mode: "zh", langName: "中文", names: (0..<41).map { "人\($0)" }).contains("本期发言人只有"))
        let words = Transcript(parts: ["甲\n乙", String(repeating: "丙", count: 100)].map { .init(at: 0, text: "说话", speaker: $0) }, language: "zh", origin: .published)
        #expect(words.named?.speakers == ["甲 乙", String(repeating: "丙", count: 60)])
    }

    /// The system itself runs out of stack on nested objects, and the app ends.
    @Test func deeplyNestedFilesAreRefused() async throws {
        func nested(_ depth: Int, _ start: String, _ end: String, _ inner: String = "1") -> Data { Data((String(repeating: start, count: depth) + inner + String(repeating: end, count: depth)).utf8) }
        for (start, end) in [("[", "]"), ("{\"a\":", "}"), ("{\"\\\"\":[", "]}")] {
            #expect(throws: (any Error).self) { try ForeignJSON.object(nested(200_000, start, end)) }
            #expect(throws: (any Error).self) { try ForeignJSON.object(nested(201, start, end)) }
            #expect(throws: Never.self) { try ForeignJSON.object(nested(100, start, end)) }
        }
        let wide = String(repeating: "{\"a\":\"[[[{{{\\\"[\"},", count: 300)
        #expect(throws: Never.self) { try ForeignJSON.object(Data("[\(wide)1]".utf8)) }
        #expect(throws: (any Error).self) { try ForeignJSON.object(String(decoding: nested(300, "{\"a\":", "}"), as: UTF8.self).data(using: .utf16)!) }
        // Where such files come in.
        let deep = nested(5000, "{\"a\":", "}")
        #expect(await Task.detached { Transcript.published(deep, language: nil) }.value == nil)
        let talk = String(repeating: "We talk about books. ", count: 30), segments = "{\"segments\":[{\"startTime\":0,\"body\":\"\(talk)\"}]}"
        #expect(Transcript.published(segments.data(using: .utf16)!, language: nil)?.parts.map(\.text) == [talk.trimmingCharacters(in: .whitespaces)])
        #expect(Transcript.published(Data((segments + "}").utf8), language: nil) == nil)
        #expect(Transcript.published(Data(("[[00:01]] " + talk).utf8), language: nil) != nil)
        #expect(Transcript.published(Data(("[Music] " + talk).utf8), language: nil)?.parts.first?.text.hasPrefix("[Music]") == true)
        #expect(await Task.detached { FeedSource.list(deep) }.value == nil)
        #expect(await Task.detached { ReviewPrompt.claims(in: String(decoding: deep, as: UTF8.self), of: []) }.value.isEmpty)
    }

    @Test func whatAModelLeavesOpenEndsWithItsPart() {
        for open in ["```swift\nlet a", "~~~\n代码", "$$\nx = 1", "\\[\nx", "一句 <!-- 注释"] {
            let blocks = ArticleBlock.parse(EpisodePrompt.contained(open) + "\n\n## 原文\n\n后面的正文")
            #expect(blocks.count >= 3 && blocks.suffix(2).map(\.kind) == [.heading(level: 2, "原文"), .paragraph("后面的正文")], "\(open)")
        }
        // The parser knows only one end of a line, and shows a comment that stands in code.
        #expect(EpisodePrompt.contained("句子\u{2028}```\n后") == "句子\u{2028}```\n后")
        for open in ["```html <!-- x\ncode\n```", "$$ <!--", "\\[\r\nx = 1", "a\r```\rb"] {
            #expect(ArticleBlock.parse(EpisodePrompt.contained(open) + "\n\n## 原文\n\n后面的正文").suffix(2).map(\.kind) == [.heading(level: 2, "原文"), .paragraph("后面的正文")], "\(open)")
        }
        for whole in ["```html\n<!-- 注释 -->\n```\n后", "```\na\n```\n后", "$$x$$\n后", "$$\nx\n$$", "一段\n\n- 两项"] { #expect(EpisodePrompt.contained(whole) == whole) }
    }

    @Test func oneAnswerHidesNothingOfTheNext() async throws {
        let paragraphs = (0..<40).map { (Double($0), "第\($0)段" + String(repeating: "这一段说的是怎样安排时间。", count: 60)) }
        let made = try #require(try await SpeechScript.generate(title: "题", paragraphs: paragraphs, lang: "zh", ask: { prompt, _, _ in
            // Gives the words of the recording back, so that nothing seems to be left out.
            prompt.components(separatedBy: "\"\"\"")[1] + "\n\n```\n没有结尾"
        }))
        let blocks = ArticleBlock.parse(made.text)
        #expect(blocks.count > 4 && blocks.count { if case .code(let text) = $0.kind { text == "没有结尾" } else { false } } == blocks.count / 2)
        // A translation that opens a comment.
        let pieces = ArticleTranslation.pieces("First paragraph here.\n\nSecond paragraph here.")
        let article = ArticleTranslation.joined(pieces, [0: "译文 <!-- 没有结尾"])
        #expect(ArticleBlock.parse(article).contains { $0.kind == .paragraph("Second paragraph here.") })
        #expect(SpeechScript.translationBlock("a", "译\r```").split(separator: "\n").allSatisfy { $0.hasPrefix("> ") })
    }

    @Test func aPassageThatWasLeftOutIsAskedForAgain() async throws {
        // Sentences that share no groups of characters with each other.
        func words(_ from: Int, _ count: Int) -> String { String((from..<from + count).map { Character(Unicode.Scalar(0x4E00 + $0)!) }) }
        let paragraphs = (0..<10).map { (Double($0), words($0 * 300, 300)) }, whole = paragraphs.map(\.1)
        let short = whole.enumerated().filter { $0.offset != 4 }.map(\.element).joined(separator: "\n")
        #expect(SpeechScript.coverage(of: whole.joined(separator: "\n"), in: short).count { $0 < SpeechScript.thinShare } == 1)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let made = try #require(try await SpeechScript.generate(title: "题", paragraphs: paragraphs, lang: "zh", ask: { prompt, _, _ in
            asked.withLock { $0 += 1 }
            return prompt.contains("漏掉了中间的成段内容") ? whole.joined(separator: "\n") : short
        }))
        #expect(made.text.contains(whole[4]) && asked.withLock { $0 } == 2)
        // A model that leaves it out every time gets the words of the recording in its place.
        let stubborn = try #require(try await SpeechScript.generate(title: "题", paragraphs: paragraphs, lang: "zh", ask: { _, _, _ in short }))
        #expect(stubborn.text.contains(whole[4]))
    }

    @Test func whatAModelSaysAboutItsWorkIsTakenOut() {
        let answer = "下面按要求整理。\n\n正文一段。\n\n（本部分在此结束，后续内容将在下一部分继续。）\n\n他说下一部分继续讲。"
        #expect(SpeechScript.withoutRemarks(answer, of: "他说下一部分继续讲。") == "正文一段。\n\n他说下一部分继续讲。")
        for remark in ["**主持人**: 以下是整理后的中文演讲稿正文：", "（以下为整理后的中文正文）", "（注：原始文字记录在此处截断，本部分到此为止。）", "我会按原意整理成中文演讲稿。以下为正文：", "整理如下：", "（以下为夹杂的英文片段的译文）", "（注：原始记录在此处中断。）"] {
            #expect(SpeechScript.withoutRemarks(remark + "\n\n正文。", of: "正文。") == "正文。", "\(remark)")
        }
    }

    @Test func aListOfAnEarlierVersionIsStillRead() async throws {
        let folder = root.appending(path: "Local")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"jobs":[{"id":"a","wish":"5B1E7C0E-0F0B-4C58-9E0D-1B9A3C1D2E3F","title":"旧的","state":"failed","words":"没有做成","isAutomatic":false,"isWordless":false,"changed":800000000}]}"#.utf8).write(to: folder.appending(path: "jobs.json"))
        let session = session()
        session.episodes!.resume()
        #expect(session.episodes!.jobs.map(\.title) == ["旧的"])
    }

    @Test func unclosedMarksDoNotTakeForever() {
        let clock = ContinuousClock()
        for piece in ["[[a", "**a ", "==a ", "[^a", "![[a"] {
            let took = clock.measure { _ = ArticleText.plain(String(repeating: piece, count: 8000)) }
            #expect(took < .seconds(6), "\(piece) \(took)")
        }
        #expect(ArticleText.plain("**粗** ==亮== [[页|名]] [[页]] ![[图.png|300]]") == "粗 亮 名 页 ［图片：图.png］")
    }

    @Test func rollingCaptionsAreReadOnce() {
        let lines = Transcript.cues("WEBVTT\n\n00:01.000 --> 00:02.000\nhello there\n\n00:02.000 --> 00:03.000\nhello there\nhow <c>are</c> you\n\n00:20,000 --> 00:21,000\n&gt;&gt; fine\n")
        #expect(lines.map(\.text) == ["hello there", "how are you", "fine"] && lines.last?.isTurn == true && lines.last?.at == 20)
        #expect(Transcript.parts(lines).map(\.text) == ["hello there how are you", "fine"])
        let named = Transcript.cues("WEBVTT\n\n1\n00:01.000 --> 00:02.000\n<v 小林>你好</v>\n")
        #expect(named.first?.speaker == "小林" && named.first?.text == "你好")
    }

    @Test func whatWasSaidComesBeforeTranslations() {
        func track(_ language: String, _ automatic: Bool) -> Captions.Track { .init(address: language, language: language, isAutomatic: automatic) }
        #expect(Captions.choose([track("ar", true), track("en", true), track("zh-Hans", false)])?.language == "zh-Hans")
        #expect(Captions.choose([track("ar", true), track("en-US", true)])?.language == "en-US")
        #expect(Captions.choose([track("ja", false), track("fr", true)])?.language == "fr")
        #expect(Captions.choose([]) == nil)
        // A Chinese talk of several hours: no mark, nothing recognized, two written tracks.
        #expect(Captions.choose([track("en-GB", false), track("zh-CN", false)])?.language == "zh-CN")
        // What was said comes before a translation that the publisher wrote, and before dubbed voices.
        #expect(Captions.choose([track("zh-Hans", false), track("en", true)])?.language == "en")
        #expect(Captions.choose([track("zh-Hans", false), track("en", true), track("es", true)], spoken: "en")?.language == "en")
        #expect(Captions.choose([track("zh-Hans", false), track("en", false), track("en", true)], spoken: "en")?.isAutomatic == false)
        #expect(Captions.choose([track("en", false), track("ja", true), track("es", true)], spoken: "ja")?.language == "ja")
        let voices: [[String: Any]] = [["audioTrack": ["id": "es.3", "displayName": "Spanish"]], ["audioTrack": ["id": "en.4", "displayName": "English (original)"]]]
        #expect(Captions.spoken(["streamingData": ["adaptiveFormats": voices]]) == "en")
        #expect(Captions.spoken([:]) == nil)
    }

    @Test func aKeyStaysWithItsAddress() throws {
        let assistant = try #require(session().episodes).assistant
        #expect(assistant.choice == nil && assistant.client == nil)
        #expect(assistant.save(ModelChoice(provider: .compatible, model: "m", base: "http://example.com/v1"), key: "k") != nil)
        #expect(assistant.save(ModelChoice(provider: .compatible, model: "m", base: "https://example.com/v1"), key: "") == "请填密钥。")
        #expect(assistant.save(ModelChoice(provider: .compatible, model: "m", base: "https://example.com/v1/"), key: "k") == nil)
        #expect(assistant.save(ModelChoice(provider: .compatible, model: "m", base: "https://other.example/v1"), key: "") != nil)
        #expect(assistant.choice?.base == "https://example.com/v1/")
        #expect(ModelClient.address("https://example.com/v1/")?.absoluteString == "https://example.com/v1/chat/completions")
        assistant.removeKey(.compatible)
        #expect(assistant.choice == nil)
    }

    @Test func answersAreTidied() {
        #expect(ModelClient.tidy("<think>想一想</think>用 Swift 写 3 行，`a 中 b` 不动") == "用Swift写3行，`a 中 b` 不动")
        #expect(EpisodePrompt.linked("在 [1:02:03] 和 [0:05](x)", video: "v") == "在 [1:02:03](https://www.youtube.com/watch?v=v&t=3723s) 和 [0:05](x)")
        #expect(EpisodePrompt.linked("[1:02]", video: nil) == "[1:02]")
    }

    // MARK: The second review

    private func english(_ session: MobileSession) async throws -> String {
        let text = (0..<60).map { "Paragraph \($0) says that good work needs quiet hours and a clear plan for every single day of the week." }.joined(separator: "\n\n")
        return try await podcast(session, text: text + String(repeating: "\n\nMore words follow here so that it counts as spoken text in full length.", count: 100))
    }

    @Test func theTrashEndsThePaidWork() async throws {
        offerCaptions()
        let session = session(), episodes = try #require(session.episodes), id = try await collected(session), library = session.library!
        try choose(session)
        world.answers { prompt in
            let done = DispatchSemaphore(value: 0)
            Task.detached { try? await library.setArchived(id, true); done.signal() }
            done.wait()
            return try Self.good(prompt)
        }
        episodes.start(id, title: "链接")
        await episodes.finished()
        #expect(world.asked.count == 1)
    }

    @Test func aTranslationThatWasRefusedIsAskedForAgain() async throws {
        let session = session(), episodes = try #require(session.episodes), id = try await english(session)
        try choose(session)
        world.answers { prompt in
            if prompt.contains("单集标题：") { return try Self.good(prompt) }
            throw URLError(.timedOut)
        }
        episodes.start(id, title: "一期")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed && episodes.job(id)?.words.contains("译文没有写全") == true, "\(episodes.job(id)?.words ?? "")")
        #expect(try await body(session, id).body.contains("## 小结"))
        world.answers { prompt in
            if prompt.contains("单集标题：") { return try Self.good(prompt) }
            let numbers = prompt.matches(of: /(?m)^\[(\d+)\]\s/).map { String($0.1) }
            return numbers.map { "[\($0)] 这一段说的是好的工作需要安静的时间和清楚的安排，每天都是这样。" }.joined(separator: "\n\n")
        }
        episodes.retry(id)
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done, "\(episodes.job(id)?.words ?? "")")
        #expect(try await body(session, id).body.contains("> 这一段说的是好的工作"))
        #expect(world.asked.filter { $0.contains("单集标题：") }.count == 1)
    }

    @Test func aParagraphThatTheModelRefusesCostsOnlyItself() async throws {
        let one = [1, 2, 3].map { "Paragraph number \($0) speaks about quiet work and clear plans for the coming day." }
        let (found, problem) = try await SpeechScript.translated(one, langName: "英语") { prompt, _, _ in
            if prompt.contains("number 2") { throw ModelClient.Failure("不写", isAboutText: true) }
            return prompt.matches(of: /(?m)^\[(\d+)\]\s/).map { "[\($0.1)] 这一段说的是安静的工作和清楚的安排，每天都是这样。" }.joined(separator: "\n\n")
        }
        #expect(problem == nil && found[2] == nil && !found.isEmpty)
    }

    @Test func aModelThatRefusesEverythingIsNotAskedAgainAndAgain() async throws {
        actor Count { var value = 0; func add() { value += 1 } }
        let count = Count(), many = (0..<200).map { "Paragraph number \($0) " + String(repeating: "speaks about quiet work and clear plans. ", count: 12) }
        let (found, problem) = try await SpeechScript.translated(many, langName: "英语") { _, _, _ in
            await count.add()
            throw ModelClient.Failure("不写", isAboutText: true)
        }
        #expect(found.isEmpty && (problem as? ModelClient.Failure)?.isAboutText == true)
        #expect(await count.value == SpeechScript.batches(many.enumerated().map { ($0.offset, $0.element) }, maxChars: SpeechScript.translateBatch).count)
    }

    @Test func aMissingTranslationIsRememberedWhenTheListIsCleared() async throws {
        let session = session(), episodes = try #require(session.episodes), id = try await english(session)
        try choose(session)
        world.answers { prompt in
            if prompt.contains("单集标题：") { return try Self.good(prompt) }
            throw URLError(.timedOut)
        }
        episodes.start(id, title: "一期")
        await episodes.finished()
        #expect(episodes.job(id)?.state == .failed)
        episodes.clearDone()
        world.answers { prompt in
            if prompt.contains("单集标题：") { return try Self.good(prompt) }
            return prompt.matches(of: /(?m)^\[(\d+)\]\s/).map { "[\($0.1)] 这一段说的是好的工作需要安静的时间和清楚的安排，每天都是这样。" }.joined(separator: "\n\n")
        }
        episodes.start(id, title: "一期")
        await episodes.finished()
        #expect(try await body(session, id).body.contains("> 这一段说的是好的工作"))
        #expect(world.asked.filter { $0.contains("单集标题：") }.count == 1)
    }

    @Test func hostileTextDoesNotHoldUpTheScreen() {
        let clock = ContinuousClock()
        func took(_ work: () -> Void) -> Duration { clock.measure(work) }
        #expect(took { _ = ArticleText.plain("a" + String(repeating: "\\[", count: 50_000)) } < .seconds(2))
        #expect(took { _ = ArticleText.plain(String(repeating: "\\[ ", count: 6000)) } < .seconds(6))
        #expect(took { _ = ArticleText.plain(String(repeating: "`", count: 15_000)) } < .seconds(2))
        #expect(took { _ = Transcript.cues("00:00 --> 00:01\n<v" + String(repeating: " ", count: 100_000)) } < .seconds(2))
        #expect(ArticleText.plain("看 `a**b**` 和 ``c`d`` 与 **粗**") == "看 a**b** 和 c`d 与 粗")
        #expect(ArticleText.plain("`一` `二` **三**") == "一 二 三")
    }

    @Test func aHostThatBreaksOffDoesNotHoldUpTheOthers() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        var item = FeedItem(title: "断了的一期", link: "https://example.com/1", text: "简介", key: "1", audio: "https://example.com/1.mp3", transcript: "https://example.com/1.srt", seconds: 60)
        item.published = .now
        let first = try #require(try await session.library!.take(item, of: Feed(title: "电台", kind: "播客", address: "https://example.com/feed", start: 1), at: .now))
        offerCaptions()
        let second = try await collected(session)
        world.fail("https://example.com/1.srt", URLError(.networkConnectionLost))
        episodes.start(first, title: "一")
        episodes.start(second, title: "二")
        await episodes.finished()
        #expect(episodes.job(first)?.state == .failed && episodes.job(second)?.state == .done)
        #expect(episodes.job(first)?.isWordless == false)
    }

    @Test func aNewEpisodeWaitsForItsTranscript() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        episodes.assistant.isAutomatic = true
        var item = FeedItem(title: "新的一期", link: "https://example.com/1", text: "简介", key: "1", audio: "https://example.com/1.mp3", transcript: "https://example.com/1.srt", seconds: 60)
        item.published = .now
        let id = try #require(try await session.library!.take(item, of: Feed(title: "电台", kind: "播客", address: "https://example.com/feed", start: 1), at: .now))
        world.fail("https://example.com/1.srt", FeedSource.Refused(status: 503))
        episodes.arrived(id, title: "新的一期")
        episodes.resume()
        await episodes.finished()
        #expect(episodes.job(id)?.state == .waiting && world.asked.isEmpty)
        world.fail("https://example.com/1.srt", nil)
        world.page("https://example.com/1.srt", "1\n00:00:01,000 --> 00:00:05,000\n\(Self.spoken)\(Self.spoken)\n")
        episodes.resume()
        await episodes.finished()
        #expect(episodes.job(id)?.state == .done)
    }

    @Test func afterThreeFailuresOnlyThePersonsOwnWishGoesOn() async throws {
        world.answers { _ in throw URLError(.badServerResponse) }
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        episodes.assistant.isAutomatic = true
        var ids = [String]()
        for name in ["a", "b", "c", "d", "e", "f"] {
            let item = FeedItem(title: name, link: "https://example.com/" + name, text: String(repeating: "这是一句正文。", count: 100), key: name)
            ids.append(try #require(try await session.library!.take(item, of: Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1), at: .now)))
        }
        for id in ids.dropLast() { episodes.arrived(id, title: id) }
        episodes.resume()
        await episodes.finished()
        #expect(episodes.halt != nil)
        world.answers(Self.good)
        let before = world.asked.count
        episodes.start(ids[5], title: "f")
        await episodes.finished()
        #expect(episodes.job(ids[5])?.state == .done && world.asked.count == before + 1)
        #expect(episodes.jobs.filter { $0.state == .waiting }.count == 2 && episodes.halt != nil)
        episodes.goOn()
        await episodes.finished()
        #expect(episodes.jobs.filter { $0.state == .waiting }.isEmpty)
    }

    @Test func stoppingKeepsWhatWasPaidFor() async throws {
        offerCaptions()
        let session = session(), episodes = try #require(session.episodes), id = try await collected(session)
        try choose(session)
        world.answers { prompt in
            guard prompt.contains("单集标题：") else { throw URLError(.notConnectedToInternet) }
            return try Self.good(prompt)
        }
        episodes.start(id, title: "链接")
        await episodes.finished()
        episodes.remove(id)
        try await Task.sleep(for: .milliseconds(50))
        world.answers(Self.good)
        episodes.start(id, title: "链接")
        await episodes.finished()
        #expect(world.asked.filter { $0.contains("单集标题：") }.count == 1)
    }

    @Test func aPageThatAsksForALoginIsNoTranscript() throws {
        let page = "<html><body><p>" + String(repeating: "Please sign in to read this page. ", count: 12) + "</p></body></html>"
        #expect(Transcript.published(Data(page.utf8), language: nil, seconds: 3600) == nil)
        let file = "1\n00:00:01,000 --> 00:00:05,000\n" + Self.spoken + Self.spoken + "\n"
        for encoding in [String.Encoding.utf16, .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))] {
            #expect(Transcript.published(try #require(file.data(using: encoding)), language: nil)?.parts.first?.text.hasPrefix("这一段说的是") == true)
        }
    }

    @Test func aSummaryOfTheBeginningSaysSo() async throws {
        world.answers(Self.good)
        let session = session(), episodes = try #require(session.episodes)
        try choose(session)
        let item = FeedItem(title: "长文", link: "https://example.com/a", text: String(repeating: "这是一句正文。", count: 30_000), key: "a")
        let id = try #require(try await session.library!.take(item, of: Feed(title: "报", kind: "信息", address: "https://example.com/feed", start: 1), at: .now))
        episodes.start(id, title: "长文")
        await episodes.finished()
        #expect(try await body(session, id).body.contains("原文的前 57%写成"))
    }

    private func client(_ provider: ModelChoice.Provider, _ answer: @escaping @Sendable ([String: Any]) -> (String, Int)) -> ModelClient {
        ModelClient(choice: .init(provider: provider, model: "m", base: "https://example.com/v1"), key: "k") { request in
            let (text, status) = answer(try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any])
            return (Data(text.utf8), status)
        }
    }

    @Test func answersThatBrokeOffAreNoAnswers() async throws {
        let filtered = client(.compatible) { _ in (#"{"choices":[{"finish_reason":"content_filter","message":{"content":"半句"}}]}"#, 200) }
        await #expect(throws: ModelClient.Failure.self) { _ = try await filtered.complete("问") }
        let refused = client(.anthropic) { _ in (#"{"stop_reason":"refusal","content":[{"type":"text","text":"半句"}]}"#, 200) }
        await #expect(throws: ModelClient.Failure.self) { _ = try await refused.complete("问") }
        #expect(ModelClient.tidy("要点一\n模型用 <think> 标签\n要点二").hasSuffix("要点二"))
        #expect(ModelClient.tidy("想过了</think>好") == "好")
        #expect(ModelClient.tidy("<think>没想完") == "")
    }

    @Test func newerModelsGetTheirOwnNameForTheLimit() async throws {
        let model = client(.compatible) { body in
            body["max_completion_tokens"] == nil ? (#"{"error":{"message":"Unsupported parameter: 'max_tokens'. Use 'max_completion_tokens' instead."}}"#, 400)
                : (#"{"choices":[{"finish_reason":"stop","message":{"content":"好"}}]}"#, 200)
        }
        #expect(try await model.complete("问") == "好")
    }

    @Test func aModelThatAlwaysThinksIsNotAskedTheSameTwice() async throws {
        let limits = OSAllocatedUnfairLock(initialState: [Int]())
        let model = client(.anthropic) { body in
            if body["thinking"] != nil { return (#"{"error":{"message":"thinking cannot be disabled"}}"#, 400) }
            let limit = body["max_tokens"] as! Int
            limits.withLock { $0.append(limit) }
            return (#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"半句"}]}"#, 200)
        }
        await #expect(throws: ModelClient.Failure.self) { _ = try await model.complete("问") }
        #expect(limits.withLock { $0 } == [20_000])
    }
}
