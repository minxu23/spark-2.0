import Foundation
import SparkIngestion

struct CaptionTimeline: Sendable {
    let lines: [String]
    let seconds: [Int]
    var duration: Int?
    var original: OfflineCapture.Asset?
    var lastCueEnd: Int?
    var text: String { lines.joined(separator:"\n\n") }

    var coverageGap: Bool {
        guard let lastCueEnd, let duration else { return false }
        return Self.incomplete(last: lastCueEnd, duration: duration)
    }

    static func incomplete(last: Int, duration: Int) -> Bool {
        guard duration >= 120, last >= 0, last < duration else { return false }
        let missing = duration - last
        return missing > 120 && missing > duration / 5
    }

    static func time(_ clock:Substring) -> Int? {
        let parts = clock.prefix(while:{$0 != "." && $0 != ","}).split(separator:":")
        guard (2...3).contains(parts.count) else { return nil }
        var value = 0
        for part in parts {
            guard let n=Int(part), n >= 0, n < 1000 else {return nil}
            value = value * 60 + n
        }
        return value
    }

    /// Only link a chapter when the cleaned text aligns with the actual WebVTT cues.
    func starts(_ paragraphs:[String]) -> [Int] {
        guard lines.count == seconds.count, !lines.isEmpty else { return [] }
        func normalize(_ source:String) -> String {
            source.replacingOccurrences(of:"&amp;",with:"&")
                .replacingOccurrences(of:"&gt;",with:">")
                .replacingOccurrences(of:"&lt;",with:"<")
                .filter { $0.isLetter || $0.isNumber }
        }
        let chapters = PodcastEdition.chunks(paragraphs).map(normalize)
        let transcript = lines.map(normalize)
        guard transcript.joined() == chapters.joined() else { return [] }
        var cursor = 0, end = transcript[0].utf8.count, start = 0
        var result = [Int]()
        for chapter in chapters {
            while cursor+1 < transcript.count && end <= start {
                cursor += 1
                end += transcript[cursor].utf8.count
            }
            guard seconds[cursor] >= 0 else { return [] }
            result.append(seconds[cursor])
            start += chapter.utf8.count
        }
        return result
    }

    func metadata(_ paragraphs:[String]) -> String {
        var fields = ""
        if let duration, duration > 0 { fields += "duration: \(duration)\n" }
        let times = starts(paragraphs)
        if !times.isEmpty {
            fields += "spark_chapter_times: [" + times.map(String.init).joined(separator:",") + "]\n"
        }
        return fields
    }
}

actor EpisodeCaptionSource {
    private(set) var timeline: CaptionTimeline?
    private(set) var videoDuration: Int?
    func download(_ url:URL, using fetch: @Sendable (URL) async throws -> CaptionTimeline) async throws -> String {
        let result: CaptionTimeline
        do { result = try YouTubeCaptions.checked(await fetch(url)) }
        catch let absence as NoCaptionTracks {
            videoDuration = absence.videoDuration
            throw absence
        }
        guard let original = result.original, !original.data.isEmpty else {
            throw LibraryWriter.Failure("未取得原始字幕文件，请重试。")
        }
        timeline = result
        return result.text
    }
}
