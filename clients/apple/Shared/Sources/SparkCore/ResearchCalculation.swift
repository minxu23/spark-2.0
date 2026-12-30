import Foundation

/// Verify only explicit arithmetic. The model cannot supply executable code or select tools.
/// Units and whether an input represents the right measure still require evidence review.
public enum ResearchCalculation {
    public static func validate(_ text: String) throws {
        for part in text.components(separatedBy: "⟦").dropFirst() {
            guard let end = part.firstIndex(of: "⟧") else { throw ResearchFailure("算式缺少结束符。") }
            let equation = String(part[..<end])
            let terms = equation.split(whereSeparator: \.isWhitespace).map(String.init)
            guard terms.count == 5, terms[3] == "=", let a = Double(terms[0]),
                  let b = Double(terms[2]), let expected = Double(terms[4]),
                  a.isFinite, b.isFinite, expected.isFinite else {
                throw ResearchFailure("算式须为 ⟦17 - 14 = 3⟧ 形式，数值外不要带单位。")
            }
            let result: Double
            switch terms[1] {
            case "+": result = a + b
            case "-", "−": result = a - b
            case "*", "×": result = a * b
            case "/", "÷":
                guard b != 0 else { throw ResearchFailure("分母为零。") }
                result = a / b
            default: throw ResearchFailure("不支持的算式或分母为零。")
            }
            guard result.isFinite, abs(result - expected) <= max(1, abs(result)) * 1e-10 else {
                throw ResearchFailure("算式复算失败，请重新计算，四舍五入写在算式外。")
            }
        }
    }
}

extension ResearchCalculation {
    /// Detect a specific denominator change. Do not turn all numerical forecasts
    /// into errors, or compare percentages that refer to different values.
    static func probabilityIssue(_ claim: String, evidence: [String]) -> String? {
        guard claim.contains("概率") || claim.contains("几率") else { return nil }
        func normalize(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "％", with: "%")
                .replacingOccurrences(of: "percent", with: "%").filter { !$0.isWhitespace }
        }
        func statements(_ s: String) -> [String] {
            normalize(s).components(separatedBy: CharacterSet(charactersIn: "。；！？\n"))
        }
        func probabilities(_ text: String) -> Set<String> {
            let pattern = #"(?:概率|几率)(?:约为|约有|是|为|达|约|达到)?([0-9]+(?:\.[0-9]+)?%)|([0-9]+(?:\.[0-9]+)?%)(?:的)?(?:概率|几率)"#
            guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
            var result = Set<String>()
            for sentence in statements(text) {
                let s = sentence as NSString
                for match in re.matches(in:sentence, range:NSRange(location:0,length:s.length)) {
                    let prefix = s.substring(to:match.range.location)
                    if ["不等于","不代表","不是","并非","不能视为","未必是","并不意味着"].contains(where:prefix.hasSuffix) { continue }
                    let group = match.range(at:1).location == NSNotFound ? 2 : 1
                    result.insert(s.substring(with:match.range(at:group)))
                }
            }
            return result
        }
        let asserted = probabilities(claim)
        guard !asserted.isEmpty else { return nil }
        let supplied = Set(evidence.flatMap { probabilities($0) })
        let terms = ["情景","所考察的案例","所考察案例","模拟案例","模拟场景","ofthecasesweexamine","ofscenarios","ofthescenarios"]
        let fragments = evidence.flatMap { statements($0) }
        for value in asserted.subtracting(supplied).sorted() {
            let number = NSRegularExpression.escapedPattern(for:value)
            if fragments.contains(where: { s in
                s.range(of:"(?<![0-9.])"+number, options:.regularExpression) != nil && terms.contains(where:s.contains)
            }) {
                return "引文中的 \(value) 对应所考察情景的占比。请保留原分母，或提供明确支持发生概率的引文。"
            }
        }
        return nil
    }
}
