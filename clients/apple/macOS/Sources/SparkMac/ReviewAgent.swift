import Foundation

/// 只读复盘。模型只生成检索词和带出处的草稿，没有文件写入或命令执行工具。
@MainActor enum ReviewAgent {
    static func answer(_ question:String, workspace:Workspace, progress:(String)->Void,
                       ask:(String,String) async throws -> String) async throws -> (String,[Article]) {
        let selected = workspace.selectedMaterials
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
        let context = items.enumerated().map { index,item in
            let notes = workspace.extracts(item).prefix(4).map { $0.text+" "+$0.comment }.joined(separator:"\n")
            let relevant = item.sections.filter { part in terms.contains { part.localizedCaseInsensitiveContains(String($0)) } }
            let body = (relevant.isEmpty ? item.sections : relevant).prefix(12).joined(separator:"\n")
            return "[\(index+1)] \(item.title.prefix(140))\n\(item.summary.prefix(200))\n批注 \(notes.prefix(600))\n\(body.prefix(1850))"
        }.joined(separator:"\n\n")
        progress("3 / 4　综合 \(items.count) 篇资料")
        var answer = try await ask(question + "\n只按资料回答，使用 [1] 这样的单个编号引用。",context)
        try Task.checkCancellation()
        progress("4 / 4　检查引用编号")
        func valid(_ text:String) -> Bool {
            let refs = text.matches(of:/\[(\d+)\]/)
            return !refs.isEmpty && refs.allSatisfy { (1...items.count).contains(Int($0.1) ?? 0) }
        }
        if !valid(answer) {
            answer = try await ask("修正下列草稿的出处。只允许 [1] 至 [\(items.count)]，每条引用单写一个编号。\n"+String(answer.prefix(4000)),context)
        }
        try Task.checkCancellation()
        guard valid(answer) else { throw LibraryWriter.Failure("引用编号无法核对，未采用这份回答。") }
        return (answer,items)
    }
}
