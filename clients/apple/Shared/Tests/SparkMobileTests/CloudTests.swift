import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The page 「云端」, and what the person downloads from it.
@MainActor @Suite final class CloudTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-cloud-" + UUID().uuidString)
    private let service = ArticleService()
    private var held = [MobileSession]()

    deinit { try? FileManager.default.removeItem(at: root) }

    private func connect(syncs: Bool = false, visits: Bool = true) async throws -> (local: Connection, sync: LibrarySync, library: LocalLibrary) {
        await service.base.set {
            $0.state = "allowed"
            $0.abilities = ["library": ["version": 1, "labels": true, "filters": true, "lists": true, "brief": false, "visits": visits, "sizes": visits] as [String: Any],
                            "continuity": ["version": 1, "personal": true] as [String: Any]]
        }
        let session = MobileSession(store: MemoryStore(), notes: root.appending(path: "Reading"), library: LocalLibrary(root.appending(path: "Local")),
                                    readPage: { _ in throw URLError(.notConnectedToInternet) }, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        held.append(session)
        session.showLibrary()
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { session.connection != nil })
        let local = try #require(session.local), sync = try #require(session.librarySync)
        sync.pauses = (change: 0.01, whole: 60, retry: 0.02)
        sync.turn(syncs)
        #expect(await until { local.guests?.last != nil && (!syncs || sync.last != nil && !sync.isWorking) })
        return (local, sync, try #require(session.library))
    }

    /// A meeting with three talks, a programme with two episodes and one article.
    private func fill() async {
        await service.set {
            for (place, name) in ["甲", "乙", "丙"].enumerated() {
                $0.articles["talk-\(place)"] = .init(title: "议题\(name)", body: "正文\(name)", category: "会议", source: "示例大会", updated: 200 + place, size: 1000)
            }
            $0.articles["show-1"] = .init(title: "第一期", body: "整理稿一", category: "播客", source: "示例节目", link: "https://www.youtube.com/watch?v=abcdefghijk", updated: 50,
                                          isEpisode: true, video: "abcdefghijk", notes: "## 要点\n\n小结一", size: 500)
            $0.articles["show-2"] = .init(title: "第二期", body: "整理稿二", category: "播客", source: "示例节目", updated: 300, isEpisode: true, page: "https://example.invalid/show", notes: "小结二", size: 500)
            $0.articles["note"] = .init(title: "单篇", body: "正文", category: "剪藏", updated: 60, size: 300)
            $0.articles["report"] = .init(title: "报告", body: "引文", category: "报告", updated: 400)
            $0.articles["given"] = .init(title: "别人的", body: "正文", shared: true, owner: "friend", updated: 400)
        }
    }

    private func items(_ local: Connection) async throws -> [ShelfItem] {
        let shelf = try #require(try await local.cloud())
        return (shelf.new + shelf.earlier).flatMap(\.items)
    }

    @Test func aBatchIsOneRow() async throws {
        await fill()
        await service.set { $0.since = 100 }
        let (local, _, _) = try await connect(), shelf = try #require(try await local.cloud())
        #expect(shelf.new.map(\.name) == ["示例节目", "示例大会"] && shelf.new.map(\.items.count) == [1, 3])
        #expect(shelf.new[1].about == "议题丙" && shelf.new[1].sort == .meeting)
        #expect(shelf.earlier.map(\.name) == ["", "示例节目"])
        #expect(shelf.count(nil) == 4 && shelf.count(.meeting) == 3 && shelf.count(.show) == 1 && shelf.count(.article) == 0)
        #expect(shelf.rows(.article).earlier.first?.items.first?.title == "单篇")
        #expect(shelf.new[1].items.compactMap(\.size) == [1000, 1000, 1000])
        #expect(local.guests?.since == 100 && local.cloudWords == "4 篇新")
        // A search in this part finds nothing of others.
        let list = local.list(ShelfFilter(list: .cloud))
        await list.reload()
        #expect(list.items.count == 6)
    }

    /// An older service says neither when the phone was here nor how large anything is.
    @Test func anOlderServiceShowsEverything() async throws {
        await fill()
        let (local, _, _) = try await connect(visits: false), shelf = try #require(try await local.cloud())
        #expect(await !service.operations.contains("visit"))
        #expect(shelf.new.isEmpty && shelf.count(nil) == 6 && local.cloudWords == "6 篇")
    }

    @Test func whatThisPhoneBroughtThereIsNotNew() async throws {
        await service.set { $0.since = 100 }
        let (local, sync, library) = try await connect()
        _ = try await library.collect(InboxItem(title: "手机上的", text: "想法"), files: [])
        sync.turn(true)
        #expect(await until { sync.last != nil && !sync.isWorking })
        await service.set { for id in $0.articles.keys { $0.articles[id]?.updated = 500 } }
        await local.refreshGuests()
        #expect(local.guests?.tally.all == 1 && local.guests?.tally.new == 0)
    }

    @Test func aBatchComesToThePhoneOnce() async throws {
        await fill()
        let (local, sync, library) = try await connect()
        sync.take(try await items(local))
        #expect(await until { sync.download?.isOver == true })
        #expect(sync.download?.done == 6 && sync.download?.failed == [] && sync.downloadProblem == nil)
        #expect(try await library.all().count == 6)
        // Nothing was asked of the person for this, and nothing went to the service.
        #expect(!sync.isOn)
        #expect(await !service.operations.contains("put"))
        let episode = try #require(try await library.whole("episode-show-1"))
        #expect(episode.body == "原网页：https://www.youtube.com/watch?v=abcdefghijk\n\n## 小结\n\n## 要点\n\n小结一\n\n## 整理稿\n\n整理稿一")
        #expect(try await library.entry("episode-show-2")?.link == "https://example.invalid/show")
        // Every one stands there once, and is here now.
        #expect(await until { (try? await self.items(local))?.allSatisfy { $0.away == nil } == true })
        #expect(try await items(local).count == 6)
        await service.forgetOperations()
        sync.take(try await items(local))
        #expect(await !service.operations.contains { ["read", "reader"].contains($0) })

        // With the sync turned on later nothing doubles on either side.
        sync.turn(true)
        #expect(await until { sync.last != nil && !sync.isWorking })
        #expect(try await library.all().count == 6)
        #expect(await service.articles.count == 8)
        #expect(await !service.operations.contains("put"))
    }

    @Test func cancellingKeepsWhatCame() async throws {
        await fill()
        let (local, sync, library) = try await connect(), all = try await items(local).filter { $0.category == "会议" }
        await service.set { $0.reading = { [weak sync] in
            // While the second one is on its way.
            await MainActor.run { if sync?.download?.done == 1 { sync?.cancelDownload() } }
        } }
        sync.take(all)
        #expect(sync.progress(of: all)?.done == 0 && sync.progress(of: all)?.all == 3)
        #expect(await until { sync.download == nil })
        try await Task.sleep(for: .milliseconds(100))
        // The one that was on its way may still arrive, and nothing after it.
        #expect((1...2).contains(try await library.all().count))
        await service.set { $0.reading = nil }
        sync.take(try await items(local).filter { $0.category == "会议" })
        #expect(await until { sync.download?.isOver == true })
        #expect(try await library.all().count == 3)
    }

    @Test func briefDurationSurvivesDownload() async throws {
        await service.set {
            $0.articles["audio"] = .init(title: "短音频", body: "音频正文", category: "播客", source: "节目", isEpisode: true, page: "https://example.invalid/audio", seconds: 179, published: 75)
            $0.articles["full"] = .init(title: "整三分钟", body: "视频正文", category: "播客", source: "节目", isEpisode: true, video: "abcdefghijk", seconds: 180)
            $0.articles["old"] = .init(title: "未提供时长", body: "旧版正文", category: "播客", source: "节目", isEpisode: true)
        }
        let (local, sync, library) = try await connect()
        func check(_ group: Gathering) {
            #expect(group.shorts.map(\.title) == ["短音频"])
            #expect(group.shorts.first?.seconds == 179)
            #expect(group.talks.map(\.title).sorted() == ["整三分钟", "未提供时长"])
            #expect(group.talks.first { $0.title == "整三分钟" }?.seconds == 180)
        }
        let rows = try await items(local)
        check(try #require(MediaIndex.remoteGroups(rows, kind: .podcast).first))
        check(try #require(try await local.gathered("播客")?.first))
        sync.take(rows)
        #expect(await until { sync.download?.isOver == true })
        #expect(sync.download?.done == 3)
        #expect(try await library.entry("episode-audio")?.seconds == 179)
        #expect(try await library.entry("episode-full")?.seconds == 180)
        #expect(try await library.entry("episode-audio")?.published == 75)
        #expect(try await library.entry("episode-old")?.published == nil)
        check(try #require(try await library.gathered("播客", [:], nil).first))
        let original = try #require(try await library.entry("episode-old"))
        await service.set {
            $0.articles["old"]?.seconds = 117
            $0.articles["old"]?.published = 98
        }
        sync.take(rows.filter { $0.id == "old" })
        #expect(await until { sync.download?.isOver == true })
        let filled = try #require(try await library.entry("episode-old"))
        #expect(filled.seconds == 117 && filled.published == 98)
        #expect(filled.rev == original.rev && filled.updated == original.updated)
    }

    @Test func measuredLengthReplacesFeedEstimateWithoutLosingPublishTime() async throws {
        let (_, _, library) = try await connect()
        let item = LocalLibrary.Brought(title: "节目", body: "正文", category: "播客", source: "节目",
                                       updated: 300, link: nil, files: [], origin: nil, seconds: 200, published: 75)
        let id = "episode-measured"
        _ = try await library.bring(item, as: id, over: nil)
        var words = Transcript(parts: [.init(at: 0, text: "试验")], language: "zh", origin: .published)
        words.seconds = 170
        _ = try await library.keep(words, of: id)
        words.seconds = 0
        _ = try await library.keep(words, of: id)
        let entry = try #require(try await library.entry(id))
        #expect(entry.seconds == 170)
        #expect(entry.published == 75)
    }

    @Test func aLaterDurationFillsAnOlderDownloadWithoutChangingIt() async throws {
        await service.set {
            $0.articles["old"] = .init(title: "往期", body: "旧版正文", category: "播客", source: "节目", isEpisode: true)
        }
        let (local, sync, library) = try await connect()
        sync.take(try await items(local))
        #expect(await until { sync.download?.isOver == true })
        let saved = try #require(try await library.entry("episode-old"))
        #expect(saved.seconds == nil)
        await service.set { $0.articles["old"]?.seconds = 125 }
        await local.refreshGuests(anew: true)
        let group = try #require(try await local.gathered("播客")?.first)
        #expect(group.shorts.map(\.title) == ["往期"])
        #expect(group.talks.isEmpty)
        #expect(try await library.entry("episode-old") == saved)
    }

    /// The service read the agenda of the meeting.
    @Test func someTracksOfAMeeting() async throws {
        await service.set {
            for (place, track) in ["电网", "电网", "排水", ""].enumerated() {
                $0.articles["talk-\(place)"] = .init(title: "议题\(place)", body: "整理稿\(place)", category: "会议", source: "示例大会", updated: 200 + place,
                                                     isEpisode: true, page: "https://example.invalid/\(place)", notes: "小结", track: track, number: 4 - place)
            }
        }
        let (local, sync, library) = try await connect()
        func meeting() async throws -> Gathering { try #require(try await local.gathered("会议")?.first) }
        let remote = try #require(MediaIndex.remoteGroups(try await items(local), kind: .meeting).first)
        #expect(remote.tracks.map(\.name) == ["电网", "排水"])
        #expect(remote.talks.map(\.number) == [1, 2, 3, 4])
        let before = try await meeting()
        #expect(before.tracks.map(\.name) == ["电网", "排水"] && before.talks.map(\.number) == [1, 2, 3, 4])
        #expect(try await local.cloud()?.earlier.first?.about == "排水、电网")
        sync.take(before.tracks[0].talks.map(\.item))
        #expect(await until { sync.download?.isOver == true })
        #expect(try await library.all().count == 2)
        // Those that are here now stay in their track.
        #expect(try await library.entry("episode-talk-0")?.track == "电网")
        let after = try await meeting()
        #expect(after.tracks.map(\.name) == ["电网", "排水"] && after.tracks.map(\.talks.count) == [2, 1] && after.talks.count == 4)
        #expect(!after.tracks[0].talks.contains { LibrarySync.canTake($0.item) } && LibrarySync.canTake(after.tracks[1].talks[0].item))
    }

    @Test func itGoesOnWhenTheServiceAnswersAgain() async throws {
        await fill()
        let (local, sync, library) = try await connect()
        await service.set { $0.endsAfter = "read" }
        sync.take(try await items(local))
        #expect(await until { sync.downloadProblem != nil })
        #expect(sync.download?.isOver == false)
        await service.set { $0.away = false }
        #expect(await until { sync.download?.isOver == true })
        #expect(sync.download?.done == 6 && sync.downloadProblem == nil)
        #expect(try await library.all().count == 6)
    }

    /// Spark was ended in the middle.
    @Test func itGoesOnAfterANewStart() async throws {
        await fill()
        var (local, sync, library) = try await connect()
        await service.set { $0.endsAfter = "read" }
        sync.pauses.retry = 600
        sync.take(try await items(local))
        #expect(await until { sync.downloadProblem != nil })
        sync.stop()
        held.removeAll()
        await service.set { $0.away = false }
        (local, sync, library) = try await connect()
        #expect(await until { sync.download == nil || sync.download?.isOver == true })
        #expect(try await library.all().count == 6)
    }

    @Test func oneThatDoesNotComeDoesNotStopTheOthers() async throws {
        await fill()
        let (local, sync, library) = try await connect(), all = try await items(local)
        await service.set { $0.articles["talk-0"] = nil; $0.corrupt = ["talk-1"]; $0.failing = ["note"] }
        sync.take(all)
        #expect(await until { sync.download?.isOver == true })
        #expect(sync.download?.done == 3 && sync.download?.failed.count == 3)
        #expect(try await library.all().count == 3)
    }

    /// While both sides are kept alike the download is a part of that.
    @Test func itWorksBesideTheSync() async throws {
        let (local, sync, library) = try await connect(syncs: true)
        await fill()
        await local.refreshGuests()
        sync.take(try await items(local))
        await sync.run(whole: true)
        #expect(await until { sync.download?.isOver == true && !sync.isWorking })
        #expect(try await library.all().count == 6)
        #expect(await service.articles.count == 8)
    }

    @Test func aDownloadedEpisodeCanBeThrownAwayAndComeBack() async throws {
        await fill()
        let (local, sync, library) = try await connect(), episodes = try await items(local).filter { $0.kind == .job }
        sync.take(episodes)
        #expect(await until { sync.download?.isOver == true })
        try await library.setArchived("episode-show-2", true)
        await local.refreshLists()
        let again = try await items(local).filter { $0.away == .own && $0.kind == .job }
        #expect(again.map(\.id) == ["show-2"])
        sync.take(again)
        #expect(await until { sync.download?.isOver == true })
        #expect(try await library.entry("episode-show-2")?.archived == false)
    }
}
