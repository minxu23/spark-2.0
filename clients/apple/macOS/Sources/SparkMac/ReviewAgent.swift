import Foundation

/// 只读复盘。模型只生成检索词和带出处的草稿，没有文件写入或命令执行工具。
@MainActor enum ReviewAgent {
    struct Materials {
        var items: [Article]
        var reasons = [String: String]()
    }

    static func retrieve(_ query: String, workspace: Workspace, selected: [Article],
                         discover: Bool, includeSelection: Bool,
                         relationIndex: ContentRelationIndex = ContentRelationIndex(), pool given: [Article]? = nil) async throws -> Materials {
        let library = workspace.local
        guard selected.allSatisfy({ ReviewPermission.forArticle($0, localLibrary: workspace.isLocal) != .readOnly }) else {
            throw LibraryWriter.Failure("选材中有仅阅读资料，请先移除再复盘。")
        }
        let hidden: Set<String> = Set(workspace.jobs?.organization.entries.compactMap { $0.value.folded ? $0.key : nil } ?? [])
        let pool = given ?? (selected.isEmpty ? workspace.articles.filter {
            !hidden.contains($0.id) && ReviewPermission.forArticle($0, localLibrary: workspace.isLocal) != .readOnly
        } : selected)
        let matches = await LocalTasks.evidence(query, items: pool)
        try Task.checkCancellation()
        guard workspace.local?.generation == library?.generation else { throw LibraryIssue.changed }
        let matchedIDs = Set(matches.map(\.id))
        let ordered = matches + selected.filter { !matchedIDs.contains($0.id) }
        let direct = includeSelection ? ordered : matches
        var result = Materials(items: Array(direct.prefix(8)))
        guard discover, let library, !pool.isEmpty else { return result }
        let seeds = Array(ordered.prefix(selected.isEmpty ? 6 : 8))
        guard !seeds.isEmpty, selected.isEmpty || result.items.count < 8 else { return result }
        let graph = try await relationIndex.graph(for: library)
        let suggestions = graph.suggestions(for: seeds, excluding: hidden.union(selected.map(\.id)))
        let relevant = await LocalTasks.evidence(query, items: suggestions.map(\.item))
        try Task.checkCancellation()
        guard workspace.local?.generation == library.generation else { throw LibraryIssue.changed }
        let relevantIDs = Set(relevant.map(\.id))
        let ranked = suggestions.filter { relevantIDs.contains($0.id) }
            + suggestions.filter { !direct.isEmpty && !relevantIDs.contains($0.id) }
        let capacity = selected.isEmpty ? 2 : min(2, 8 - result.items.count)
        let additions = ranked.filter { !matchedIDs.contains($0.id) &&
            (!$0.item.summary.isEmpty || !$0.item.sections.isEmpty)
        }.prefix(capacity)
        result.items = Array(result.items.prefix(8 - additions.count))
        for suggestion in additions {
            result.items.append(suggestion.item)
            result.reasons[suggestion.id] = suggestion.reason
        }
        return result
    }

    /// A planner may use the keyword form or request the same read-only retrieval in JSON.
    private static func searchTerms(_ response: String) -> [Substring] {
        let text = ModelConnection.unwrapJSON(response)
        let keywords: String
        if text.hasPrefix("{") {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            else { return [] }
            if let plans = object["plans"] as? [Any], !plans.isEmpty {
                keywords = plans.compactMap { entry -> String? in
                    guard let plan = entry as? [String: Any], plan["action"] as? String == "query" else { return nil }
                    return plan["query"] as? String
                }.joined(separator: " ")
            } else {
                let tools = object["tools"] as? [Any] ?? []
                keywords = tools.compactMap { entry -> String? in
                    guard let tool = entry as? [String: Any], tool["name"] as? String == "search",
                          let args = tool["args"] as? [String: Any] else { return nil }
                    return args["query"] as? String
                }.joined(separator: " ")
            }
        } else {
            keywords = text
        }
        var seen = Set<String>()
        return Array(keywords.prefix(160).split { $0.isWhitespace || "，,；;".contains($0) }
            .filter { seen.insert($0.lowercased()).inserted }.prefix(4))
    }

    static func answer(_ question:String, workspace:Workspace, selection:[Article]? = nil,
                       discoverLocally: Bool? = nil,
                       relationIndex: ContentRelationIndex = ContentRelationIndex(),
                       usesCloud: Bool? = nil, deepResearch: Bool = false,
                       plan: (@MainActor (String, String) async throws -> String)? = nil,
                       discoveries: ([String: String]) -> Void = { _ in },
                       evidence:([String:Int])->Void = {_ in}, references:([String:EvidenceAnchor])->Void = {_ in}, progress:(String)->Void,
                       ask:(String,String) async throws -> String) async throws -> (String,[Article]) {
        let question=String(question.prefix(4800))
        let selected = selection ?? workspace.selectedMaterials
        let generation = workspace.local?.generation
        let remote = usesCloud ?? workspace.jobs.map {
            ReviewScope.Targets.review(in: $0, deepResearch: deepResearch).usesCloud
        } ?? false
        if workspace.isLocal, remote, selected.isEmpty {
            throw LibraryWriter.Failure("请先选择并确认云端问答的资料。")
        }
        let discover = (discoverLocally ?? (selection == nil)) && !remote
        progress("1 / 4　拆解问题")
        let planningPrompt = """
        请为问题提取最多四个检索词，空格分隔。也可用只读检索格式 {"tools":[{"name":"search","args":{"query":"检索词"}}]}，
        或用检索方案 {"plans":[{"action":"query","query":"检索词"}]}。
        """ + "\n" + question
        let keywords: String
        if let plan { keywords = try await plan(planningPrompt, "") }
        else { keywords = try await ask(planningPrompt, "") }
        try Task.checkCancellation()
        let terms = searchTerms(keywords)
        progress("2 / 4　检索资料和批注")
        guard workspace.local?.generation == generation else { throw LibraryIssue.changed }
        let materials = try await retrieve(question+" "+terms.joined(separator:" "), workspace: workspace,
                                           selected: selected, discover: discover, includeSelection: true,
                                           relationIndex: relationIndex)
        let items = materials.items
        guard workspace.local?.generation == generation else { throw LibraryIssue.changed }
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
            let reason = materials.reasons[item.id].map { "关联线索（需核对正文）：" + String($0.prefix(160)) + "\n" } ?? ""
            var remaining=1850 - reason.count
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
            return "资料 \(articleID) \(item.title.prefix(140))\n" + reason + "\(item.summary.prefix(200))\n批注 \(notes.prefix(600))\n"+(excerpts.isEmpty ? "[\(articleID)] "+String(item.summary.prefix(200)) : body)
        }.joined(separator:"\n\n")
        guard context.count <= 24000 else {throw LibraryWriter.Failure("材料太长，请减少所选资料。")}
        progress("3 / 4　综合 \(items.count) 篇资料")
        let guidance = materials.reasons.isEmpty ? "" : "\n对照关联资料与原选材的证据。关联线索仅用于检索，结论须引用正文，避免将同一研究重复计为独立证据。"
        let research = deepResearch
            ? "\n写一份结构化研究分析，比较各来源的证据强弱、分歧和局限，列出待核实的问题。"
            : ""
        var answer = try await ask(question + research + guidance + "\n只按资料回答，逐段原样引用材料中的方括号编号，例如 [1] 或 [2.3]。不要省略小数点后的段号。",context)
        try Task.checkCancellation()
        progress("4 / 4　检查引用编号")
        guard workspace.local?.generation == generation else { throw LibraryIssue.changed }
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
        guard workspace.local?.generation == generation else { throw LibraryIssue.changed }
        guard valid(answer) else { throw LibraryWriter.Failure("引用编号无法核对，未采用这份回答。") }
        var anchors=[String:EvidenceAnchor]()
        var paragraphs=[String:Int]()
        for ref in labels(answer) {
            guard let (item,i)=blocks[ref] else {continue}
            anchors[ref]=EvidenceAnchor(item,block:i)
            if paragraphs[item.id]==nil {paragraphs[item.id]=i}
        }
        discoveries(materials.reasons)
        references(anchors)
        evidence(paragraphs)
        return (answer,items)
    }
}
