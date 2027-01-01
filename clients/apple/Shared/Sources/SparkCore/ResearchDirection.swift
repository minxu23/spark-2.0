import Foundation

/// The qualifier is established from the question alone, before any document can anchor planning.
public struct ResearchDirection: Sendable {
    public let subject: String
    public let beneficiary: String?
    public init(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var pair: (String,String)?
        if query.hasPrefix("面向"), let split = query.lastIndex(of:"的") {
            pair = (String(query[query.index(after:split)...]),String(query[..<split].dropFirst(2)))
        } else if let split = query.range(of:" for ",options:.caseInsensitive) {
            pair = (String(query[..<split.lowerBound]),String(query[split.upperBound...]))
        }
        if let (x,y) = pair, !x.trimmingCharacters(in:.whitespaces).isEmpty,
           !y.trimmingCharacters(in:.whitespaces).isEmpty {
            subject = x.trimmingCharacters(in:.whitespaces)
            beneficiary = y.trimmingCharacters(in:.whitespaces)
        } else {
            subject = query
            beneficiary = nil
        }
    }
    public var brief: String {
        guard let beneficiary else { return "研究对象「\(subject)」。保持问题原方向，案例只能提供证据。" }
        return "研究对象「\(subject)」服务于「\(beneficiary)」。从后者的实际工作流推导前者需要提供的能力、代价和失效边界。禁止反转作用方向或用一个案例替代主题。"
    }
}
