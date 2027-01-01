import Foundation

extension ResearchPipeline {
    var direction: String { ResearchDirection(question).brief }

    struct DirectedChapter: Decodable {
        let chapter:Int
        let title:String
        let paragraphs:[DraftParagraph]
        let links:[[Int]]?
    }

    /// A structurally readable chapter can still contain an untyped or ungrounded
    /// row. Keep its position for repair, but never introduce it into a draft.
    struct DraftParagraph: Decodable {
        let statement: Statement?
        let text: String
        private enum Key: CodingKey { case text }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            text = try fields.decode(String.self,forKey:.text)
            statement = try? Statement(from:decoder)
        }
    }

    func completeParagraphs(_ chapter:DirectedChapter, visible:[Int], sources:Sources,
                            ask:@escaping Ask, progress:@escaping Progress) async throws -> [Statement] {
        let allowed = Set(visible)
        var rows = chapter.paragraphs.map(\.statement)
        let invalid = rows.indices.filter { n in
            guard let row = rows[n] else { return true }
            do { try Self.checkParagraphs([row],allowed:allowed); return false }
            catch { return true }
        }
        struct Patch:Decodable { let number:Int; let change:Statement }
        func patch(_ indices:[Int]) async throws -> [Patch] {
            let numbers = indices.map { $0+1 }
            let jobs = indices.map { n in
                let row = chapter.paragraphs[n]
                let original = row.statement?.line ?? row.text
                return "第\(n+1)段 "+String(original.prefix(900))
            }.joined(separator:"\n")
            let required = indices.flatMap { rows[$0]?.evidence.filter(allowed.contains) ?? [] }
            let room = 23500-jobs.count
            let ids = try sources.fit(required:[],extra:required+visible,room:room)
            guard !ids.isEmpty else { throw ResearchFailure("缺少可供段落复核的原文。") }
            let context = jobs+"\n允许的原段\n"+sources.text(ids)
            do {
                return try await request(.revise,"""
                \(direction) 只补正第\(chapter.chapter)章「\(chapter.title)」的段落 \(numbers)，按原编号返回。
                每段只能有一个 kind，取事实、观点、假设之一。保留能由原文支持的技术内容。缺证时收窄范围，明确归因，不能为了填编号随意配引文。引言也需改写为有依据的实质判断。
                evidence 必须至少含一个下列原文的 E 号整数，正文内不要手写编号。仅返回 JSON 数组 [{"number":\(numbers[0]),"change":{"kind":"观点","text":"完整段落","evidence":[\(ids[0])]}}]。
                """,context,ask,progress,detail:"第\(chapter.chapter)章补核 \(numbers)") { raw in
                    let edits = try directedRows(Patch.self,raw,expected:numbers.count)
                    guard edits.map(\.number).sorted() == numbers else {
                        throw ResearchFailure("只改指定的段号 \(numbers)，不能重复、增加或遗漏。")
                    }
                    try Self.checkParagraphs(edits.map(\.change),allowed:Set(ids))
                    return edits
                }
            } catch let failure as ResearchFailure where failure.invalidResponse && indices.count > 1 {
                let mid = indices.count/2
                let left = try await patch(Array(indices.prefix(mid)))
                return left + (try await patch(Array(indices.dropFirst(mid))))
            }
        }
        for start in stride(from:0,to:invalid.count,by:4) {
            let group = Array(invalid.dropFirst(start).prefix(4))
            let edits = try await patch(group)
            for edit in edits { rows[edit.number-1] = edit.change }
        }
        let complete = rows.compactMap { $0 }
        guard complete.count == rows.count else { throw ResearchFailure("章节尚有未修复的段落。") }
        try Self.checkParagraphs(complete,allowed:allowed)
        return complete
    }


    struct RouteCard: Decodable {
        let id, chapter: Int
        let note: String
    }

    /// Allocate complete windows in reading order first. Rotating the entire
    /// bank before fitting can displace a necessary neighbouring passage.
    static func chapterEvidence(primary:[Int], bank:[Int], shown:Set<Int>, sources:Sources,
                                room:Int = 21600) throws -> [Int] {
        let order = primary + bank.filter { !shown.contains($0) } + bank
        let selected = try sources.fit(required:[],extra:order,room:room)
        let assigned = Set(primary)
        func rotate(_ ids:[Int]) -> [Int] {
            interleaveSources(ids) { sources.originals[$0]?.source ?? 0 }
        }
        let remaining = selected.filter { !assigned.contains($0) }
        return rotate(selected.filter(assigned.contains)) +
            rotate(remaining.filter { !shown.contains($0) }) + rotate(remaining.filter(shown.contains))
    }

    /// Preserve whole windows. The ranking is a reading aid, never a replacement
    /// for the original or an input to the blind critic.
    func directedDraft(_ passages:[ResearchCorpus.Passage], sources:Sources, journal:inout Journal,
                       ask:@escaping Ask, progress:@escaping Progress) async throws -> [Part] {
        let tasks = chapterLimit >= 3
            ? ["研究对象的工作流、闭环成立条件与可复用的基础能力",
               "真实部署与对照，端到端代价由什么决定，局部改进为何可能失效",
               "独立核验所需的访问和披露，替代解释、失败信号与下一次检验"]
            : ["核心机制、证据与适用范围","运行成本、反例与独立验证条件"]
        let outline = tasks.enumerated().map { "\($0.offset+1) \($0.element)" }.joined(separator:"\n")
        var groups = [[ResearchCorpus.Passage]](), size = 0
        for p in passages {
            if groups.isEmpty || size+p.citation.count+1 > 21500 { groups.append([]); size = 0 }
            groups[groups.count-1].append(p)
            size += p.citation.count+1
        }
        var cards = [RouteCard]()
        for (i,group) in groups.enumerated() {
            let allowed = Set(group.map(\.id))
            let readings:[RouteCard] = try await request(.read,"""
            \(direction)
            按下列章节分工精读。提取能决定取舍的具体证据，覆盖原理、定量对照、总成本、失败样本、独立核验条件，优先不同来源。区分文章转述和原始观测，同一事件勿重复投票。每张卡只用一段，标最相关的章号。只返回 JSON 数组 [{"id":原文E号整数,"chapter":章号整数,"note":"约25字，说明对象与关键数字或边界"}]，建议每批8至14张，无关批次可返回 []。
            \(outline)
            """,group.map(\.citation).joined(separator:"\n"),ask,progress,detail:"机制与对照 \(i+1)/\(groups.count)") { raw in
                let rows = try proseAnswer([RouteCard].self,raw)
                guard rows.allSatisfy({ allowed.contains($0.id) && (1...tasks.count).contains($0.chapter) && !$0.note.isEmpty }) else {
                    throw ResearchFailure("只标本批的原文整数号与对应章号。")
                }
                return rows
            }
            cards += readings
            stream.notes(cards.map { "E\($0.id) "+$0.note }.joined(separator:"\n"))
        }
        guard !cards.isEmpty else { throw ResearchFailure("本次原文未形成可写入的有效证据。") }
        let ids = cards.map(\.id)
        var seen = Set<Int>()
        let bank = (ids+passages.map(\.id)).filter { seen.insert($0).inserted }
        tracePool(bank)
        stream.select(bank)
        stream.outline(tasks.enumerated().map { n,task in
            .init(title:task, task:task, evidence:cards.filter { $0.chapter == n+1 }.map(\.id))
        })
        journal.log.append(direction+"\n"+outline+"\n"+cards.map { "E\($0.id) "+$0.note }.joined(separator:"\n"))
        var shown = Set<Int>(), parts = [Part]()
        for (i,task) in tasks.enumerated() {
            let number = i+1
            let primary = cards.filter { $0.chapter == number }.map(\.id)
            let visible = try Self.chapterEvidence(primary:primary,bank:bank,shown:shown,sources:sources)
            guard !visible.isEmpty else { throw ResearchFailure("本章缺少可见原文。") }
            shown.formUnion(visible)
            let earlier = parts.map { String($0.title.prefix(100)) }.joined(separator:"，")
            let manuscript:DirectedChapter = try await request(.write,"""
            \(direction)
            只写第\(number)章「\(task)」，承接前文「\(earlier)」。分工如下
            \(outline)
            面向研究者，以一个具体结论或建议作章名，明确范围。写出有连贯因果链的长文，建议8至11个有实质内容的自然段。首段直接回答研究问题。讲清技术机制及其代价，具体基线、量级、反例和可区分解释，引用多个独立来源，案例的数字不能推成普遍规律。首句和末句也须保留样本边界。没有反事实对照时，严禁使用「不可压缩」「最慢」「唯一」「必然」等断言。区分单步优化与跨轮持续改进，区分建议、推测与已有事实。原文仅为观点、转述时须归因。解释缺失哪种观测，什么情况下需要改变判断。避免口号和泛泛清单。
            每段只论证一个命题，通常两句。事实段到观测为止，不在句尾追加「这意味着」式推论。将推论另立为观点，指明它依赖的事实。增益不等于必要性，倡议不等于已具备。区分同一观测的多次转述和独立复现。首末段同样要有具体论证和非空引文，禁止无证据的过场段。kind 只准从事实、观点、假设中选一个词。同一判断尽量用最小的充分证据组，避免重复引文。事实限有原文依据的事实，观点写明推理或建议的前提，假设写出观察或推翻条件。每段独立写清对象，不用上文代词。不在文中手写引用。只引用本次原文 E 号，不能用资料号。
            仅当撤掉前提会令推论失效时才填依赖。承上启下、同主题和直接引自原文的独立事实都不算。若本章有判断依赖另一段作前提，links 写整数对 [结论段序号,前提段序号]，段序号从1开始，前提须在前，独立判断不填。仅输出 JSON {"links":[],"chapter":\(number),"title":"结论式标题","paragraphs":[{"kind":"观点","text":"判断与依据","evidence":[\(visible[0])]}]}。
            """,sources.text(visible),ask,progress,detail:"第\(number)章") { raw in
                let chapter = try proseAnswer(DirectedChapter.self,raw)
                guard chapter.chapter == number, chapter.paragraphs.count >= 3 else { throw ResearchFailure("完整撰写第\(number)章。") }
                guard (chapter.links ?? []).allSatisfy({ $0.count == 2 && $0[1] >= 1 && $0[0] > $0[1] && $0[0] <= chapter.paragraphs.count }) else {
                    throw ResearchFailure("links 仅用本章已出现的段序号，前提段序号须小于结论段序号。")
                }
                try Self.checkHeadings([chapter.title])
                return chapter
            }
            let completed = try await completeParagraphs(manuscript,visible:visible,sources:sources,ask:ask,progress:progress)
            let rows = completed.enumerated().map { n,r in
                let previous = Set((r.kind == "事实" ? [] : (manuscript.links ?? [])).filter { $0[0] == n+1 }.map { "C\(number).\($0[1])" })
                return Unit(id:"C\(number).\(n+1)",section:number,kind:r.kind,text:r.text,
                     evidence:Set(r.evidence).sorted(),dependencies:previous.sorted(),revision:1)
            }
            parts.append(.init(number:number,task:task,title:manuscript.title,items:rows))
            stream.written(parts)
        }
        return parts
    }

    /// Derive the lead anew from the actual candidate. No copy-forward of stale prose.
    func directedEdition(_ body:[Part], feedback:String, ask:@escaping Ask, progress:@escaping Progress) async throws -> ([Part],Front) {
        struct EditionMap: Decodable {
            let titles:[String]
            let summary, insights:[Front.Line]
        }
        let text = body.flatMap(\.items).map(\.proof).joined(separator:"\n")
        let provenance = relationships(body.flatMap(\.items))
        let allowed = Set(body.flatMap(\.items).map(\.id))
        let header = question.replacingOccurrences(of:"\n",with:" ")
        return try await request(.summary,"""
        \(direction) 以当前正文为唯一依据，重新写出每一章的结论式标题、报告摘要与洞见。各章标题按章序，分别给出带必要条件的结论或建议，不带序号。摘要直答问题，洞见解释反直觉原因、适用边界或可证伪信号，两者互补，每类各三条，挑出信息量最大的结论，单条以一至两句为宜。保留正文中的对象、条件、观点与假设语气；不新增数字、因果和确定性。每条只关联逻辑上足以支持它的实际正文 C 编号，禁止引用 E 号。kind 只能是事实、观点、假设。
        编辑复核提示（不作证据） \(feedback.prefix(600))
        只返回 JSON {"titles":["章标题"],"summary":[{"kind":"观点","text":"摘要","claims":["C1.1"]}],"insights":[{"title":"洞见标题","kind":"观点","text":"论证","claims":["C1.2"]}]}。
        """,text+provenance,ask,progress,detail:"随正文更新标题和导读") { raw in
            let f = try proseAnswer(EditionMap.self,raw)
            guard f.titles.count == body.count, !f.summary.isEmpty, !f.insights.isEmpty else { throw ResearchFailure("请按章序给出\(body.count)个章名和完整导读。") }
            try Self.checkHeadings(f.titles+f.insights.map { $0.title ?? "" })
            for line in f.summary+f.insights {
                guard !line.claims.isEmpty, Set(line.claims).isSubset(of:allowed),
                      ["事实","观点","假设"].contains(line.kind), !line.text.isEmpty, !line.text.contains("[E"),
                      !line.text.contains("\n#") else { throw ResearchFailure("每项须有正文判断 C 编号及正确类型。") }
                try ResearchCalculation.validate(line.text)
            }
            var parts = body
            for n in parts.indices { parts[n].title = f.titles[n] }
            return (parts,Front(title:header,summary:f.summary,insights:f.insights))
        }
    }
}
