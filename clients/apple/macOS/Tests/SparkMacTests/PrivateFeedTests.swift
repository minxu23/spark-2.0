import AVFoundation
import Foundation
import Testing
@testable import SparkMac

/// The keys here are made up.
struct PrivateFeedTests {
    private let key = "sampleKey0123456789"

    private func feed(_ address: String = "https://feeds.example.invalid/show.rss?token=sampleKey0123456789") throws -> Subscription {
        try Subscription(title: "私人节目", kind: "播客", url: #require(URL(string: address)), download: true, mediaHost: "media.example.invalid")
    }

    private var xml: Data {
        Data("""
            <rss><channel><item><title>一期</title><guid>ep-1</guid><link>https://www.example.invalid/ep/1?token=\(key)</link>
            <description>介绍 https://www.example.invalid/open 和 https://www.example.invalid/me?auth=abc</description>
            <enclosure url="https://feeds.example.invalid/audio/1.mp3?token=\(key)" type="audio/mpeg"/></item></channel></rss>
            """.utf8)
    }

    @Test func onlyAddressesWithAKeyArePrivate() throws {
        for address in ["https://a.invalid/rss?auth=x1", "https://a.invalid/feed/private/abc.rss", "https://a.invalid/content/eyJhbGciOiJIUzI1NiJ9eyJ0b2tlbiI6IjEyMyJ9.rss"] {
            #expect(try feed(address).isPrivate, "\(address)")
        }
        for address in ["https://a.invalid/podcast/feed.xml", "https://a.invalid/rss?format=xml", "https://a.invalid/d/7b0f5c0e-3a52-4c8e-9d5a-1f2e3d4c5b6a/podcast.rss",
                        "https://www.youtube.com/playlist?list=PL0123456789012345678901234567890123", "https://a.invalid/the-long-story-of-a-show-with-20-words-in-its-name.rss"] {
            #expect(try !feed(address).isPrivate, "\(address)")
        }
        var chosen = try feed("https://a.invalid/podcast/feed.xml")
        chosen.privateFeed = true
        #expect(chosen.isPrivate)
        #expect(try JSONDecoder().decode(Subscription.self, from: JSONEncoder().encode(chosen)).privateFeed == true)
    }

    @Test @MainActor func theKeyNeverReachesANoteAndAudioCanStillBeAdded() async throws {
        let feed = try feed(), location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let entries = try FeedParser().parse(xml, source: feed.url)
        var rows = [FeedResult]()
        // The first try fails, so the audio is still to be added.
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LocalTasks.update(feed, library: library, record: { rows = $0 }, read: { _, _ in entries }, fetch: { _, _, _ in throw URLError(.timedOut) })
        }
        let path = try #require(rows.first).path
        let note = try LibraryWriter.latest(location, path: path)
        #expect(!note.contains(key) && !note.contains("auth=") && note.contains("https://www.example.invalid/open") && note.contains("spark_media: private"))
        #expect(rows.allSatisfy { $0.link?.contains(key) != true })

        let next = try await LocalLibrary.load(LocalLibrary.scan(location))
        _ = try await LocalTasks.update(feed, library: next, read: { _, _ in entries }, fetch: { url, _, _ in
            if url.host == "feeds.example.invalid" { throw MediaMoved(url: URL(string: "https://media.example.invalid/1.mp3?sig=2")!) }
            return .init(data: Data([1, 2, 3]), ext: "mp3")
        })
        let done = try LibraryWriter.latest(location, path: path)
        #expect(done.contains("\naudio_file:") && !done.contains(key) && !done.contains("sig="))
    }

    @Test func redirectsStayInsideTheAllowedPlaces() async throws {
        let feed = try feed(), url = try #require(URL(string: "https://feeds.example.invalid/1.mp3"))
        for target in ["https://elsewhere.invalid/x?secret=1", "http://media.example.invalid/x", "https://media.example.invalid:444/x"] {
            do {
                _ = try await LocalTasks.media(url, feed: feed, limit: 10) { place, _, _ in
                    guard place == url else { return .init(data: Data([1]), ext: "mp3") }
                    throw MediaMoved(url: URL(string: target)!)
                }
                Issue.record("followed \(target)")
            } catch { #expect(!error.localizedDescription.contains("secret")) }
        }
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LocalTasks.media(url, feed: feed, limit: 10) { _, _, _ in throw MediaMoved(url: url) }
        }
    }

    @Test func shortKeysAndEscapedLinksAreFoundToo() throws {
        func entry(_ link: String, _ body: String = "") -> FeedParser.Entry { .init(title: "一期", link: link, body: body, key: "ep") }
        let short = try feed("https://host.invalid/feed/private/AbC123xyz9.rss")
        let shown = short.withoutKeys(entry("https://host.invalid/feed/private/AbC123xyz9/ep/1",
                                            "https://host.invalid/x?a=1&amp;token=Zz9 https://www.host.invalid/open"))
        #expect(shown.link.isEmpty && !shown.body.contains("Zz9") && shown.body.contains("https://www.host.invalid/open"))
        var chosen = try feed("https://host.invalid/f/membersonly/feed.rss")
        chosen.privateFeed = true
        let words = chosen.withoutKeys(entry("https://host.invalid/f/membersonly/1", "membersonly 是普通的词"))
        #expect(words.link.isEmpty && words.body == "membersonly 是普通的词")
        #expect(chosen.withoutKeys(entry("https://host.invalid/ep/1")).link == "https://host.invalid/ep/1")
    }

    @Test @MainActor func waitingRowsHoldNoKeyAndLaterChangesStillAddAudio() async throws {
        var feed = try feed("https://feeds.example.invalid/show.rss?token=sampleKey0123456789")
        feed.mediaHost = SubscriptionDesk.mediaHost("cdn.example.invalid，media.example.invalid")
        #expect(feed.mediaHosts == ["cdn.example.invalid", "media.example.invalid"] && SubscriptionDesk.mediaHost("a.com, nonsense") == nil)
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location)), entries = try FeedParser().parse(xml, source: feed.url)
        let rows = try FeedResult.discover(entries, feed: feed, library: library, previous: [], index: EpisodeIndex(library))
        #expect(rows.count == 1 && rows.allSatisfy { $0.link?.contains(key) != true })
        let path = try LocalTasks.storeResults(feed, library: library, entries: entries, index: EpisodeIndex(library))[0].path

        feed.privateFeed = false
        let next = try await LocalLibrary.load(LocalLibrary.scan(location))
        _ = try await LocalTasks.update(feed, library: next, read: { _, _ in entries }, fetch: { _, _, _ in .init(data: Data([1, 2, 3]), ext: "mp3") })
        #expect(try LibraryWriter.latest(location, path: path).contains("\naudio_file:"))
    }

    @Test @MainActor func audioFromAnotherPlaceIsReported() async throws {
        let feed = try feed(), location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let entries = [FeedParser.Entry(title: "一期", key: "ep-9", enclosure: "https://traffic.example.invalid/9.mp3")]
        await #expect(throws: LibraryWriter.Failure.self) {
            _ = try await LocalTasks.update(feed, library: library, read: { _, _ in entries }, fetch: { _, _, _ in throw URLError(.badURL) })
        }
    }

    @Test func publicFeedsKeepTheirLinks() async throws {
        let feed = try feed("https://feeds.example.invalid/show.rss"), location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let saved = try LocalTasks.storeResults(feed, library: library, entries: FeedParser().parse(xml, source: feed.url), index: EpisodeIndex(library))
        #expect(try LibraryWriter.latest(location, path: saved[0].path).contains("[媒体](<https://feeds.example.invalid/audio/1.mp3"))
    }

    /// Every kind of recording that 1.0 took, made with ffmpeg and read the way transcription reads it.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/ffmpeg")))
    func oldRecordingFormatsCanBeRead() async throws {
        let folder = try WorkflowTests().root()
        let kinds: [(String, [String])] = [
            ("flac", []), ("mp3", []), ("mp4", ["-c:a", "aac"]), ("mpeg", ["-f", "mp3"]), ("mpga", ["-f", "mp3"]), ("m4a", ["-c:a", "aac"]),
            ("ogg", ["-c:a", "flac"]), ("wav", []), ("webm", ["-c:a", "libopus"]), ("opus", ["-c:a", "libopus"]), ("aiff", []), ("aif", []), ("aac", []),
        ]
        for (ending, options) in kinds {
            let file = folder.appendingPathComponent("样例." + ending), audio = folder.appendingPathComponent(ending + "-out.wav")
            try await Transcription.command("/opt/homebrew/bin/ffmpeg", ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=2"] + options + [file.path], timeout: 60)
            #expect(LibraryAsset.types[ending] != nil, "\(ending)")
            try await Transcription.decode(file, to: audio)
            let wave = try AVAudioFile(forReading: audio)
            #expect(abs(Double(wave.length) / wave.fileFormat.sampleRate - 2) < 0.2, "\(ending)")
        }
        // A real MPEG program stream uses the same ending.
        let video = folder.appendingPathComponent("旧录像.mpeg")
        try await Transcription.command("/opt/homebrew/bin/ffmpeg", ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=2:size=64x64:rate=25",
            "-f", "lavfi", "-i", "sine=duration=2", "-c:v", "mpeg2video", "-c:a", "mp2", "-f", "mpeg", video.path], timeout: 60)
        try await Transcription.decode(video, to: folder.appendingPathComponent("video.wav"))
    }
}
