import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// Summaries that the phone writes by itself. Nothing here goes to a network, to a model or to a microphone.
@MainActor @Suite final class EpisodeTests {
    /// Pages and a model that answer as they are told.
    private final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var pages = [String: String](), prompts = [String](), reply: @Sendable (String) throws -> String = { _ in "" }

        func page(_ address: String, _ text: String) { lock.withLock { pages[address] = text } }
        func answers(_ reply: @escaping @Sendable (String) throws -> String) { lock.withLock { self.reply = reply } }
        var asked: [String] { lock.withLock { prompts } }

        var load: Subscriptions.Load {
            { [self] request in
                guard let page = lock.withLock({ pages[request.url!.absoluteString] }) else { throw FeedSource.Refused(status: 404) }
                return (Data(page.utf8), request.url!)
            }
        }
        var model: Assistant.Load {
            { [self] request in
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                let prompt = (body["messages"] as! [[String: Any]])[0]["content"] as! String
                let reply = lock.withLock { prompts.append(prompt); return self.reply }
                let text = try reply(prompt)
                return (try JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop", "message": ["content": text]]]]), 200)
            }
        }
    }

    private final class Keys: KeyStore, @unchecked Sendable {
        private let lock = NSLock()
        private var all = [String: String]()
        func key(_ name: String) -> String? { lock.withLock { all[name] } }
        func set(_ key: String, for name: String) -> Bool { lock.withLock { all[name] = key.isEmpty ? nil : key }; return true }
    }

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

    private func podcast(_ session: MobileSession, audio: Bool = true, text: String = "节目简介。") async throws -> String {
        var item = FeedItem(title: "只有声音的一期", link: "https://example.com/1", text: text, key: "1", audio: audio ? "https://example.com/1.mp3" : "", seconds: 1800)
        item.published = .now
        return try #require(try await session.library!.take(item, of: Feed(title: "电台", kind: "播客", address: "https://example.com/feed", start: 1), at: .now))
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

    @Test func thePublishersCaptionsComeBeforeAutomaticOnes() {
        func track(_ language: String, _ automatic: Bool) -> Captions.Track { .init(address: language, language: language, isAutomatic: automatic) }
        #expect(Captions.choose([track("ar", true), track("en", true), track("zh-Hans", false)])?.language == "zh-Hans")
        #expect(Captions.choose([track("ar", true), track("en-US", true)])?.language == "en-US")
        #expect(Captions.choose([track("ja", false), track("fr", true)])?.language == "fr")
        #expect(Captions.choose([]) == nil)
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
}
