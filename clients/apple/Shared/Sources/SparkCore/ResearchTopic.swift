import Foundation

extension ResearchPipeline {
    typealias Journal = ResearchVersions
    typealias Unit = Journal.Item
    typealias Part = Journal.Section

    /// All parties see the same numbered originals. Never cut a cited passage to make it fit.
    struct Sources {
        let originals: [Int:ResearchCorpus.Passage]
        let bank: [Int]
        var origins:[Int:ResearchTrace.Origin] = [:]

        func text(_ ids: [Int]) -> String {
            ids.compactMap { originals[$0]?.citation }.joined(separator:"\n")
        }
        /// A searcher's triage label is not part of a source's testimony.
        func reviewText(_ ids:[Int]) -> String {
            ids.compactMap { id -> String? in
                guard var row = originals[id] else { return nil }
                row.assessment = nil
                return row.citation
            }.joined(separator:"\n")
        }
        func fit(required: [Int], extra: [Int], room: Int) throws -> [Int] {
            var left = room, ids = [Int](), seen = Set<Int>()
            for n in required + extra where seen.insert(n).inserted {
                let size = text([n]).count + 1
                guard originals[n] != nil, size <= left else {
                    if required.contains(n) { throw ResearchFailure("必要引文缺失或超过核查窗口，请拆分判断。") }
                    continue
                }
                left -= size
                ids.append(n)
            }
            return ids
        }
        /// Keep the editor's requested evidence first. Use spare space to expose
        /// previously unseen passages instead of fitting the same prefix every time.
        func writingEvidence(priority: [Int], shown: Set<Int>, room: Int) throws -> [Int] {
            let unread = bank.filter { !shown.contains($0) }
            return try fit(required: [], extra: priority + unread + bank, room: room)
        }
        func related(_ items: [Unit]) -> [Int] {
            let docs = Set(items.flatMap(\.evidence).compactMap { originals[$0]?.source })
            return originals.keys.sorted().filter { docs.contains(originals[$0]!.source) }
        }
    }

    struct Front: Codable {
        struct Line: Codable {
            let title: String?
            let kind: String
            let text: String
            let claims: [String]
        }
        let title: String
        let summary: [Line]
        let insights: [Line]
    }

    func front(_ parts:[Part], pending:[String], notes:String, sources:Sources,
               ask:@escaping Ask, progress:@escaping Progress) async throws -> Front {
        let space = 18500 / parts.count
        let chapters = parts.map { p in
            var block = "第\(p.number)章 "+p.title
            for row in p.items {
                if block.count + row.proof.count > space { continue }
                block += "\n"+row.proof
            }
            return block
        }.joined(separator:"\n")
        let rows = parts.flatMap(\.items)
        let visible = Set(rows.filter { chapters.contains($0.proof) }.map(\.id))
        let context = chapters + "\n本期暂不回答\n"+pending.joined(separator:"、")+"\n编辑要求\n"+notes
        return try await request(.summary,"""
        组成本期完整稿。只据给出的正文写独立可读的报告标题、摘要与有解释力的洞见。摘要直答研究问题，洞见阐明反例为什么改变判断、还缺什么观测，不重复摘要。主标题与洞见标题各自给出具体结论，不设问。不要新增数字、扩大因果或遗漏条件。只引用本次出现的正文判断编号，编号不要写进文字。未回答部分不能假装已经解决。
        仅输出 JSON {"title":"报告标题","summary":[{"kind":"观点","text":"摘要段","claims":["C1.1"]}],"insights":[{"title":"洞见标题","kind":"观点","text":"洞见论证","claims":["C1.1"]}]}。kind 仅限事实、观点、假设。
        """,context,ask,progress,detail:"摘要与洞见") { raw in
            let f = try proseAnswer(Front.self,raw)
            try Self.checkHeadings([f.title]+f.insights.map { $0.title ?? "" })
            guard !f.summary.isEmpty, !f.insights.isEmpty else { throw ResearchFailure("摘要与洞见均须完整。") }
            for line in f.summary+f.insights {
                guard !line.claims.isEmpty, Set(line.claims).isSubset(of:visible),
                      ["事实","观点","假设"].contains(line.kind), !line.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      !line.text.contains("[E"), !line.text.contains("\n#") else { throw ResearchFailure("引用实际可见的正文判断，类型、文字须完整。") }
                try ResearchCalculation.validate(line.text)
            }
            return f
        }
    }

    /// `held` turns the edition into a partly signed one: those judgements
    /// leave the body and are printed after it as assumptions, each with its
    /// note. They stay in `sections`, so traces and comparisons still see them.
    static func assemble(_ sections:[Part], front:Front, status:Journal.Status,
                         pending:[String], previous:Journal.Version?, limits:[String] = [],
                         held:[String:String]? = nil, unwritten:[String] = []) -> Journal.Version {
        var lead = [Unit]()
        let rows = sections.flatMap(\.items)
        func line(_ value:Front.Line, _ id:String) -> String {
            let ids = Set(value.claims)
            let evidence = Set(rows.filter { ids.contains($0.id) }.flatMap(\.evidence)).sorted()
            let old = previous?.lead.first { $0.id == id }
            let item = Unit(id:id,section:0,kind:value.kind,text:value.text,evidence:evidence,
                            dependencies:ids.sorted(),revision:(old?.revision ?? 0)+1)
            lead.append(item)
            return item.line
        }
        let tally = held.map { notes in Journal.Tally(signed: rows.filter { notes[$0.id] == nil }.count,
                                             total: rows.count + unwritten.count) }
        let prefix = tally.map { "部分签发 \($0.signed)/\($0.total) · " }
            ?? (status == .published ? "" : status.rawValue+" · ")
        var blocks = ["# "+prefix+front.title]
        if status == .draft { blocks.append("> 研究草稿 · 未通过全部审查，不作为决策结论。") }
        if let tally {
            blocks.append("> 部分签发：\(tally.total) 条判断中签发 \(tally.signed) 条。其余没有核实，列在「待核（假设）」一节，只能当作假设，不是结论。")
        } else if !pending.isEmpty {
            blocks.append("> 本期未核定（没有核实，按假设对待）　"+pending.joined(separator:"、"))
        }
        if !front.summary.isEmpty { blocks.append("## 摘要") }
        for (i,s) in front.summary.enumerated() { blocks.append(line(s,"S\(i+1)")) }
        if !front.insights.isEmpty { blocks.append("## 洞见") }
        for (i,s) in front.insights.enumerated() { blocks += ["### "+(s.title ?? ""),line(s,"I\(i+1)")] }
        blocks.append("## 全文")
        for (i,section) in sections.enumerated() {
            blocks.append("### \(i+1). "+section.title)
            blocks += section.items.filter { held?[$0.id] == nil }.map(\.line)
        }
        if let held {
            blocks.append("## 待核（假设）")
            blocks += rows.compactMap { row in
                held[row.id].map { "【假设】" + row.text + " " + row.evidence.map { "[E\($0)]" }.joined() + "\n（" + row.id + "：" + $0 + "）" }
            }
            blocks += unwritten.map { "（" + $0 + "）" }
        }
        if !limits.isEmpty {
            blocks += ["## 局限", "以下适用条件正文未写全，阅读对应判断时须一并考虑。", limits.map { "- "+$0 }.joined(separator:"\n")]
        }
        return Journal.Version(status:status,markdown:blocks.joined(separator:"\n\n"),sections:sections,lead:lead,pending:pending,tally:tally)
    }

    /// Split a long list of objections. Each pass receives complete passages for
    /// its own batch. The final signed version must still close every objection.
    func writeReviewedPart(_ job:Commission, number:Int, outline:String, sources:Sources, memo:String,
                           revision:Int, shown:inout Set<Int>, objections:[Objection],
                           ask:@escaping Ask, progress:@escaping Progress) async throws -> Part {
        guard !objections.isEmpty else {
            return try await writePart(job,number:number,outline:outline,sources:sources,memo:memo,
                                       revision:revision,shown:&shown,ask:ask,progress:progress)
        }
        var groups = [[Objection]](), size = 0
        for row in objections {
            let cost = sources.text([row.evidence]).count + row.issue.count + 32
            if groups.isEmpty || size+cost > 7500 { groups.append([]); size = 0 }
            groups[groups.count-1].append(row)
            size += cost
        }
        var last:Part?
        for (index,batch) in groups.enumerated() {
            let reasons = batch.map { "E\($0.evidence) "+$0.issue }.joined(separator:"\n")
            let task = job.task+"\n须处理的异议\n"+reasons
            let required = batch.map(\.evidence)
            let prior = last.map { "\n按以下上轮草稿继续核对，保留已成立的判断，勿丢失已处理的反例。\n"+$0.proof }
            let previous = last?.items.flatMap(\.evidence) ?? []
            let assigned = Commission(title:job.title,task:task,evidence:required+previous+job.evidence)
            let notes = prior ?? String(memo.prefix(max(0,22000-outline.count-task.count-sources.text(required).count)))
            last = try await writePart(assigned,number:number,outline:outline,sources:sources,memo:notes,
                                       revision:revision+index,shown:&shown,required:required,ask:ask,progress:progress)
        }
        guard let last else { throw ResearchFailure("异议批次不完整，请重新核对。") }
        return Part(number:number,task:job.task,title:last.title,items:last.items)
    }

    struct WritingWindow: Sendable {
        let job: Commission
        let number: Int
        let ids: [Int]
        let base: String
    }

    func writingWindow(_ job:Commission, number:Int, outline:String, sources:Sources, memo:String,
                       shown:inout Set<Int>, required:[Int] = []) throws -> WritingWindow {
        let base = outline+"\n本章："+job.title+"\n"+job.task+"\n研究记录（须回原文核对）\n"+memo+"\n原文\n"
        let ids = try sources.writingEvidence(priority:job.evidence,shown:shown,room:23200-base.count)
        guard Set(required).isSubset(of:ids) else {
            throw ResearchFailure("本批关键反证无法完整送达，请缩小本章研究范围后继续。")
        }
        shown.formUnion(ids)
        guard !ids.isEmpty else { throw ResearchFailure("本章没有可核对的证据。") }
        return WritingWindow(job:job,number:number,ids:ids,base:base)
    }

    func writePart(_ job:Commission, number:Int, outline:String, sources:Sources, memo:String,
                   revision:Int, shown:inout Set<Int>, required:[Int] = [], ask:@escaping Ask, progress:@escaping Progress) async throws -> Part {
        let window = try writingWindow(job,number:number,outline:outline,sources:sources,memo:memo,
                                       shown:&shown,required:required)
        return try await writeWindow(window,sources:sources,revision:revision,ask:ask,progress:progress)
    }

    func writeWindow(_ window:WritingWindow, sources:Sources, revision:Int,
                     ask:@escaping Ask, progress:@escaping Progress) async throws -> Part {
        struct Chapter: Decodable { let title:String; let rows:[Statement] }
        let (job,number,ids,base) = (window.job,window.number,window.ids,window.base)
        let allowed = ids.sorted().map(String.init).joined(separator:",")
        let format = """

        本次 evidence 的全部可用编号为 [\(allowed)]。只用下方原文中有直接支持的编号，研究笔记或旧稿出现的其他号一律不可引，不可用相近编号替代。依据不在本窗口时省去该主张。
        text 只写独立短段，参考编号全部置于 evidence 中，不能在 text 中写方括号、E 编号或资料号。引号请用「」。合并重复背景，保留证据边界和反例，只输出一个 JSON 对象。
        """
        return try await request(.write,"""
        为熟悉主题的读者直接写可发表的一章。各章有独立论点，避免引用另一章的结论作前提，使用统一定义。标题单独读就能看出结论。逐段写清观测、机制、竞争解释和可改变判断的观测条件。保留最强反例、关键复算和基线。不要把没有报告写成没有发生，不能混淆区间与预测阈值、事实与归因。优先解释关键案例，不堆材料。复核选材初判，转述数据须明确归属，不作独立实测。用自然中文，不写审核过程，不设问。篇幅按证据需要。一个判断只涵盖同一证据能支持的主张，事实与外推分段。逐项核对出处、基线和量纲。没有测量时明确提出最省成本的区分性检验。不要把来源的自述改写成独立发现。一项一个可独立验证的判断，预测及反事实标假设，作者解释标观点。正文不要写编号。
        只返回 JSON {"title":"结论式标题","rows":[{"kind":"事实","text":"完整段落","evidence":[1]}]}。kind 仅限事实、观点、假设。evidence 只填本章原文 E 后整数。
        """,base+sources.text(ids),ask,progress,detail:job.title,formatHint:format) { raw in
            let result = try proseAnswer(Chapter.self,raw)
            try Self.checkHeadings([result.title])
            try Self.checkParagraphs(result.rows,allowed:Set(ids))
            let units = result.rows.enumerated().map { i,row in
                Unit(id:"C\(number).\(i+1)",section:number,kind:row.kind,text:row.text,evidence:row.evidence,dependencies:[],revision:revision)
            }
            return Part(number:number,task:job.task,title:result.title,items:units)
        }
    }

    func remember(_ version: Journal.Version) throws {
        snapshot.draft = version
        try saveProgress()
    }
}
