import Foundation

/// What a material is, and which project it belongs to, read from names and from the beginning of its text.
/// Nothing here asks a model or the network, and what stays unclear is said to be unclear.
public enum InvestmentSorting {
    public struct Category: Identifiable, Sendable {
        public let id, name: String
        /// Looked for in the names of folders and files.
        let names: [String]
        /// Words that mean something else inside a longer name, as in 「数据中心」. The whole name has to be one of them.
        var whole: [String] = []
        /// Looked for in the text, where ordinary words would match everything.
        let phrases: [String]
    }

    public static let other = "other"
    /// Characters at the beginning of a text that are looked at.
    public static let head = 2000

    /// The stored values are fixed by contracts/api/投资研究.md.
    public static let categories: [Category] = [
        .init(id: "disclosure", name: "公告与财报",
              names: ["公告", "财报", "年报", "半年报", "季报", "中报", "年度报告", "季度报告", "半年度报告", "中期报告", "招股书", "招股说明书", "业绩快报", "业绩预告", "业绩公告", "披露",
                      "10-k", "10-q", "8-k", "20-f", "6-k", "annual report", "quarterly report", "interim report", "prospectus", "filing", "filings", "earnings release"],
              phrases: ["公告编号", "董事会全体成员", "董事会及全体董事", "年度报告", "季度报告", "财务报表附注", "form 10-k", "form 10-q", "form 20-f", "form 8-k",
                        "securities and exchange commission", "notes to consolidated financial statements"]),
        .init(id: "research", name: "研究报告",
              names: ["研报", "研究报告", "深度报告", "行业报告", "行业研究", "专题研究", "论文", "research report", "research", "industry report", "paper", "papers"], whole: ["研究"],
              phrases: ["研究报告", "分析师", "首次覆盖", "研究助理", "equity research", "analyst certification", "working paper"]),
        .init(id: "news", name: "新闻与文章",
              names: ["新闻", "资讯", "快讯", "报道", "文章", "专栏", "公众号", "news", "article", "articles", "press", "blog"],
              phrases: ["本报讯", "本报记者", "新华社", "通讯员", "记者", "责任编辑", "(reuters)", "(bloomberg)", "staff writer"]),
        .init(id: "interview", name: "访谈与会议纪要",
              names: ["访谈", "访谈纪要", "专家访谈", "会议纪要", "会议记录", "纪要", "业绩会", "电话会", "电话会议", "调研纪要", "采访", "路演", "逐字稿",
                      "interview", "interviews", "transcript", "transcripts", "minutes", "meeting notes", "earnings call", "conference call"], whole: ["调研"],
              phrases: ["会议纪要", "访谈纪要", "参会人员", "与会人员", "受访者", "访谈对象", "问答环节", "conference call", "question-and-answer session", "interviewee", "attendees"]),
        .init(id: "policy", name: "政策与标准",
              names: ["政策", "法规", "法律", "条例", "管理办法", "标准", "规范", "指引", "监管", "征求意见稿", "国标", "policy", "policies", "regulation", "regulations", "standard", "standards"],
              phrases: ["国务院", "工业和信息化部", "国家发展改革委", "国家标准", "行业标准", "征求意见稿", "自发布之日起施行", "现印发给你们", "federal register", "international standard"]),
        .init(id: "technical", name: "技术与产品资料",
              names: ["技术资料", "技术文档", "产品资料", "产品手册", "白皮书", "数据手册", "说明书", "用户手册", "规格书", "专利",
                      "whitepaper", "white paper", "datasheet", "manual", "specification", "spec", "patent", "patents", "technical"], whole: ["技术", "产品", "product", "products"],
              phrases: ["白皮书", "数据手册", "技术参数", "技术规格", "用户手册", "权利要求", "发明专利", "white paper", "datasheet", "technical specifications", "user guide", "what is claimed"]),
        .init(id: "data", name: "数据与表格",
              names: ["数据表", "统计数据", "经营数据", "行业数据", "统计", "报表", "表格", "台账", "dataset", "statistics"], whole: ["数据", "data", "tables"], phrases: ["统计口径", "数据来源", "单位：", "unit:"]),
        .init(id: other, name: "其他", names: [], phrases: [])
    ]

    public static func name(_ id: String?) -> String {
        guard let id else { return "未分类" }
        return categories.first { $0.id == id }?.name ?? "其他"
    }

    public struct Guess: Equatable, Sendable {
        public let category: String
        /// Why, in words for the person.
        public let basis: String
    }

    /// `folders` starts with the chosen one. The nearest folder below it counts first, then the file, then the chosen folder, then the text.
    public static func category(folders: [String], file: String, text: String) -> Guess {
        for (label, name) in folders.dropFirst().reversed().map({ ("文件夹名", $0) }) + [("文件名", file)] + folders.prefix(1).map({ ("所选文件夹名", $0) }) {
            let plain = fold(name), whole = plain.trimmingCharacters(in: .decimalDigits.union(.punctuationCharacters).union(.whitespaces))
            let found = categories.compactMap { category in
                (category.names.filter { contains(plain, $0) } + category.whole.filter { $0 == whole }).max { $0.count < $1.count }.map { (category.id, $0) }
            }
            // 「政策研究报告」 is a report about policy: the longer word says more.
            let longest = found.map(\.1.count).max() ?? 0, best = found.filter { $0.1.count == longest }
            if best.count == 1 { return .init(category: best[0].0, basis: label + "：" + name) }
        }
        let head = fold(String(text.prefix(Self.head)))
        let found = categories.map { category in (category.id, category.phrases.filter { contains(head, $0) }) }.filter { !$0.1.isEmpty }
        let most = found.map(\.1.count).max() ?? 0, best = found.filter { $0.1.count == most }
        if best.count == 1 { return .init(category: best[0].0, basis: "正文开头有「" + best[0].1[0] + "」") }
        return .init(category: other, basis: "没有找到明确的依据")
    }

    /// A project a file may belong to, with the names it is known by.
    public struct Target: Sendable {
        public let id: String
        let names: [String]
        let codes: [String]

        public init(id: String, info: InvestmentInfo) {
            self.id = id
            let subjects = info.data["subjects"]?.array ?? []
            names = Set(([info.name] + subjects.map { $0.text("name") }).map(InvestmentSorting.fold)).filter { name in
                name.count >= (name.allSatisfy(\.isASCII) ? 3 : 2)
            }.sorted()
            // Short codes are ordinary words, and four digits may be a year.
            codes = Set(subjects.map { InvestmentSorting.wide($0.text("code")).uppercased() }.flatMap { [$0, String($0.prefix { $0 != "." })] }).filter { code in
                code.count >= 4 && code.wholeMatch(of: /(?:19|20)[0-9]{2}/) == nil
            }.sorted()
        }

        /// Codes such as COST are also words, so capitals count. Within a text a code has to be marked as one, as in 「(NASDAQ: COST)」.
        fileprivate func hit(_ text: String, body: Bool) -> [String] {
            let plain = InvestmentSorting.fold(text), wide = InvestmentSorting.wide(text)
            return names.filter { InvestmentSorting.contains(plain, $0) } + codes.filter { code in
                InvestmentSorting.contains(wide, code) { before, after in
                    if let next = after.first, "亿万元年月%".contains(next) { return false }
                    return !body || before.last { !$0.isWhitespace }.map { ":(".contains($0) } == true
                }
            }.map { $0.lowercased() }
        }
    }

    /// The one project whose name, subject or code appears in the names, or else in the text. Nil when there is none, or more than one.
    public static func project(among targets: [Target], folders: [String], file: String, text: String) -> (id: String, basis: String)? {
        let names = folders.reversed().map { ("文件夹名：" + $0, $0) } + [("文件名：" + file, file)]
        for body in [false, true] {
            let places = body ? [("正文开头", String(text.prefix(head)))] : names
            let hits = targets.map { target in (target.id, places.flatMap { target.hit($0.1, body: body) }) }.filter { !$0.1.isEmpty }
            let all = hits.flatMap(\.1)
            // 「示例」 is also found inside 「示例科技」, which is the better answer.
            let best = hits.filter { hit in hit.1.contains { word in !all.contains { $0 != word && $0.contains(word) } } }
            if best.count == 1, let target = targets.first(where: { $0.id == best[0].0 }) {
                return (target.id, body ? "正文开头有「" + best[0].1[0] + "」" : places.first { !target.hit($0.1, body: false).isEmpty }?.0 ?? "")
            }
            if best.count > 1 { return nil }
        }
        return nil
    }

    static func fold(_ text: String) -> String {
        wide(text).lowercased()
    }

    /// One form for full-width and half-width characters, with capitals kept.
    private static func wide(_ text: String) -> String { text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Letters and digits have to stand alone, so that 「news」 isn't found in 「newsletter」.
    static func contains(_ text: String, _ word: String, where fits: (Substring, Substring) -> Bool = { _, _ in true }) -> Bool {
        var from = text.startIndex
        while let range = text.range(of: word, range: from..<text.endIndex) {
            func joined(_ a: Character?, _ b: Character?) -> Bool {
                guard let a, let b, a.isASCII, b.isASCII else { return false }
                return a.isLetter && b.isLetter || a.isNumber && b.isNumber
            }
            let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
            let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
            if !joined(before, word.first), !joined(word.last, after), fits(text[..<range.lowerBound], text[range.upperBound...]) { return true }
            from = text.index(after: range.lowerBound)
        }
        return false
    }

    // MARK: Dates

    /// A complete date in a name. Nil when there is none, or when two differ.
    public static func date(in name: String) -> String? {
        let text = fold(name)
        var found = Set<String>()
        for match in text.matches(of: /((?:19|20)[0-9]{2})(?:年([0-9]{1,2})月([0-9]{1,2})日|([\-._\/])([0-9]{1,2})\4([0-9]{1,2})|([0-9]{2})([0-9]{2}))(?![0-9])/) {
            let part = match.output
            if match.range.lowerBound > text.startIndex, text[text.index(before: match.range.lowerBound)].isNumber { continue }
            guard let month = part.2 ?? part.5 ?? part.7, let day = part.3 ?? part.6 ?? part.8 else { continue }
            let date = String(part.1) + "-" + pad(month) + "-" + pad(day)
            if InvestmentSchema.isDate(date) { found.insert(date) }
        }
        return found.count == 1 ? found.first : nil
    }

    /// The date a text itself calls its date of publication, near its beginning.
    public static func published(in text: String) -> String? {
        for line in text.prefix(head).split(whereSeparator: \.isNewline).prefix(30) {
            let line = fold(String(line))
            guard let label = line.prefixMatch(of: /[#>*\- ]*(?:发布日期|发布时间|公告日期|发表日期|发表时间|published|publication date|date published)\**\s*:\s*/) else { continue }
            return date(in: String(line[label.range.upperBound...]))
        }
        return nil
    }

    private static func pad(_ text: Substring) -> String { text.count == 1 ? "0" + text : String(text) }
}
