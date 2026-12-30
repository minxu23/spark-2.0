import Foundation

extension ResearchPipeline {
    struct ArticleSection: Codable, Sendable {
        let chapter: Int
        let title: String
        let paragraphs: [Statement]
        var proof: String {
            (["第\(chapter)章 "+title] + paragraphs.map(\.line)).joined(separator:"\n")
        }
    }

    struct Lead: Codable {
        struct Insight: Codable {
            let title: String
            let argument: Statement
        }
        let subject: String
        let summary: [Statement]
        let insights: [Insight]
        var proof: String {
            ([subject,"摘要"] + summary.map(\.line) + ["洞见"] + insights.map { $0.title+" "+$0.argument.line }).joined(separator:"\n")
        }
    }

    struct Manuscript: Sendable {
        let sections: [ArticleSection]
        let lead: Lead
        let log: [String]
    }

    static func checkHeadings(_ headings:[String]) throws {
        let keys = headings.map(Edition.normalized)
        guard Set(keys).count == keys.count, !keys.contains(""),
              headings.allSatisfy({ !$0.contains(where:\.isNewline) &&
                !$0.hasSuffix("?") && !$0.hasSuffix("？") && !$0.contains("[E") &&
                !$0.hasPrefix("#") && !$0.contains("值得关注") && !$0.contains("值得重视") }) else {
            throw ResearchFailure("标题要分别表达一个明确结论或建议，避免重复、设问和泛泛评价。")
        }
    }
    static func checkParagraphs(_ rows:[Statement], allowed:Set<Int>) throws {
        guard !rows.isEmpty else { throw ResearchFailure("缺少正文。") }
        for row in rows {
            guard ["事实","观点","假设"].contains(row.kind), !row.evidence.isEmpty,
                  Set(row.evidence).isSubset(of:allowed), !row.text.contains("[E"),
                  !row.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !row.text.split(separator:"\n").contains(where:{ $0.trimmingCharacters(in:.whitespaces).hasPrefix("#") }) else {
                throw ResearchFailure("每段标明类别，引用本节实际提供的原始 E 号。不要在正文插入标题或编号。")
            }
            try ResearchCalculation.validate(row.text)
        }
    }

    /// The complete reviewed notebook remains available even when the reader edition fails.
    func deliver(_ chapters:[[Statement]], titles:[String], original:[Int:ResearchCorpus.Passage],
                 ask:@escaping Ask, progress:@escaping Progress) async throws -> (Manuscript?,[String]) {
        let contents = titles.enumerated().map { "\($0.offset+1). "+$0.element }.joined(separator:"\n")
        struct Page: Sendable {
            var rows: [Int:[Statement]] = [:]
            var length = 0
            var text: String {
                rows.keys.sorted().map { i in
                    "第\(i)章\n"+(rows[i] ?? []).map(\.line).joined(separator:"\n")
                }.joined(separator:"\n")
            }
        }
        var pages = [Page()]
        for (i,chapter) in chapters.enumerated() {
            let size = chapter.reduce(0) { $0+$1.line.count+1 }
            if size <= 15200, pages.last!.length+size > 15200 { pages.append(Page()) }
            for row in chapter {
                let length = row.line.count+1
                guard length <= 15200 else { throw ResearchFailure("单段超过编审上下文，请拆分原始判断。") }
                if pages.last!.length+length > 15200 { pages.append(Page()) }
                pages[pages.count-1].rows[i+1,default:[]].append(row)
                pages[pages.count-1].length += length
            }
        }

        @Sendable func sources(_ ids:Set<Int>) -> String {
            ids.sorted().compactMap { i in original[i].map { "[E\(i)]《\($0.title)》\($0.text)" } }.joined(separator:"\n")
        }
        let rules = """
        面向熟悉本领域的读者，像熟悉业务的编辑那样写中文。标题直接给出本章独有的判断或建议，单读也成立。一个标题只表达一个意思，尽量在二十余字内，适用条件写进相邻正文。删去“值得关注”“影响几何”“先问自己”等引导语。避免缩写堆叠、生造名词、连串定语和机械排比。用主体、动词和可观察结果写清因果。段落间应有承接，不用“首先其次最后”串联。不要提编辑、原稿或 E 号。标题和正文都用完整自然的中文，别为求短省掉介词或必要的主语。把抽象名词改为动作，写清谁支付、谁接收、跟什么比。一个句子解释一层关系，少用分号。保留证据的逻辑强度，无法确认某个值不代表已经排除了该值。
        每段 JSON 为 {"kind":"事实或观点或假设","text":"完整段落","evidence":[整数]}。只用所给原文编号。模拟和反事实标假设，建议标观点，勿写成真实项目结果。不得编造引文或引入新数据。
        """
        let judge = """
        你是独立终审。复算数字，逐项比对引用证据、主体、上下界、时间、基线及限定语，检查是否把模拟当事实或把局部结果外推成整体能力。合理的假设与建议无需原文逐字支持。检查标题单读是否误导，正文是否删掉会改变选择的反例。只因实质错误、关键推理丢失或大段重复退回，指出段落、问题及修法。仅返回 JSON {"status":"pass或revise","reason":"具体理由"}。
        """
        // The audit receives every cited passage. Never truncate a paragraph or an exhibit.
        let audit: @MainActor @Sendable (String,[Statement],String) async throws -> String? = { [self] basis,rows,details in
            var start = 0
            while start < rows.count {
                var end = start, ids = Set<Int>(), text = ""
                while end < rows.count {
                    let next = ids.union(rows[end].evidence)
                    let line = "段\(end+1) "+rows[end].line+"\n"
                    if basis.count+text.count+line.count+sources(next).count > 23500 { break }
                    text += line
                    ids = next
                    end += 1
                }
                guard end > start else { throw ResearchFailure("单段核验资料超过上下文，无法完整核对。") }
                let result = try await request(.crossCheck,judge+"\n"+details,
                    basis+"\n待核正文\n"+text+"\n原始证据\n"+sources(ids),ask,progress,detail:"交付复核",validate:verdict)
                if result.status != .pass { return result.reason }
                start = end
            }
            return nil
        }
        struct ReadResult: Sendable {
            var sections:[ArticleSection]
            var records:[String]
        }
        let edit: @MainActor @Sendable (Page) async throws -> ReadResult = { [self] page in
            let nums = page.rows.keys.sorted()
            let group = nums.map(String.init).joined(separator:"、")
            let base = "全书目录（明确各章分工）\n"+contents+"\n已逐段核实的研究底稿\n"+page.text
            var records = [String](), revision = ""
            for _ in 0..<3 {
                let sections = try await request(.adjudicate,"""
                \(rules)
                把第\(group)章底稿改写成可直接交付的文章。只写分配给本章的论证。每章通常用四到六个自然段、约四百至七百汉字讲透，按证据需要增减。保留一个最能解释结果的实例或计算，具体写出什么证据会推翻判断、谁能取得它。相同背景和流程只写一次。技术清单、重复公式、逐项签字要求留在底稿。不要把整本书的建议在每一章重讲。
                数字密集的情景比较优先用紧凑 Markdown 表格，完整保留题目要求的各档、比较基准和边界，表格前后各留空行。不能孤立抄表，必须解释哪一格会改变决定。公式第一次出现时交代变量与单位。论证时像在向同事解释一项真实的发现，避免堆术语。不可照抄长段。
                只返回 JSON 数组 [{"chapter":原章号整数,"title":"简明结论或具体建议","paragraphs":[段落对象]}]。每章只能引用本章提供的 E 号。
                """,base+revision,ask,progress,detail:"改写第"+group+"章") { raw in
                    let items = try parsed([ArticleSection].self,raw).sorted { $0.chapter < $1.chapter }
                    guard items.map(\.chapter) == nums else { throw ResearchFailure("应逐一覆盖第"+group+"章。") }
                    try Self.checkHeadings(items.map(\.title))
                    for item in items {
                        let old = page.rows[item.chapter] ?? []
                        try Self.checkParagraphs(item.paragraphs,allowed:Set(old.flatMap(\.evidence)))
                        let length = old.reduce(0) { $0+$1.text.count }
                        if length > 1800 && item.paragraphs.reduce(0,{ $0+$1.text.count }) * 2 > length {
                            throw ResearchFailure("第\(item.chapter)章仍接近底稿篇幅，合并重复结论并把细目留在底稿。")
                        }
                    }
                    return items
                }
                let headings = sections.map { "第\($0.chapter)章（\($0.paragraphs.count)段）\($0.title)" }.joined(separator:"\n")
                let basis = "全书原目录（仅供划分各章范围）\n"+contents+"\n本次新标题和段数\n"+headings
                if let issue = try await audit(basis,sections.flatMap(\.paragraphs),"本次仅核验所列章节，不要求各章分别覆盖全书。") {
                    records.append("第"+group+"章退修　"+issue)
                    revision = "\n退修意见\n"+String(issue.prefix(1700))+"\n上一稿\n"+String(sections.map(\.proof).joined(separator:"\n").prefix(4100))
                } else {
                    records.append("第"+group+"章交付复核通过")
                    return ReadResult(sections:sections,records:records)
                }
            }
            return ReadResult(sections:[],records:records)
        }
        var log = [String](), parts = [ArticleSection]()
        for start in stride(from:0,to:pages.count,by:3) {
            var batch = [(Int,ReadResult)]()
            try await withThrowingTaskGroup(of:(Int,ReadResult).self) { group in
                for (i,page) in pages[start..<min(start+3,pages.count)].enumerated() {
                    group.addTask { (i,try await edit(page)) }
                }
                for try await result in group { batch.append(result) }
            }
            for (_,result) in batch.sorted(by: { $0.0 < $1.0 }) {
                log += result.records
                guard !result.sections.isEmpty else { return (nil,log) }
                parts += result.sections
            }
        }
        let sections = try chapters.indices.map { i -> ArticleSection in
            let pieces = parts.filter { $0.chapter == i+1 }
            guard let first = pieces.first else { throw ResearchFailure("交付稿缺章。") }
            return ArticleSection(chapter:i+1,title:first.title,paragraphs:pieces.flatMap(\.paragraphs))
        }
        try Self.checkHeadings(sections.map(\.title))
        let ids = Set(sections.flatMap { $0.paragraphs.flatMap(\.evidence) })
        let approved = sections.map(\.proof).joined(separator:"\n\n")
        let book = approved.count <= 15500 ? approved : sections.map { section in
            let lines = section.paragraphs.map(\.line)
            let candidates = Self.editionCandidates(Array(lines.prefix((lines.count+1)/2)),Array(lines.suffix(lines.count/2).reversed()),capacity:14000/sections.count)
            return section.title+"\n"+candidates
        }.joined(separator:"\n")
        var feedback = ""
        for _ in 0..<3 {
            let lead = try await request(.adjudicate,"""
            \(rules)
            全书终编。subject 只写研究主题，勿抄任务说明。摘要通常两三段、两三百字，\(tracking ? "第一句概括目前证据支持到哪一步，指出主要分歧及下一项可改变判断的实验。" : "第一句说明今天如何决策，用一个关键数字解释为什么，再写什么会改变决定。")其他数字留给正文。
            洞见挑出两到四个容易被忽略、能把不同章节连起来的发现。每条一个有信息的短标题和一个自然段。说清表面合理的判断在哪种条件下会失效，给能验证的具体例子。不要复述目录、重复摘要或给泛泛步骤。洞见和章名各自能独立阅读。不要把跨章推论标为已报道的事实。
            仅返回 JSON {"subject":"主题","summary":[段落对象],"insights":[{"title":"简明判断","argument":段落对象}]}。
            """,book+feedback,ask,progress,detail:"摘要和跨章洞见") { raw in
                let value = try parsed(Lead.self,raw)
                let ideas = value.insights.map(\.argument)
                try Self.checkParagraphs(value.summary,allowed:ids)
                try Self.checkParagraphs(ideas,allowed:ids)
                try Self.checkHeadings([value.subject]+sections.map(\.title)+value.insights.map(\.title))
                let original = Set((sections.map(\.title)+value.summary.map(\.text)+sections.flatMap { $0.paragraphs.map(\.text) }).map(Edition.normalized))
                guard value.subject.count <= 72, value.summary.reduce(0,{ $0+$1.text.count }) <= 500,
                      value.insights.count <= 4, ideas.allSatisfy({ !original.contains(Edition.normalized($0.text)) }) else {
                    throw ResearchFailure("摘要请凝练至500字以内，最多四条独立洞见，勿照抄正文或摘要。")
                }
                return value
            }
            let index = sections.map(\.title).joined(separator:"\n")
            let basis = "全书目录\n"+index+"\n待核摘要和洞见\n"+lead.proof
            if let issue = try await audit(basis,lead.summary+lead.insights.map(\.argument),"复核摘要、洞见与目录的关系，尤其检查跨章推断及摘要和洞见互相复制。只要求核查当前待核正文中出现的引文。") {
                log.append("终编退修　"+issue)
                feedback = "\n退修意见\n"+String(issue.prefix(1700))+"\n上稿\n"+String(lead.proof.prefix(4200))
            } else {
                log.append("读者版终审通过")
                return (Manuscript(sections:sections,lead:lead,log:log),log)
            }
        }
        return (nil,log)
    }
}

extension ResearchPipeline.Manuscript {
    func report(notebook:String, originals:[Int:ResearchCorpus.Passage], citedSources:Set<Int>) -> ResearchPipeline.Report {
        typealias Statement = ResearchPipeline.Statement
        var claims = [ResearchArchive.Claim]()
        var ids = Set<Int>()
        func render(_ row:Statement, _ id:String, _ chapter:String) -> String {
            ids.formUnion(row.evidence)
            claims.append(.init(id:id,chapter:chapter,paragraph:row.line,pending:false))
            let refs = row.evidence.map { "[E\($0)]" }.joined()
            let separator = row.text.contains("\n|") ? "\n\n" : " "
            let content = row.text.hasPrefix("|") ? "\n\n"+row.text : row.text
            return "【"+row.kind+"】"+content+separator+refs
        }
        var blocks = ["# "+lead.subject,"## 摘要"]
        for (i,row) in lead.summary.enumerated() { blocks.append(render(row,"S\(i+1)","摘要")) }
        blocks.append("## 洞见")
        for (i,insight) in lead.insights.enumerated() {
            blocks += ["### "+insight.title,render(insight.argument,"I\(i+1)",insight.title)]
        }
        blocks.append("## 全文")
        for section in sections {
            blocks.append("### \(section.chapter). "+section.title)
            for (j,row) in section.paragraphs.enumerated() {
                blocks.append(render(row,"C\(section.chapter).\(j+1)",section.title))
            }
        }
        let grouped = Dictionary(grouping:ids.sorted(),by:{ originals[$0]?.source ?? 0 })
        blocks.append("## 引用索引")
        for key in grouped.keys.sorted() {
            guard let rows = grouped[key],let first = rows.first,let p = originals[first] else { continue }
            blocks.append("资料\(key)　\(p.title)　"+rows.map { "[E\($0)]" }.joined())
        }
        return .init(markdown:blocks.joined(separator:"\n\n"),citedSources:citedSources,
                     unresolved:[],claims:claims,notebook:notebook)
    }
}
