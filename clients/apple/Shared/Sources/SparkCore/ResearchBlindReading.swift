import Foundation

extension ResearchPipeline {
    struct BlindObjection: Decodable, Sendable {
        let evidence: Int
        let basis, issue: String
    }

    /// The independent reader sees the original window once, before either a plan or draft exists.
    /// Summaries may be condensed for planning, but the unabridged list is what gets assigned.
    func collectBlind(batch index:Int, original:String, ask:@escaping Ask, progress:@escaping Progress) async throws -> [BlindObjection] {
        guard corpus.batches.indices.contains(index) else { throw ResearchFailure("反证批次不存在。") }
        let batch = corpus.batches[index]
        // Keep the original, unlabelled citations intact for delivery tracing.
        // Number the same literal spans used for the eventual ruling. A locator
        // must point into the evidence named by the reader, never a different E.
        // Dense prose can contain hundreds of short sentences. Shorten
        // previews only, never the supplied text or the selected quote.
        let full = Self.quoteMenu(batch)
        let menu = original.count + full.guide.count <= 24000 ? full : Self.quoteMenu(batch,previewLength:8)
        let context = original + menu.guide
        let rows: [BlindObjection] = try await request(.challenge,"""
        独立反证登记。只据本批原段找可能改变结论的边界、矛盾、反例、重复转述与竞争解释。写清质疑哪种推断、原段有何相反信息、适用条件及如何检验。不同解释可以来自同一段。不要假定一种结论已成立。
        优先列出会实质改变结论的独立反例和边界，合并重复理由。每条 issue 用一两句写清，建议 50 至 80 字，上限 200 字。
        evidence 填原段号整数。basis 只填文末定位表里对应原段的片号字符串，例如 E23.2 表示原段 23 的第 2 片。按正文选择真正支持异议的片号，不抄引文。issue 内不用半角双引号。
        只返回 JSON 数组 [{"evidence":23,"basis":"E23.2","issue":"待核推断与反例"}]，无实质异议返回 []。
        """,context,ask,progress,detail:"独立反证登记 \(index+1)") { raw in
            let values = try proseAnswer([BlindObjection].self,raw)
            var taken = Set<String>()
            return try values.map { value in
                let id = value.evidence
                guard let passage = batch.first(where:{ $0.id == id }) else {
                    throw ResearchFailure("E\(id) 不属于本批。只用本批正文前的 E 编号。")
                }
                guard let basis = menu.resolve(value.basis, in:passage) else {
                    throw ResearchFailure("E\(id) 短引不匹配。请从定位表选该段已有的片号。")
                }
                guard !value.issue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, value.issue.count <= 200,
                      taken.insert("\(id)-"+value.issue).inserted else {
                    throw ResearchFailure("E\(id) 异议为空、重复或过长。每条精简为约 60 字。")
                }
                return BlindObjection(evidence:id, basis:basis, issue:value.issue)
            }
        }
        if index == 0 { blindObjections = [] }
        blindObjections?.append(contentsOf:rows)
        return rows
    }

    func assignBlind(_ rows:[BlindObjection],outline:String,chapters:Set<Int>,
                     ask:@escaping Ask,progress:@escaping Progress) async throws -> [Objection] {
        struct Assignment: Decodable { let index:Int; let chapters:[Int] }
        var result = [Objection]()
        for start in stride(from:0,to:rows.count,by:20) {
            let indices = Array(start..<min(start+20,rows.count))
            let cards = indices.map { i in
                let row = rows[i]
                return "\(i+1) · E\(row.evidence) · "+row.basis+"\n"+row.issue
            }
            let assignment: [Assignment] = try await request(.adjudicate,"""
            分派已登记的反证。按每条质疑影响的推断指定相关章节，跨章问题可指向多章。尚无明确归属的交最接近的章节说明限制。不得删除或改写登记事项。
            只返回 JSON 数组 [{"index":1,"chapters":[1]}]，index 是事项序号，不是引文编号，每项恰好一次。章节号仅限本期提纲。
            """,outline+"\n待分派事项\n"+cards.joined(separator:"\n"),ask,progress,detail:"反证分派") { raw in
                let values = try parsed([Assignment].self,raw)
                guard values.map(\.index).sorted() == indices.map({ $0+1 }), values.allSatisfy({
                    !$0.chapters.isEmpty && Set($0.chapters).count == $0.chapters.count && Set($0.chapters).isSubset(of:chapters)
                }) else { throw ResearchFailure("漏项、重复或分派到了不存在的章节，请重核事项编号。") }
                return values
            }
            for target in assignment.sorted(by:{ $0.index < $1.index }) {
                let row = rows[target.index-1]
                for chapter in target.chapters.sorted() {
                    result.append(.init(evidence:row.evidence,issue:row.issue,chapter:chapter,basis:row.basis))
                }
            }
        }
        return result
    }
}
