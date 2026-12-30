import Foundation
import Testing
@testable import SparkMobile

struct SavedEpisodeTests {
    @Test func explicitIntakeSurvivesRestartAndFollowingTheShow() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = InboxFolder(root.appending(path: "Inbox"))
        let url = "https://youtu.be/123456789ab"
        let library = LocalLibrary(root.appending(path: "Library"))
        var item = try folder.add(title: "试验与交付", address: url, episodeSource: "工程现场")
        item.markEpisode(source: "工程现场", learning: true)
        let first = try await library.collect(item, files: [])
        let reopened = LocalLibrary(root.appending(path: "Library"))
        let saved = try #require(try await reopened.entry(first))
        #expect(saved.category == "播客" && saved.source == "工程现场")
        #expect(saved.video == "123456789ab" && saved.link == url)
        #expect(saved.singleEpisode == true && saved.learningPlaylist == true)
        let groups = try await reopened.gathered("播客", [:], nil)
        #expect(groups.first?.talks.first?.singleEpisode == true)
        #expect(groups.first?.talks.first?.singlePlaylist == true)
        let other = "https://www.youtube.com/watch?v=123456789ab"
        let retry = try folder.add(title: "另一个分享标题", address: other, episodeSource: "工程现场")
        #expect(try await reopened.collect(retry, files: []) == first)
        let feed = Feed(title: "同一档节目", kind: "播客", address: "https://example.org/feed", start: 0)
        let fetched = FeedItem(title: "已订阅", link: other, video: "123456789ab")
        #expect(try await reopened.take(fetched, of: feed, at: .now) == nil)
        #expect(try await reopened.entry(first) == saved)
    }

    @Test func clipsAndIndividualFeedEntriesAreNotImplicitSingles() async throws {
        let library = LocalLibrary(FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let clip = InboxItem(title: "视频剪藏", address: "https://youtu.be/123456789ab")
        let key = try await library.collect(clip, files: [])
        #expect(try await library.entry(key)?.category == "剪藏")
        let feed = Feed(title: "只有一期", kind: "播客", address: "https://example.org/feed", start: 0)
        let fetched = FeedItem(title: "第一期", link: "https://example.org/item", text: "正文")
        _ = try await library.take(fetched, of: feed, at: .now)
        let groups = try await library.gathered("播客", [:], nil)
        #expect(groups.first?.talks.first?.singleEpisode == false)
    }
}
