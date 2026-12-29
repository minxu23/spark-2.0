import Foundation
import Testing
@testable import SparkMac

struct YouTubeCaptionSelectionTests {
    private func listing(
        language: String? = nil,
        manual: [String: String] = [:],
        automatic: [String: String] = [:]
    ) throws -> Data {
        var info: [String: Any] = [
            "subtitles": manual.mapValues { [["ext": $0]] },
            "automatic_captions": automatic.mapValues { [["ext": $0]] },
            "formats": [["url": "https://media.invalid/a", "acodec": "opus"]], "live_status": "not_live", "availability": "public"
        ]
        info["language"] = language
        return try JSONSerialization.data(withJSONObject: info)
    }

    @Test func copiesOfUploadedCaptionsAreNoRecognition() throws {
        let both = ["en-GB": "vtt", "zh-CN": "vtt"]
        let alternate = try listing(manual: both, automatic: ["en-gb": "vtt", "zh_cn": "vtt"])
        #expect(try YouTubeCaptions.select(alternate) == .init(code: "zh-CN", manual: true))
        let copied = try listing(manual: both, automatic: both)
        #expect(try YouTubeCaptions.select(copied) == .init(code: "zh-CN", manual: true))
        let recognized = try listing(manual: both, automatic: ["en": "vtt", "zh-Hans": "vtt"])
        #expect(try YouTubeCaptions.select(recognized) == .init(code: "en-GB", manual: true))
    }

    @Test func ignoresUnrelatedManualAndPrefersUploaderRegionalTrack() throws {
        let unrelated = try listing(language: "en", manual: ["fr": "vtt"],
                                    automatic: ["en-orig": "vtt", "en": "vtt"])
        #expect(try YouTubeCaptions.select(unrelated) == .init(code: "en-orig", manual: false))
        let related = try listing(language: "en", manual: ["en-US": "srt", "fr": "vtt"],
                                  automatic: ["en-orig": "vtt"])
        #expect(try YouTubeCaptions.select(related) == .init(code: "en-US", manual: true, format: "srt"))
    }

    @Test(arguments: ["zh-Hant", "zh-TW", "zh-HK", "zh-MO"])
    func chineseScriptsMatchIndependently(traditional: String) throws {
        let simplified = try listing(language: "zh-Hans", manual: [traditional: "vtt"],
                                     automatic: ["zh-CN-orig": "vtt", "zh-Hans": "vtt"])
        #expect(try YouTubeCaptions.select(simplified).code == "zh-CN-orig")
        let traditionalOnly = try listing(language: traditional, manual: ["zh-CN": "vtt"],
                                          automatic: ["zh-Hant-orig": "vtt", "zh": "vtt"])
        #expect(try YouTubeCaptions.select(traditionalOnly).code == "zh-Hant-orig")
    }

    @Test func exactOriginalWinsOverRegionalOriginalAndOrdinaryAutomatic() throws {
        let data = try listing(language: "en-US", automatic: [
            "en": "vtt", "en-US": "vtt", "en-GB-orig": "vtt", "en-US-orig": "srt", "ko-orig": "vtt"
        ])
        #expect(try YouTubeCaptions.select(data) == .init(code: "en-US-orig", manual: false, format: "srt"))
    }

    @Test func usesOrdinarySourceTrackBeforeDubbedRecognition() throws {
        let data = try listing(language: "ko", automatic: ["ko": "vtt", "en-orig": "vtt"])
        #expect(try YouTubeCaptions.select(data).code == "ko")
    }

    @Test(arguments: ["ar", "bn"])
    func originalVoiceWinsOverTheDubOfTheDefaultFormat(dub: String) throws {
        // As YouTube answered for v12aSIZIXUs on 2026-12-25.
        var info = try #require(JSONSerialization.jsonObject(with: listing(language: dub, automatic: [
            "\(dub)-orig": "vtt", dub: "vtt", "en": "vtt", "en-orig": "vtt", "zh-Hans": "vtt"
        ])) as? [String: Any])
        info["formats"] = [
            ["format_id": "18", "language": dub, "language_preference": -1, "acodec": "mp4a.40.2"],
            ["format_id": "140-20", "language": "en-US", "language_preference": 10, "format_note": "English (US) original (default), medium"]
        ]
        #expect(try YouTubeCaptions.select(JSONSerialization.data(withJSONObject: info)) == .init(code: "en-orig", manual: false))
    }

    @Test func writtenTrackOfTheSourceWinsOverAWrittenTranslation() throws {
        let data = try listing(language: "en-US", manual: ["en": "vtt", "zh-Hans": "vtt"])
        #expect(try YouTubeCaptions.select(data) == .init(code: "en", manual: true))
    }

    @Test func originalRecognitionWinsOverAWrittenTranslation() throws {
        let data = try listing(language: "en", manual: ["zh-Hans": "vtt"], automatic: ["en-orig": "vtt", "en": "vtt"])
        #expect(try YouTubeCaptions.select(data) == .init(code: "en-orig", manual: false))
    }

    @Test func infersUnlistedLanguageFromUniqueOriginalFamily() throws {
        let data = try listing(manual: ["fr": "vtt"],
                               automatic: ["ja-orig": "vtt", "ja-JP-orig": "vtt", "en": "vtt"])
        #expect(try YouTubeCaptions.select(data).code == "ja-orig")
    }

    @Test func unsuitableTracksDoNotConfirmAbsence() throws {
        let data = try listing(language: "en", manual: ["en": "json3", "fr": "vtt"],
                               automatic: ["ja-orig": "vtt"])
        #expect(throws: LibraryWriter.Failure.self) { try YouTubeCaptions.select(data) }
    }
}

extension YouTubeCaptionSelectionTests {
    @Test func uniqueChineseOriginalBeatsDefaultDubAndEnglishTranslation() throws {
        let data = try listing(language:"en",manual:["en":"vtt"],automatic:["zh-orig":"vtt","en":"vtt"])
        #expect(try YouTubeCaptions.select(data) == .init(code:"zh-orig",manual:false))
    }
}
