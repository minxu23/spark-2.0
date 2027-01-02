import Testing
import Foundation
import SparkMobile
@testable import SparkMac

/// Writes one episode up the new way into a file of its own, for the owner to compare with what the shelf holds.
/// Runs only when SPARK_EPISODE_SAMPLE names an episode file. It calls a paid model and never writes into the library.
struct EpisodeSampleTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if:environment["SPARK_EPISODE_SAMPLE"] != nil)) func writeSample() async throws {
        let source = URL(fileURLWithPath:try #require(Self.environment["SPARK_EPISODE_SAMPLE"]))
        let output = URL(fileURLWithPath:try #require(Self.environment["SPARK_EPISODE_SAMPLE_OUT"]))
        let model = try #require(Self.environment["SPARK_EPISODE_SAMPLE_MODEL"])
        let original = try String(contentsOf:source,encoding:.utf8)
        // The episode may already be organized, so the file is read as it stands.
        let end = try #require(original.range(of:"\n---\n"))
        let header = original[..<end.lowerBound].components(separatedBy:"\n")
        let body = String(original[end.upperBound...])
        let heading = try #require(body.range(of:"\n## 整理稿\n"))
        let preface = String(body[..<heading.lowerBound].prefix(3000))
        let transcript = body[heading.upperBound...].components(separatedBy:"\n\n")
            .map { $0.trimmingCharacters(in:.newlines) }.filter { !$0.isEmpty && !$0.hasPrefix("> ") }
        func field(_ name:String) -> String {
            guard let line = header.first(where:{ $0.hasPrefix(name + ": ") }) else { return "" }
            let value = String(line.dropFirst(name.count + 2))
            return (try? JSONDecoder().decode(String.self,from:Data(value.utf8))) ?? value
        }
        let clock = field("duration").split(separator:":").compactMap { Int($0) }.reduce(0) { $0*60 + $1 }
        let lines = original.components(separatedBy:"\n")
        let title = lines.first(where:{ $0.hasPrefix("# ") }).map { String($0.dropFirst(2)) } ?? field("title")
        // The saved captions carry the times; the manuscript in the file is their fallback.
        var cues = [(Double,String)]()
        let attachment = field("spark_transcript")
        if !attachment.isEmpty,
           let data = try? Data(contentsOf:source.deletingLastPathComponent().appendingPathComponent(attachment)),
           let timeline = OfflineCapture.parseCaptionData(data,format:(attachment as NSString).pathExtension) {
            cues = zip(timeline.seconds,timeline.lines).map { (Double($0.0),$0.1) }
        }
        var paragraphs = [(Double,String)]()
        var text = "", start = 0.0
        for (at,line) in cues {
            if text.isEmpty { start = at } else { text += " " }
            text += line
            let ended = line.hasSuffix(".") || line.hasSuffix("?") || line.hasSuffix("!") || line.hasSuffix("。") || line.hasSuffix("？")
            if (text.count >= 300 && ended) || text.count >= 700 { paragraphs.append((start,text)); text = "" }
        }
        if !text.isEmpty { paragraphs.append((start,text)) }
        if paragraphs.isEmpty {
            paragraphs = transcript.map { (0,$0) }
        }
        let connection = ModelConnection(provider:.router,model:model,podcast:true)
        let sample = try await EpisodeEdition.make(
            title:title, show:field("source"), description:preface,
            seconds:clock > 0 ? clock : Int(paragraphs.last?.0 ?? 0), paragraphs:paragraphs,
            language:transcript.joined().prefix(4000).filter({ $0 >= "一" && $0 <= "鿿" }).count > 200 ? "zh" : "en",
            video:EpisodeIndex.video(field("url"))) { prompt,limit,timeout in
                try await connection.manuscriptText(prompt,maxTokens:limit,timeout:timeout)
            }
        var parts = ["# " + title, "## 单集小结", "**" + sample.tldr + "**"]
        if !sample.guests.isEmpty { parts.append("嘉宾：" + sample.guests.joined(separator:"、")) }
        if !sample.topics.isEmpty { parts.append("话题：" + sample.topics.joined(separator:"、")) }
        parts += [sample.summary, "## 整理稿", sample.manuscript]
        try parts.joined(separator:"\n\n").write(to:output,atomically:true,encoding:.utf8)
    }
}
