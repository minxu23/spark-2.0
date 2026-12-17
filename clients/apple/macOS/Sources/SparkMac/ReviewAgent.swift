import Foundation

/// 只读复盘。模型只生成检索词和带出处的草稿，没有文件写入或命令执行工具。
@MainActor enum ReviewAgent {
    static func answer(_ question:String, workspace:Workspace, selection:[Article]? = nil, evidence:([String:Int])->Void = {_ in}, references:([String:EvidenceAnchor])->Void = {_ in}, progress:(String)->Void,
                       ask:(String,String) async throws -> String) async throws -> (String,[Article]) {
        let question=String(question.prefix(4800))
        let selected = selection ?? workspace.selectedMaterials
        let pool = selected.isEmpty ? workspace.articles : selected
        progress("1 / 4　拆解问题")
        let plan = try await ask("请为下面的问题提取最多四个检索词，空格分隔，只输出关键词。\n" + question,"")
        try Task.checkCancellation()
        let terms = plan.prefix(160).split(whereSeparator:{ $0.isWhitespace || "，,；;".contains($0) }).prefix(4)
        progress("2 / 4　检索资料和批注")
        let matches = await LocalTasks.evidence(question+" "+terms.joined(separator:" "),items:pool)
        try Task.checkCancellation()
        let items = selected.isEmpty ? matches : Array((matches + selected.filter { item in !matches.contains { $0.id == item.id } }).prefix(8))
        guard !items.isEmpty else { throw LibraryWriter.Failure("未找到相关资料。请更换关键词或选择文章。") }
        var blocks=[String:(Article,Int)]()
        var allowed=Set<String>()
        let context = items.enumerated().map { index,item in
            let notes = workspace.extracts(item).prefix(4).map { $0.text+" "+$0.comment }.joined(separator:"\n")
            let headers=Set(item.parts.filter {item.sections.indices.contains($0.index) && item.sections[$0.index]=="## "+$0.label}.map(\.index))
            let valid=item.sections.indices.filter{!headers.contains($0)}
            let relevant=valid.filter { i in terms.contains {item.sections[i].localizedCaseInsensitiveContains(String($0))} }
            let candidates=(relevant.isEmpty ? valid : relevant)
            let articleID=String(index+1)
            var excerpts=[(Int,String)]()
            var remaining=1850
            for i in candidates.prefix(12) where remaining>0 {
                let value=String(item.sections[i].prefix(remaining))
                guard !value.isEmpty else {continue}
                excerpts.append((i,value))
                remaining-=value.count+12
            }
            let body=excerpts.enumerated().map { offset,row in
                let label=excerpts.count==1 ? articleID:articleID+"."+String(offset+1)
                allowed.insert(label)
                blocks[label]=(item,row.0)
                return "[\(label)] "+row.1
            }.joined(separator:"\n")
            if excerpts.isEmpty {allowed.insert(articleID)}
            return "资料 \(articleID) \(item.title.prefix(140))\n\(item.summary.prefix(200))\n批注 \(notes.prefix(600))\n"+(excerpts.isEmpty ? "[\(articleID)] "+String(item.summary.prefix(200)) : body)
        }.joined(separator:"\n\n")
        guard context.count <= 24000 else {throw LibraryWriter.Failure("材料太长，请减少所选资料。")}
        progress("3 / 4　综合 \(items.count) 篇资料")
        var answer = try await ask(question + "\n只按资料回答，逐段原样引用材料中的方括号编号，例如 [1] 或 [2.3]。不要省略小数点后的段号。",context)
        try Task.checkCancellation()
        progress("4 / 4　检查引用编号")
        func labels(_ text:String)->[String] {
            text.matches(of:/\[(\d+(?:\.\d+)?)\]/).map{String($0.1)}
        }
        func valid(_ text:String) -> Bool {
            let refs=labels(text)
            return !refs.isEmpty && refs.allSatisfy(allowed.contains)
        }
        if !valid(answer) {
            let choices=allowed.sorted().map{"["+$0+"]"}.joined(separator:" ")
            answer = try await ask("修正下列草稿的出处。只允许 \(choices)，每条引用单写一个编号。\n"+String(answer.prefix(4000)),context)
        }
        try Task.checkCancellation()
        guard valid(answer) else { throw LibraryWriter.Failure("引用编号无法核对，未采用这份回答。") }
        var anchors=[String:EvidenceAnchor]()
        var paragraphs=[String:Int]()
        for ref in labels(answer) {
            guard let (item,i)=blocks[ref] else {continue}
            anchors[ref]=EvidenceAnchor(item,block:i)
            if paragraphs[item.id]==nil {paragraphs[item.id]=i}
        }
        references(anchors)
        evidence(paragraphs)
        return (answer,items)
    }
}
