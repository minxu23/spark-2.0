import Foundation
import Testing
@testable import SparkMac

struct CaptionCoverageTests {
    @Test func requiresBothMissingTailThresholds() {
        #expect(!CaptionTimeline.incomplete(last: 0, duration: 119))
        #expect(!CaptionTimeline.incomplete(last: 0, duration: 120))
        #expect(CaptionTimeline.incomplete(last: 0, duration: 121))
        #expect(!CaptionTimeline.incomplete(last: 180, duration: 300))
        #expect(CaptionTimeline.incomplete(last: 179, duration: 300))
        #expect(!CaptionTimeline.incomplete(last: 800, duration: 1000))
        #expect(CaptionTimeline.incomplete(last: 799, duration: 1000))
        #expect(!CaptionTimeline.incomplete(last: 1001, duration: 1000))
        #expect(!CaptionTimeline.incomplete(last: 0, duration: 0))
        #expect(!CaptionTimeline.incomplete(last: -1, duration: 1000))
    }

    @Test func duplicateVTTTextStillExtendsCoverage() throws {
        let data = Data("""
            WEBVTT

            00:01.000 --> 00:02.000
            First line

            02:00.000 --> 03:01.000 align:start
            \u{20}\u{20}
            First line

            03:01.000 --> 04:59.000
            \u{20}\t
            <c></c>
            """.utf8)
        var timeline = try #require(OfflineCapture.parseCaptionData(data, format: "vtt"))
        #expect(timeline.lines == ["First line"])
        #expect(timeline.seconds == [1])
        #expect(timeline.lastCueEnd == 181)
        #expect(timeline.original?.data == data)
        #expect(!timeline.coverageGap)
        timeline.duration = 301
        #expect(!timeline.coverageGap)
        timeline.duration = 302
        #expect(timeline.coverageGap)
    }

    @Test func usesFurthestTextCueEndForOverlappingSRT() throws {
        let data = Data("""
            1
            00:02:00,100 --> 00:03:40,500
            First line

            2
            00:02:12,000 --> 00:03:35,000
            Second line
            """.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        var timeline = try #require(OfflineCapture.parseCaptionData(data, format: "srt"))
        #expect(timeline.lines == ["First line", "Second line"])
        #expect(timeline.seconds == [120, 132])
        #expect(timeline.lastCueEnd == 220)
        timeline.duration = 340
        #expect(!timeline.coverageGap)
        timeline.duration = 341
        #expect(timeline.coverageGap)
    }

    @Test func commentedOutCuesCannotCompleteATruncatedVideo() throws {
        let data = Data("WEBVTT\n\n00:00.000 --> 01:00.000\nNOTE spoken\n\nNOTE draft\n14:59.000 --> 15:00.000\nHidden\n".utf8)
        var timeline = try #require(OfflineCapture.parseCaptionData(data, format: "vtt"))
        timeline.duration = 900
        #expect(timeline.lines == ["NOTE spoken"])
        #expect(timeline.lastCueEnd == 60)
        #expect(timeline.coverageGap)
    }

    @Test func noCoverageGapWithoutCueEnd() {
        let timeline = CaptionTimeline(lines: ["First line"], seconds: [0], duration: 900)
        #expect(!timeline.coverageGap)
        let data = Data("WEBVTT\n\n00:00.000 --> 05:00.000\n   \n<c></c>".utf8)
        #expect(OfflineCapture.parseCaptionData(data, format: "vtt") == nil)
    }
}
