import Foundation

extension ResearchPipeline {
    struct Edition: Codable {
        struct Heading: Codable {
            let title: String
            let condition: String
        }
        let headings: [Heading]
        let summary: [Statement]
        let insights: [Statement]

        func validate(count:Int, originals:[String], allowed:Set<Int>) throws {
            let titles = headings.map(\.title)
            guard titles.count == count, Set(titles).count == count,
                  headings.allSatisfy({ !$0.title.trimmingCharacters(in:.whitespaces).isEmpty &&
                      $0.title.count <= 36 && !$0.title.contains(where:\.isNewline) &&
                      !$0.condition.contains(where:\.isNewline) &&
                      !$0.title.hasSuffix("？") && !$0.title.hasSuffix("?") }),
                  !summary.isEmpty, !insights.isEmpty else {
                throw ResearchFailure("每章一个简明结论或建议标题，细节移入条件行。摘要和洞见都不能为空。")
            }
            let repeated = Set((originals+titles+summary.map(\.text)).map(Self.normalized))
            for row in insights where repeated.contains(Self.normalized(row.text)) {
                throw ResearchFailure("洞见复述目录或摘要，请给出跨章推论和改变选择的证据。")
            }
            for row in summary+insights {
                guard ["事实","假设","观点"].contains(row.kind),
                      !row.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      !row.text.contains("[E"), !row.evidence.isEmpty,
                      Set(row.evidence).isSubset(of:allowed) else { throw ResearchFailure("核对成稿引文、类型与正文。") }
                try ResearchCalculation.validate(row.text)
            }
        }
        static func normalized(_ text:String) -> String {
            text.filter { !$0.isWhitespace && !$0.isPunctuation }.lowercased()
        }
        var proof: String {
            let titles = headings.enumerated().map { "\($0.offset+1) "+$0.element.title+"　"+$0.element.condition }
            return (titles+["摘要"]+summary.map(\.line)+["洞见"]+insights.map(\.line)).joined(separator:"\n")
        }
    }

    /// Both drafts get a turn. Never cut a claim away from its qualifier or citation.
    static func editionCandidates(_ summary:[String], _ ideas:[String], capacity:Int) -> String {
        let full = (summary+ideas).joined(separator:"\n")
        if full.count <= capacity { return full }
        var left = capacity
        var selected = [[String](),[String]()]
        let groups = [summary,ideas]
        for i in 0..<max(summary.count,ideas.count) {
            for g in groups.indices where groups[g].indices.contains(i) {
                let line = groups[g][i]
                guard line.count+1 <= left else { continue }
                selected[g].append(line)
                left -= line.count+1
            }
        }
        return selected.flatMap { $0 }.joined(separator:"\n")
    }

    func editEdition(titles:[String],summary:[Statement],ideas:[Statement],sources:String,allowed:Set<Int>,
                     ask:@escaping Ask,progress:@escaping Progress) async throws -> (Edition?,[String]) {
        let original = titles.enumerated().map { "\($0.offset+1) "+$0.element }.joined(separator:"\n")
        let basis = "原审定目录（每条结论只能在对应章内压缩）\n"+original+"\n原始证据\n"+sources
        var log = [String](), revision = ""
        for _ in 0..<3 {
            let context = basis+"\n退修要求\n"+revision+"\n写作候选材料（不作为证据）\n"
            let candidates = Self.editionCandidates(summary.map(\.line),ideas.map(\.line),capacity:23900-context.count)
            let edited = try await request(.adjudicate,"""
            以研究主编身份完成读者版。按原顺序给每章一个简短的结论或建议，能用一句说清就不并列两句。标题不超过36字符。将复杂比较、例外和数字组合移到紧随其后的条件行。主标题单读也必须成立，条件行可空。不得为简洁而夸大。保留对象、适用范围和不确定性。
            摘要回答现在该选什么、依据及什么会改变决定。洞见只挑能连接多章的发现，每条用一小段写明关键结论、推理及可证伪条件。禁止照抄标题、逐章缩写或重复摘要。删除口号、设问、编辑过程。事实、观点和模拟假设分开，情景推演须标假设。引用提供的原始证据编号，不能虚构来源或引入新数据。
            只返回 JSON {"headings":[{"title":"结论或建议","condition":"适用条件"}],"summary":[{"kind":"观点","text":"决策摘要","evidence":[1]}],"insights":[{"kind":"观点","text":"跨章论证","evidence":[1,2]}]}。kind 限事实、观点、假设。
            """,context+candidates,ask,progress,detail:"读者版定稿") { raw in
                let value = try parsed(Edition.self,raw)
                try value.validate(count:titles.count,originals:titles,allowed:allowed)
                return value
            }
            let check = try await request(.crossCheck,"""
            对照原审定目录与证据核验读者版。逐章检查标题与条件行合读后是否保留原结论，标题单独看是否误导。核实摘要与洞见的引文、算术、主体、时间和情景边界。洞见须有推理增量。仅实质错误、无据结论或重复退回，指出原句和修法。只返回 JSON {"status":"pass或revise","reason":"具体理由"}。
            """,basis+"\n读者版\n"+edited.proof,ask,progress,validate:verdict)
            log.append("读者版复核 · "+check.status.rawValue+"　"+check.reason)
            if check.status == .pass { return (edited,log) }
            revision = String(check.reason.prefix(2500))+"\n上一版\n"+String(edited.proof.prefix(4500))
        }
        return (nil,log)
    }
}
