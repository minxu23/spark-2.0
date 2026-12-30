import Foundation

extension ResearchPipeline {
    struct LeadProof: Decodable {
        struct Edit: Decodable {
            let id, before, after: String
        }
        let edits: [Edit]

        /// Only the text of the named field can change. Types, order and
        /// dependencies always come from the last certified body.
        @MainActor func applying(to lead: Front) throws -> Front {
            let ids = Set(edits.map(\.id))
            guard !edits.isEmpty, ids.count == edits.count else {
                throw ResearchFailure("每个需修订的字段提供一次替换。")
            }
            var remaining = Dictionary(uniqueKeysWithValues: edits.map { ($0.id,$0) })
            func revise(_ id: String, _ original: String) throws -> String {
                guard let edit = remaining.removeValue(forKey:id) else { return original }
                guard !edit.before.isEmpty, edit.before != edit.after,
                      let range = original.range(of:edit.before,options:.literal),
                      range == original.range(of:edit.before,options:[.literal,.backwards]) else {
                    throw ResearchFailure("原句必须在对应字段中唯一且逐字匹配。")
                }
                let text = original.replacingCharacters(in:range,with:edit.after)
                guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      text.rangeOfCharacter(from:.newlines) == nil,
                      !text.contains("[E") else { throw ResearchFailure("不得留空或插入编号、换行。") }
                try ResearchCalculation.validate(text)
                return text
            }
            func lines(_ rows: [Front.Line], _ prefix: String) throws -> [Front.Line] {
                try rows.enumerated().map { offset, row in
                    let id = prefix + String(offset+1)
                    return Front.Line(title:try row.title.map { try revise(id+".title",$0) },
                                      kind:row.kind,text:try revise(id,row.text),claims:row.claims)
                }
            }
            let next = try Front(title:revise("title",lead.title),summary:lines(lead.summary,"S"),
                                 insights:lines(lead.insights,"I"))
            guard remaining.isEmpty else { throw ResearchFailure("未知的导读字段。") }
            try ResearchPipeline.checkHeadings([next.title]+next.insights.compactMap(\.title))
            return next
        }
    }

    func proofLead(_ lead: Front, sections: [Part], objection: String, pending: [String],
                   ask: @escaping Ask, progress: @escaping Progress) async throws -> Front? {
        var fields = ["title "+lead.title]
        for (prefix, rows) in [("S",lead.summary),("I",lead.insights)] {
            for (offset,row) in rows.enumerated() {
                let id = prefix + String(offset+1)
                if let title = row.title { fields.append(id+".title "+title) }
                fields.append(id+" "+row.kind+"("+row.claims.joined(separator:",")+") "+row.text)
            }
        }
        let required = Set((lead.summary+lead.insights).flatMap(\.claims))
        let proof = sections.map { part in
            ([part.title]+part.items.filter { required.contains($0.id) }.map(\.proof)).joined(separator:"\n")
        }.joined(separator:"\n")
        let context = ["本轮异议",objection,"本期暂不回答",pending.joined(separator:"、"),
                       "现有字段",fields.joined(separator:"\n"),"所依赖正文",proof].joined(separator:"\n")
        guard context.count <= 24000 else { return nil }
        do {
            return try await request(.summary,"""
            导读局部校对。对照正文，只修正本轮异议中确实不成立的措辞。未涉及的句子逐字保留。不得改变依据、增加新论点或扩大条件。特别注意披露与测量、必要与充分条件的差别。
            只输出 JSON {"edits":[{"id":"S1","before":"字段内唯一的原句片段","after":"替换文字"}]}。使用实际字段编号，标题和正文分别处理，每个字段最多一次，原句必须逐字匹配。无依据时返回空数组。
            """,context,ask,progress,detail:"核对退修原句") { raw in
                let patch = try parsed(LeadProof.self,raw)
                if patch.edits.isEmpty { return nil }
                return try patch.applying(to:lead)
            }
        } catch let failure as ResearchFailure where failure.invalidResponse {
            return nil
        }
    }
}
