import Foundation
import SparkCore

/// The model that the person chose. Nothing here picks another one by itself.
public struct ModelChoice: Codable, Sendable, Equatable {
    public enum Provider: String, Codable, CaseIterable, Sendable, Identifiable {
        case openRouter, anthropic, compatible

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .openRouter: "OpenRouter"
            case .anthropic: "Anthropic（Claude）"
            case .compatible: "OpenAI 兼容接口"
            }
        }

        /// Names to pick from, so that nobody has to type them. The person may enter any other.
        public var suggestions: [String] {
            switch self {
            case .anthropic: ["claude-sonnet-5-6", "claude-opus-5-6", "claude-haiku-5-5", "claude-fable-5-2"]
            case .openRouter:
                ["anthropic/claude-sonnet-5.5", "anthropic/claude-opus-5.5", "anthropic/claude-haiku-5.5",
                 "deepseek/deepseek-v4.1-flash", "qwen/qwen3.8-flash", "z-ai/glm-5.3-flash", "openai/gpt-6-luna", "google/gemini-3.1-flash-lite",
                 "z-ai/glm-5.4", "openai/gpt-6.1-terra", "openai/gpt-6.2-sol", "qwen/qwen4-max", "deepseek/deepseek-v4-pro",
                 "google/gemini-3.8-flash", "moonshotai/kimi-k2.6"]
            case .compatible: []
            }
        }

        /// Strong ones for the brief of the day. The first is taken until the person enters another.
        public var briefSuggestions: [String] {
            switch self {
            case .anthropic: ["claude-sonnet-5-6", "claude-opus-5-6", "claude-fable-5-2"]
            case .openRouter: ["anthropic/claude-sonnet-5.6", "anthropic/claude-opus-5.6", "openai/gpt-6.2-sol"]
            case .compatible: []
            }
        }
    }

    /// The model's name for a row: without the maker in front and the date at the end. What is sent stays whole.
    public static func short(_ name: String) -> String {
        let last = name.split(separator: "/").last.map(String.init) ?? name
        let plain = last.replacing(/[-@](20\d{6}|20\d\d-\d\d-\d\d|2\d(0[1-9]|1[0-2])|(0[1-9]|1[0-2])([0-2]\d|3[01]))$/, with: "")
        return plain.isEmpty ? last : plain
    }

    public var provider: Provider
    public var model: String
    /// Only for a compatible service.
    public var base: String

    public init(provider: Provider, model: String, base: String = "") {
        (self.provider, self.model) = (provider, model.trimmingCharacters(in: .whitespacesAndNewlines))
        self.base = provider == .compatible ? base.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    public var title: String { provider.title + " · " + model }
}

/// Asks the chosen model, after Spark 1.0 (`LLM.swift`, 547c105): without thinking where that is possible,
/// and once more with a larger limit when an answer was cut off.
struct ModelClient: Sendable {
    typealias Load = Assistant.Load

    struct Failure: LocalizedError, Equatable {
        let errorDescription: String?
        /// The service refuses, and would refuse the next question as well.
        let isRefusal: Bool
        /// The model does not want to write about this text. Asking the same again brings nothing.
        let isAboutText: Bool
        init(_ reason: String, isRefusal: Bool = false, isAboutText: Bool = false) { (errorDescription, self.isRefusal, self.isAboutText) = (reason, isRefusal, isAboutText) }
    }

    /// No network, or a locked phone. The work goes on later and is no failure.
    struct Interrupted: Error, Equatable {
        let reason: String
        /// The connection broke off after the question was sent, which may have been paid for.
        var isBroken = false
        /// The answer came and could not be kept.
        var isStorage = false
    }

    let choice: ModelChoice
    let key: String
    let load: Load

    private struct Answer { let text: String; let isCut: Bool; var limit = 0 }
    private struct Refused: Error {
        let status: Int
        let reason: String
        let detail: String
        let isRegional: Bool
    }

    static func hiding(_ key: String, in words: String) -> String { key.isEmpty ? words : words.replacingOccurrences(of: key, with: "…") }

    static func address(_ base: String) -> URL? {
        var base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let parts = URLComponents(string: base), parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, let url = parts.url else { return nil }
        return parts.path.hasSuffix("/chat/completions") ? url : url.appending(path: "chat/completions")
    }

    func complete(_ prompt: String, limit: Int = 4000, timeout: TimeInterval = 600) async throws -> String {
        try Task.checkCancellation()
        guard !choice.model.isEmpty else { throw Failure("还没有填模型名。") }
        do {
            let text = choice.provider == .anthropic ? try await anthropic(prompt, limit, timeout) : try await compatible(prompt, limit, timeout)
            let clean = Self.tidy(text)
            guard !clean.isEmpty else { throw Failure("模型没有返回正文，请重试或换一个模型。") }
            return clean
        } catch let refused as Refused {
            if refused.isRegional {
                throw Failure("\(choice.title) 在当前地区不可用。请在「助手与模型」中选择其他模型，点「测试一下」，成功后再保存。", isRefusal: true)
            }
            throw Failure(Self.words(refused), isRefusal: [401, 402, 403, 404, 429].contains(refused.status))
        }
    }

    // MARK: Services

    private func post(_ url: URL, _ headers: [String: String], _ body: Data, _ timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let data: Data, status: Int
        do { (data, status) = try await load(request) } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .networkConnectionLost: throw Interrupted(reason: "连接断了，稍后接着做。", isBroken: true)
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: throw Interrupted(reason: "没有网络，连上后接着做。")
            case .timedOut: throw Failure("模型没有及时回应，请重试。")
            default: throw Failure("连不上模型服务，请检查网络和接口地址。")
            }
        }
        guard status == 200 else {
            let value = (try? ForeignJSON.object(data)) as? [String: Any]
            let said = (value?["error"] as? [String: Any])?["message"] as? String ?? value?["error"] as? String ?? value?["message"] as? String ?? ""
            let isRegional = status == 403 && said.localizedCaseInsensitiveContains("not available in your region")
            // What is said is kept on the phone, and some services repeat the key.
            throw Refused(status: status, reason: String(Self.hiding(key, in: said).prefix(200)),
                          detail: String(decoding: data.prefix(2000), as: UTF8.self), isRegional: isRegional)
        }
        return data
    }

    private func anthropic(_ prompt: String, _ limit: Int, _ timeout: TimeInterval) async throws -> String {
        func ask(_ limit: Int) async throws -> Answer {
            // Models differ in how they are told not to think. Some cannot be told at all.
            var thinking: String? = "disabled", effort: String?
            while true {
                // What it thinks counts too. A small limit would cut the answer off, and the next one is paid again.
                let used = thinking == nil ? max(limit, 20_000) : limit
                var body: [String: Any] = ["model": choice.model, "max_tokens": used, "messages": [["role": "user", "content": prompt]]]
                if let thinking { body["thinking"] = ["type": thinking] }
                if let effort { body["output_config"] = ["effort": effort] }
                do {
                    let data = try await post(URL(string: "https://api.anthropic.com/v1/messages")!, ["x-api-key": key, "anthropic-version": "2023-06-01"],
                                              JSONSerialization.data(withJSONObject: body), timeout)
                    guard let value = try? ForeignJSON.object(data) as? [String: Any], let parts = value["content"] as? [[String: Any]]
                    else { throw Failure("读不懂模型服务的答复。") }
                    let reason = value["stop_reason"] as? String
                    if ["refusal", "model_context_window_exceeded"].contains(reason) { throw Failure(reason == "refusal" ? "模型拒绝写完这一段，请换一个模型。" : "文字超过了这个模型能读的长度，请换一个模型。", isAboutText: reason == "refusal") }
                    return Answer(text: parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(),
                                  isCut: reason == "max_tokens", limit: used)
                } catch let refused as Refused where refused.status == 400 && thinking != nil && refused.detail.lowercased().contains("thinking") {
                    // Some cannot be told not to think, and name the way to think as little as they can.
                    if thinking == "disabled", refused.detail.contains("output_config.effort") {
                        (thinking, effort) = ("adaptive", "low")
                    } else {
                        (thinking, effort) = (thinking == "disabled" && refused.detail.contains("between_tools") ? "between_tools" : nil, nil)
                    }
                }
            }
        }
        var answer = try await ask(limit)
        if answer.isCut, answer.limit < 20_000 { answer = try await ask(20_000) }
        // Half a text would look like a whole one.
        guard !answer.isCut else { throw Failure("模型的答复超过了长度上限，没有写完。请重试或换一个模型。") }
        return answer.text
    }

    private func compatible(_ prompt: String, _ limit: Int, _ timeout: TimeInterval) async throws -> String {
        let isRouter = choice.provider == .openRouter
        guard let url = isRouter ? URL(string: "https://openrouter.ai/api/v1/chat/completions") : Self.address(choice.base) else {
            throw Failure("接口地址不对。请填以 https:// 开头的地址，到 /v1 为止。")
        }
        var name = "max_tokens"
        func send(_ limit: Int, _ effort: String?) async throws -> Data {
            var body: [String: Any] = ["model": choice.model, "messages": [["role": "user", "content": prompt]], name: limit]
            if let effort { body["reasoning"] = ["effort": effort] }
            return try await post(url, ["Authorization": "Bearer " + key, "Accept": "application/json"], JSONSerialization.data(withJSONObject: body), timeout)
        }
        func ask(_ limit: Int, _ effort: String?) async throws -> Answer {
            let data: Data
            do { data = try await send(limit, effort) } catch let refused as Refused where refused.status == 400 && name == "max_tokens" && refused.detail.contains("max_completion_tokens") {
                // The newer models of OpenAI want another name.
                name = "max_completion_tokens"
                data = try await send(limit, effort)
            }
            guard let value = try? ForeignJSON.object(data) as? [String: Any], let first = (value["choices"] as? [[String: Any]])?.first,
                  let message = first["message"] as? [String: Any] else { throw Failure("读不懂模型服务的答复，这个接口可能不兼容。") }
            let text = message["content"] as? String ?? (message["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
            if ["content_filter", "error"].contains(first["finish_reason"] as? String) { throw Failure("模型中途停下了，没有写完。请重试或换一个模型。", isAboutText: first["finish_reason"] as? String == "content_filter") }
            return Answer(text: text, isCut: first["finish_reason"] as? String == "length")
        }
        var effort: String? = isRouter ? "none" : nil, answer: Answer
        do { answer = try await ask(limit, effort) } catch let refused as Refused where effort != nil && [400, 422].contains(refused.status) {
            // This one always thinks.
            effort = nil
            // What it thinks counts too. A small limit would cut the answer off, and the next one is paid again.
            answer = try await ask(max(limit, 20_000), nil)
        }
        if answer.isCut, limit < 32_000 {
            // Some services allow less than that.
            do { answer = try await ask(32_000, effort ?? (isRouter ? "low" : nil)) } catch let refused as Refused where [400, 422].contains(refused.status) {}
        }
        guard !answer.isCut else { throw Failure("模型的答复超过了长度上限，没有写完。请重试或换一个模型。") }
        return answer.text
    }

    private static func words(_ refused: Refused) -> String {
        let reason = switch refused.status {
        case 401: "密钥无效，请到「助手与模型」重新填写。"
        case 402: "模型账号的可用额度不足。"
        case 403: "模型服务拒绝了访问，请核对账号能不能用这个模型。"
        case 404: "模型服务里没有这个模型，请核对模型名。"
        case 429: "模型服务说请求太频繁或额度已用完，过一会儿再试。"
        case 500...: "模型服务暂时出错（\(refused.status)），过一会儿再试。"
        default: "模型服务没有接受请求（\(refused.status)），请核对模型名。"
        }
        return reason + (refused.reason.isEmpty ? "" : "原话：" + refused.reason)
    }

    // MARK: Tidying

    /// Takes out thoughts that got into the text, and the spaces between Chinese and Latin letters.
    static func tidy(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Thoughts stand at the beginning. Further down the text itself may speak of the mark.
        while text.lowercased().hasPrefix("<think>") {
            guard let end = text.range(of: "</think>", options: .caseInsensitive) else { return "" }
            text = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Some services leave out the first mark.
        if let end = text.range(of: "</think>", options: .caseInsensitive), text.range(of: "<think>", options: .caseInsensitive) == nil {
            text = text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let code = try! NSRegularExpression(pattern: "```[\\s\\S]*?```|`[^`\\n]*`")
        let cjk = "\\x{4E00}-\\x{9FFF}\\x{3400}-\\x{4DBF}"
        let space = try! NSRegularExpression(pattern: "(?<=[\(cjk)])[ \\t]+(?=[A-Za-z0-9])|(?<=[A-Za-z0-9])[ \\t]+(?=[\(cjk)])")
        let source = text as NSString
        var result = "", last = 0
        func clean(_ range: NSRange) {
            let part = source.substring(with: range)
            result += space.stringByReplacingMatches(in: part, range: NSRange(location: 0, length: (part as NSString).length), withTemplate: "")
        }
        for match in code.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            clean(NSRange(location: last, length: match.range.location - last))
            result += source.substring(with: match.range)
            last = match.range.upperBound
        }
        clean(NSRange(location: last, length: source.length - last))
        return result
    }
}
