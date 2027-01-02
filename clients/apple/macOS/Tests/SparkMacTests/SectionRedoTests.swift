import Testing
import Foundation
@testable import SparkMac

/// Writes the 「分段」 part of an old episode again from its timed transcript. The rest of the article
/// stays byte for byte. The result goes to a folder of its own, never into the library.
enum SectionRedo {
    struct Part: Decodable { let time: String; let title: String; let points: [String] }
    struct Reply: Decodable { let sections: [Part] }
    struct Chunk { var text = ""; var times = Set<Int>(); var count = 0 }

    static func seconds(_ clock: Substring) -> Int? {
        let fields = clock.split(separator:":",omittingEmptySubsequences:false)
        let values = fields.compactMap { Int($0) }
        guard (2...3).contains(fields.count), values.count == fields.count else { return nil }
        return values.reduce(0) { $0*60 + $1 }
    }

    static func clock(_ at: Int) -> String {
        at >= 3600 ? String(format:"%d:%02d:%02d",at/3600,at/60%60,at%60) : String(format:"%d:%02d",at/60,at%60)
    }

    /// A chunk keeps who is speaking at its start.
    static func chunks(_ transcript: String, size: Int = 15000) -> [Chunk] {
        var result = [Chunk](), chunk = Chunk(), speaker = ""
        for line in transcript.split(separator:"\n") {
            if line.hasPrefix("### ") {
                speaker = String(line)
                chunk.text += speaker + "\n"
                continue
            }
            guard line.hasPrefix("["), let end = line.firstIndex(of:"]"),
                  let at = seconds(line[line.index(after:line.startIndex)..<end]) else { continue }
            chunk.text += line + "\n"
            chunk.times.insert(at)
            chunk.count += line.count
            if chunk.count >= size {
                result.append(chunk)
                chunk = Chunk(text:speaker.isEmpty ? "" : speaker + "\n")
            }
        }
        if !chunk.times.isEmpty { result.append(chunk) }
        return result
    }

    static func redone(article: String, transcript: String, ask: (String) async throws -> String) async throws -> String {
        let heading = try #require(article.range(of:"\n## 分段\n"))
        let next = try #require(article.range(of:"\n## ",range:heading.upperBound..<article.endIndex))
        let old = article[heading.upperBound..<next.lowerBound]
        // The links keep the form the article already has.
        let link = try #require(old.firstMatch(of:/### \[[0-9:]+\]\(([^)\s]+t=)[0-9]+s\)/))
        let lead = old[..<link.range.lowerBound]
        var sections = [String](), last = -1
        for chunk in chunks(transcript) {
            let wanted = max(1,min(3,chunk.count/5000))
            let prompt = """
                下面是一期中文播客的一部分带时间的文字记录（语音识别稿，没有标点，可能有同音错字），「###」行是说话人。
                按话题归并，整个这部分一共只写 \(wanted) 节，不要更多；每节覆盖很长一段，合起来要覆盖到这部分的结尾。不要提到记录在哪里开始或被截断。只返回 JSON：
                {"sections":[{"time":"这一节开始处的时间，照抄记录里某一行方括号中的时间","title":"具体的小节标题","points":["要点"]}]}
                每节 1 到 3 条简体中文要点，写主张、理由、案例和关键数字，需要时写明是谁说的。只写记录里有的内容。

                \(chunk.text)
                记录到此结束。记住：sections 数组里只放 \(wanted) 项（最多 \(wanted+1) 项），把相邻的小话题并进同一节。
                """
            var accepted: [(Int,Part)]?
            for _ in 0..<2 {
                let reply = try await ask(prompt)
                guard let open = reply.firstIndex(of:"{"), let close = reply.lastIndex(of:"}"), open < close,
                      let found = try? JSONDecoder().decode(Reply.self,from:Data(reply[open...close].utf8)).sections else { continue }
                var previous = last
                let checked = found.compactMap { part -> (Int,Part)? in
                    guard let at = seconds(part.time.trimmingCharacters(in:.init(charactersIn:"[] "))[...]), chunk.times.contains(at), at > previous,
                          !part.title.isEmpty, !part.points.isEmpty else { return nil }
                    previous = at
                    return (at,part)
                }
                if !checked.isEmpty, checked.count == found.count { accepted = checked; break }
            }
            for (at,part) in try #require(accepted,"模型两次都没有给出可用的分段") {
                last = at
                func line(_ text: String) -> String { text.split(whereSeparator:\.isWhitespace).joined(separator:" ") }
                sections.append((["### [\(clock(at))](\(link.output.1)\(at)s) " + line(part.title)]
                    + part.points.map { "- " + line($0) }).joined(separator:"\n"))
            }
        }
        try #require(!sections.isEmpty)
        return String(article[..<heading.upperBound]) + lead + sections.joined(separator:"\n\n") + "\n"
            + article[next.lowerBound...]
    }
}

struct SectionRedoTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test func replacesOnlyTheSections() async throws {
        let article = "# 示例\n\n## 分段\n### [0:10](https://example.com/v?a=1&t=10s) 旧\n- 旧要点\n\n## 观点与分歧\n- 保留\n"
        let transcript = "### 🗣️ 甲\n[0:10] 开头\n\n[1:02:00] 后面\n"
        let reply = #"{"sections":[{"time":"0:10","title":"开场","points":["一"]},{"time":"[1:02:00]","title":"后半","points":["二"]}]}"#
        let result = try await SectionRedo.redone(article:article,transcript:transcript) { _ in reply }
        #expect(result == "# 示例\n\n## 分段\n### [0:10](https://example.com/v?a=1&t=10s) 开场\n- 一\n\n"
            + "### [1:02:00](https://example.com/v?a=1&t=3720s) 后半\n- 二\n\n## 观点与分歧\n- 保留\n")
    }

    /// Calls a paid model. Runs only when SPARK_SECTIONS_FILE names an episode.
    @Test(.enabled(if:environment["SPARK_SECTIONS_FILE"] != nil)) func writeSections() async throws {
        let source = URL(fileURLWithPath:try #require(Self.environment["SPARK_SECTIONS_FILE"]))
        let folder = URL(fileURLWithPath:try #require(Self.environment["SPARK_SECTIONS_OUT"]))
        let model = try #require(Self.environment["SPARK_SECTIONS_MODEL"])
        let article = try String(contentsOf:source,encoding:.utf8)
        let field = try #require(article.firstMatch(of:/\nspark_transcript: "([^"\n]+)"/))
        let transcript = try String(contentsOf:source.deletingLastPathComponent()
            .appendingPathComponent(String(field.output.1)),encoding:.utf8)
        let connection = ModelConnection(provider:.router,model:model,podcast:true)
        let result = try await SectionRedo.redone(article:article,transcript:transcript) {
            try await connection.manuscriptText($0,maxTokens:4000,timeout:240)
        }
        try result.write(to:folder.appendingPathComponent(source.lastPathComponent),atomically:true,encoding:.utf8)
    }
}
