import Foundation
import Testing
@testable import SparkMac

struct YouTubeCaptionConfirmationTests {
    private let url = URL(string: "https://www.youtube.com/watch?v=abcdefghijk")!
    private let now = Date(timeIntervalSince1970: 1_767_830_400) // 2026-01-08 00:00 UTC

    private func empty(_ uploaded: String, duration: Double = 600, page: String? = nil) throws -> Data {
        var info: [String: Any] = [
            "subtitles": [:], "automatic_captions": [:], "formats": [["url": "https://media.invalid/a", "acodec": "opus"]],
            "live_status": "not_live", "availability": "public",
            "upload_date": uploaded, "duration": duration
        ]
        info["webpage_url"] = page
        return try JSONSerialization.data(withJSONObject: info)
    }

    private var available: Data {
        Data(#"{"language":"en","subtitles":{"en":[{"ext":"srt"}]},"automatic_captions":{"en-orig":[{"ext":"vtt"}]}}"#.utf8)
    }

    @Test(arguments: [false, true])
    func manualTrackWinsWhenAvailable(initiallyEmpty: Bool) async throws {
        let first = initiallyEmpty ? try empty("20260108") : available
        var lists = 0
        var waits: [Duration] = []
        let result = try await YouTubeCaptions.confirmedTrack(for: url, now: now, list: {
            lists += 1
            return lists == 1 ? first : available
        }, wait: { waits.append($0) })
        #expect(result.track == .init(code: "en", manual: true, format: "srt"))
        #expect(try YouTubeCaptions.select(result.info) == result.track)
        #expect(lists == (initiallyEmpty ? 2 : 1))
        #expect(waits == (initiallyEmpty ? [.seconds(10)] : []))
    }

    @Test(arguments: ["20260108", "20260101"])
    func recentLongVideoStaysPendingEvenWithAudioAuthorized(uploaded: String) async throws {
        let first = try empty("20251231")
        let listing = try empty(uploaded)
        let input = EpisodeWorker.Input(version: 1, video: "abcdefghijk", allowAudio: true,
                                        stage: "collect", transcript: nil)
        do {
            _ = try await EpisodeWorker.process(input, model: "", timedSubtitles: { url in
                var lists = 0
                var waits: [Duration] = []
                defer {
                    #expect(lists == 2)
                    #expect(waits == [.seconds(10)])
                }
                _ = try await YouTubeCaptions.confirmedTrack(for: url, now: now, list: {
                    lists += 1
                    return lists == 1 ? first : listing
                }, wait: { waits.append($0) })
                throw CancellationError()
            }, transcribe: { _ in
                Issue.record("字幕待生成时不能请求音轨")
                throw CancellationError()
            })
            Issue.record("应返回字幕待生成")
        } catch let error as LibraryWriter.Failure {
            #expect(error.sourceIssue == .pending)
            #expect(error.localizedDescription.contains("字幕待生成"))
        }
    }

    @Test func confirmedEmptyOutsidePendingWindow() async throws {
        let listings = [
            try empty("20251231"),
            try empty("20260109"),
            try empty("20260230"),
            try empty("20260108", duration: 180),
            try empty("20260108", page: "https://www.youtube.com/shorts/abcdefghijk")
        ]
        for listing in listings {
            var lists = 0
            var waits: [Duration] = []
            await #expect(throws: YouTubeCaptions.NoTracks.self) {
                try await YouTubeCaptions.confirmedTrack(for: url, now: now, list: {
                    lists += 1
                    return listing
                }, wait: { waits.append($0) })
            }
            #expect(lists == 2)
            #expect(waits == [.seconds(10)])
        }
    }

    @Test(arguments: [false, true])
    func inconclusiveListDoesNotBecomeConfirmedEmpty(initiallyEmpty: Bool) async throws {
        let first = try empty("20260108")
        var lists = 0
        var waits: [Duration] = []
        do {
            _ = try await YouTubeCaptions.confirmedTrack(for: url, now: now, list: {
                lists += 1
                if initiallyEmpty && lists == 1 { return first }
                return Data("{}".utf8)
            }, wait: { waits.append($0) })
            Issue.record("字幕列表不完整时应保留原错误")
        } catch let error as LibraryWriter.Failure {
            #expect(error.sourceIssue == nil)
            #expect(error.localizedDescription.contains("字幕列表不完整"))
        }
        #expect(lists == (initiallyEmpty ? 2 : 1))
        #expect(waits == (initiallyEmpty ? [.seconds(10)] : []))
    }

    @Test func relistKeepsDurationAndPendingWindow() async throws {
        let first=try empty("20260108")
        let missing=Data(#"{"subtitles":{},"automatic_captions":{},"formats":[{"url":"https://media.invalid/a","acodec":"opus"}],"availability":"public","live_status":"not_live"}"#.utf8)
        for second in [available,missing] {
            var calls=0
            do {
                let result=try await YouTubeCaptions.confirmedTrack(for:url,now:now,list:{
                    calls+=1
                    return calls==1 ? first:second
                },wait:{ _ in })
                #expect(second==available)
                #expect(YouTubeCaptions.duration(result.info)==600)
            } catch let failure as LibraryWriter.Failure {
                #expect(second==missing && failure.sourceIssue == .pending)
            }
            #expect(calls==2)
        }
    }

    @Test func malformedFormatsNeverAuthorizeAudio() async throws {
        let valid = try empty("20251201")
        for formats in ["[1]", "[{}]", #"[{"url":"broken","acodec":"opus"}]"#,
                        #"[{"url":"https://media.invalid/a","acodec":"none"}]"#] {
            let bad = Data(#"{"subtitles":{},"automatic_captions":{},"formats":\#(formats),"availability":"public","live_status":"not_live"}"#.utf8)
            for first in [bad, valid] {
                var calls = 0
                await #expect(throws: LibraryWriter.Failure.self) {
                    try await YouTubeCaptions.confirmedTrack(for: url, now: now, list: {
                        calls += 1
                        return calls == 1 ? first : bad
                    }, wait: { _ in })
                }
                #expect(calls == (first == bad ? 1 : 2))
            }
        }
    }

    @Test func relistErrorIsPreserved() async throws {
        let listing = try empty("20260108")
        var lists = 0
        await #expect(throws: URLError(.timedOut)) {
            try await YouTubeCaptions.confirmedTrack(for: url, now: now, list: {
                lists += 1
                if lists == 1 { return listing }
                throw URLError(.timedOut)
            }, wait: { #expect($0 == .seconds(10)) })
        }
        #expect(lists == 2)
    }

    @Test func cancelledWaitPreventsRelist() async throws {
        let listing = try empty("20260108")
        var lists = 0
        await #expect(throws: CancellationError.self) {
            try await YouTubeCaptions.confirmedTrack(for: url, now: now, list: {
                lists += 1
                return listing
            }, wait: { _ in throw CancellationError() })
        }
        #expect(lists == 1)
    }
}
