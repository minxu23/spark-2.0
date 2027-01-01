import Foundation
import SparkCore

extension ResearchRetrieval {
    /// The same source positions travel with the preview into the reading pool.
    struct CandidatePreview {
        let text: String
        let passages: [ResearchIndex.Passage]

        private struct Sentence {
            let text: String
            let passage: ResearchIndex.Passage
            let relevance: Int
            let challenge: Int
        }

        /// A title match often points at the opening of a talk. Inspect the other
        /// passages of this already-permitted document, never an adjacent document.
        init(_ hit: Hit, terms: Set<String>) throws {
            let all = try ResearchIndex.passages(hit.article)
            var main: Sentence?
            var boundary: Sentence?
            let vocabulary = terms.subtracting(["the","with","for","and","from","are","that","this"])
            let contrasts = ["失败","未能","没有","失效","不再","限制","相比","然而","但是","返工","复核","代价","瓶颈","误差","无法","对照","未公开","受限",
                             "fail","however","compared","without","did not","limited","redact","trade-off","baseline","rework"]
            let openings = ["欢迎","大家好","今天请到","感谢邀请","本期嘉宾","welcome","thanks for joining","subscribe"]
            for passage in all {
                try Task.checkCancellation()
                let prose = ResearchIndex.prose(passage.text)
                for (_,text) in ResearchPipeline.SentenceBank.splitSentences(prose) {
                    guard text.count >= 9, !text.hasPrefix("#") else { continue }
                    let lower = text.lowercased()
                    guard !openings.contains(where: { lower.prefix(72).contains($0) }) else { continue }
                    let overlap = ResearchIndex.tokens(lower).intersection(vocabulary).count
                    let contrasting = contrasts.filter { lower.contains($0) }.count
                    let number = lower.contains(where:\.isNumber)
                    let strength = min(contrasting, 3)*3 + (number ? 2 : 0)
                    let rank = min(6,overlap)*4 + (passage == hit.passage ? 2 : 0) + min(4,strength)
                    let row = Sentence(text:text,passage:passage,relevance:rank,challenge:strength*2 + min(4,overlap)*3)
                    if rank > (main?.relevance ?? -1) { main = row }
                    if strength > 0 && row.challenge > (boundary?.challenge ?? -1) { boundary = row }
                }
            }
            var chosen = [main,boundary].compactMap { $0 }
            if chosen.count == 2 && chosen[0].text == chosen[1].text { chosen.removeLast() }
            let limit = chosen.count == 2 ? 104 : 185
            var shown = chosen.map { (text:$0.text, passage:$0.passage) }
            if shown.isEmpty {
                // Every sentence was filtered out. Show the hit's own text instead of nothing.
                for passage in [hit.passage] + all {
                    let prose = ResearchIndex.prose(passage.text).trimmingCharacters(in:.whitespacesAndNewlines)
                    if !prose.isEmpty { shown = [(prose, passage)]; break }
                }
            }
            text = shown.map { row in
                String(row.text.prefix(limit)) + (row.text.count > limit ? "…" : "")
            }.joined(separator:" / ")
            passages = shown.map(\.passage)
        }
    }

    static func accessTerms(_ questions:[Gap]) -> [String] {
        let context = questions.map { $0.question + " " + $0.terms.joined(separator:" ") }.joined().lowercased()
        guard ["独立","复现","可见","披露","验证","评估","开放","access","audit","replicat","independent","reproduc"].contains(where:context.contains)
        else { return [] }
        return ["外部独立评估","评估权限","未公开报告","证据披露","independent evaluator","unredacted","redacted","withheld evidence","restricted access"]
    }
}
