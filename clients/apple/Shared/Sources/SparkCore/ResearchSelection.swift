import Foundation

extension ResearchPipeline {
    struct Selection: Decodable, Sendable {
        let chapter: Int
        let keep: [Int]
        let reason: String
    }

    // The editor can cut a passage, but cannot silently rewrite an audited claim.
    func selectPassages(_ chapters:[[Statement]], outline:String, disputes:[Int:String],
                        ask:@escaping Ask, progress:@escaping Progress) async throws -> [Selection] {
        struct Page: Sendable {
            var body = ""
            var ids = [Int:Set<Int>]()
        }
        var pages = [Page()]
        for (i,chapter) in chapters.enumerated() {
            var entries = [String]()
            for (j,row) in chapter.enumerated() {
                let key = "C\(i+1).\(j+1)"
                let objection = disputes[i]?.split(separator:"\n").first { $0.hasPrefix(key+" · ") }
                entries.append("\n"+key+" "+row.line+(objection.map { "\n反方："+$0 } ?? ""))
            }
            let size = entries.reduce(0) { $0+$1.count }
            if size <= 19000, pages.last!.body.count+size > 19000 { pages.append(Page()) }
            for (j,entry) in entries.enumerated() {
                guard entry.count <= 19000 else { throw ResearchFailure("单项判断过长，请拆分后再编审。") }
                if pages.last!.body.count+entry.count > 19000 { pages.append(Page()) }
                let last = pages.count-1
                pages[last].body += entry
                pages[last].ids[i+1,default:[]].insert(j+1)
            }
        }
        let read: @MainActor @Sendable (Page) async throws -> [Selection] = { [self] page in
            try await request(.adjudicate,"""
            你是研究主编，现在逐段通读长稿。这是选段，不是发布裁决。按全书分工让每章回答一个问题。选择构成完整论证所必需的段落，删去重复的背景、同义推论、泛泛建议、离题细节及其他章节会展开的内容。重要反证、假设前提、推导过程和会改变决策的边界不得遗漏。保留段落按原序连读，避免孤立指代或公式变量失去定义。涉及争议且必要的段落保留待修，整段无关或重复才能删并说明原因。只输出 JSON 数组 [{"chapter":章号整数,"keep":[要保留的本章段号整数],"reason":"选删依据及本章最有价值的条件结论"}]。C2.3 表示第2章第3段。仅覆盖本页出现的章号，每章至少保留一段。
            """,outline+"\n本页原稿\n"+page.body,ask,progress,detail:"主编通读") { raw in
                let rows = try parsed([Selection].self,raw)
                guard rows.map(\.chapter).sorted() == page.ids.keys.sorted(),
                      rows.allSatisfy({ !$0.keep.isEmpty && !$0.reason.isEmpty &&
                          Set($0.keep).isSubset(of:page.ids[$0.chapter] ?? []) }) else {
                    throw ResearchFailure("核对本页各章编号与选择的原稿段号。")
                }
                return rows
            }
        }
        var result = [Selection]()
        for start in stride(from:0,to:pages.count,by:3) {
            try await withThrowingTaskGroup(of:(Int,[Selection]).self) { group in
                for (n,page) in pages[start..<min(start+3,pages.count)].enumerated() {
                    group.addTask { (n,try await read(page)) }
                }
                var batch = [(Int,[Selection])]()
                for try await item in group { batch.append(item) }
                result += batch.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
            }
        }
        return result
    }
}
