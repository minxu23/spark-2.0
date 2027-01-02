import Foundation

public struct ResearchDialogue: Codable, Equatable, Sendable {
    public enum Step:String, Codable, Sendable {
        case outline = "研究框架", clarify = "深度澄清", debate = "思辨模式", writing = "生成报告"
    }
    public struct Turn: Codable, Equatable, Sendable {
        public let step:Step
        public let answer:String
    }
    public var question = ""
    public var plan = ""
    public var clarify = false
    public var debate = false
    public var draft = ""
    public private(set) var turns = [Turn]()
    public private(set) var step:Step = .outline
    public init() {}

    public var prompt:String {
        switch step {
        case .outline: return "要解释什么变化，比较哪两种情况？"
        case .clarify: return "把要衡量的结果说具体些。和什么基线比，在什么时间和条件下，什么算成功？"
        case .debate: return "假设观察到的变化有另一个原因。怎样区分它们？哪条反证足以改变你的判断？"
        case .writing: return "研究范围已确定，准备逐段取证。"
        }
    }
    public mutating func advance(skip:Bool = false) {
        switch step {
        case .outline:
            guard !question.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
            step = clarify ? .clarify : debate ? .debate : .writing
        case .clarify, .debate:
            let answer = draft.trimmingCharacters(in:.whitespacesAndNewlines)
            guard skip || !answer.isEmpty else { return }
            if !skip { turns.append(.init(step:step,answer:answer)) }
            draft = ""
            step = step == .clarify && debate ? .debate : .writing
        case .writing: break
        }
    }
    public var brief:String {
        ([question,plan]+turns.map { $0.step.rawValue+" · "+$0.answer })
            .filter { !$0.isEmpty }.joined(separator:"\n")
    }

    public enum Page:String, CaseIterable, Sendable {
        case summary = "摘要", insights = "洞见", body = "全文"
        public func text(in markdown:String) -> String {
            let lines = markdown.components(separatedBy:"\n")
            guard let start = lines.firstIndex(of:"## "+rawValue) else { return self == .body ? markdown : "" }
            // The assumptions are read with the body, and a partly signed
            // report says so on every page.
            let rows = lines.dropFirst(start+1).prefix { !$0.hasPrefix("## ") || self == .body && $0 == "## 待核（假设）" }
            var text = rows.joined(separator:"\n")
            if self == .body, !rows.contains("## 待核（假设）"), let held = lines.firstIndex(of:"## 待核（假设）") {
                text += "\n\n" + lines[held...].prefix { $0 == "## 待核（假设）" || !$0.hasPrefix("## ") }.joined(separator:"\n")
            }
            if let note = lines.first(where:{ $0.hasPrefix("> 部分签发") }) { text = note.dropFirst(2) + "\n\n" + text }
            return text.trimmingCharacters(in:.whitespacesAndNewlines)
        }
    }
}

extension ResearchArchive {
    public struct ReadingExcerpt: Sendable, Codable {
        public let title:String
        public let revision:Int
        public let paragraphs:[String]
        public init(title:String, revision:Int, paragraphs:[String]) {
            self.title = title; self.revision = revision; self.paragraphs = paragraphs
        }
    }

    public func excerpt(evidence number:Int) -> String? {
        guard let graph = evidence, let excerpts,
              let a = graph.anchors.first(where:{ $0.evidence == number }),
              a.source > 0, a.source <= graph.sources.count, a.source <= excerpts.count,
              !graph.sources[a.source-1].restricted else { return nil }
        let text = excerpts[a.source-1]
        guard a.matches(text.paragraphs) else { return nil }
        return "E\(number) · "+text.title+"\n"+String(text.paragraphs[a.paragraph-1].dropFirst(a.offset).prefix(a.length))
    }
}

extension ResearchArchive {
    /// Resolve references against this edition's verified anchor map. Keep
    /// unresolved numbers visible so a broken link never looks like a clean claim.
    public struct ReadingLine: Sendable {
        public struct Reference:Identifiable, Sendable {
            public let id:Int
            public let title:String?
        }
        public let prose:String
        public let references:[Reference]
    }

    public func readingLine(_ paragraph:String) -> ReadingLine {
        var seen = Set<Int>()
        var refs = [ReadingLine.Reference]()
        var prose = paragraph
        for match in paragraph.matches(of:/\[E([1-9][0-9]*)\]/) {
            guard let id = Int(match.1), seen.insert(id).inserted else { continue }
            let title:String?
            if let anchor = evidence?.anchors.first(where:{ $0.evidence == id }),
               let excerpts, anchor.source > 0, excerpts.indices.contains(anchor.source - 1), excerpt(evidence:id) != nil {
                title = excerpts[anchor.source - 1].title
            } else { title = nil }
            refs.append(.init(id:id,title:title))
            prose = prose.replacingOccurrences(of:String(match.0),with:"")
        }
        return .init(prose:prose.trimmingCharacters(in:.whitespaces),references:refs)
    }
}
