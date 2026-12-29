import Foundation

enum CompatibleEndpoint {
    static let preference = "model.compatible.base"
    static var current: String { UserDefaults.standard.string(forKey: preference) ?? "" }

    static func validate(_ text: String) throws -> String {
        var base = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard base.count <= 512, base.hasPrefix("https://"),
              let parts = URLComponents(string: base), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (1...65535).contains(parts.port ?? 443),
              !base.contains("\\"), !base.contains("%"), !base.contains(where: \.isWhitespace),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              !parts.path.hasSuffix("/chat/completions"), parts.url != nil else {
            throw LibraryWriter.Failure("请填写 HTTPS 接口根地址，例如 https://api.example.com/v1，不要包含密钥、参数或 /chat/completions。")
        }
        return base
    }
}

enum ModelRole: String, CaseIterable, Sendable {
    case answer, planner, report, summary, quality, episode, translation
    var defaultRouterModel: String {
        switch self {
        case .answer, .summary, .translation: "anthropic/claude-haiku-5.5"
        case .planner, .report, .quality, .episode: "anthropic/claude-sonnet-5.5"
        }
    }

    var title: String {
        switch self {
        case .answer: "问答模型"
        case .planner: "规划与智能体"
        case .report: "深度研究与报告"
        case .summary: "日常摘要"
        case .quality: "高质量摘要"
        case .episode: "播客与会议整理"
        case .translation: "翻译"
        }
    }
}

extension ModelService {
    var suggestedModels: [String] {
        switch self {
        case .local: ["qwen3.8:27b-mlx", "qwen3:8b", "qwen3:14b"]
        case .compatible: ["deepseek-chat", "deepseek-reasoner", "gpt-4o-mini"]
        case .claude: ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5", "claude-fable-5-1"]
        case .router:
            ["anthropic/claude-sonnet-5.5", "anthropic/claude-opus-5.5", "anthropic/claude-haiku-5.5",
             "deepseek/deepseek-v4.1-flash", "qwen/qwen3.8-flash", "z-ai/glm-5.3-flash",
             "openai/gpt-6-luna", "google/gemini-3.1-flash-lite", "z-ai/glm-5.4",
             "openai/gpt-6.1-terra", "openai/gpt-6.2-sol", "qwen/qwen4-max",
             "deepseek/deepseek-v4-pro", "google/gemini-3.8-flash", "moonshotai/kimi-k2.6"]
        }
    }
}

extension LibraryJobs {
    private func legacyReviewProvider(_ name: String) -> ModelService {
        guard !hasExplicitAnswerProvider else { return provider }
        let model = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = model.split(separator: "/", omittingEmptySubsequences: false)
        // Ollama also accepts namespace/model and tagged names.
        let vendors: Set<String> = ["anthropic", "openai", "google", "deepseek", "qwen", "z-ai", "moonshotai"]
        guard parts.count == 2, vendors.contains(String(parts[0])), !parts[1].isEmpty,
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
              parts[1].first?.isLetter == true || parts[1].first?.isNumber == true else { return .local }
        return .router
    }

    func chosenProvider(_ role: ModelRole) -> ModelService? {
        switch role {
        case .answer: return hasExplicitAnswerProvider ? provider : legacyReviewProvider(model)
        case .episode: return episodeProvider
        default:
            if let raw = modelRoutes[role.rawValue], role != .planner || !raw.isEmpty {
                return ModelService(rawValue: raw)
            }
            return role == .planner && !planner.isEmpty ? legacyReviewProvider(planner) : nil
        }
    }

    func setProvider(_ value: ModelService?, for role: ModelRole) {
        switch role {
        case .answer:
            guard let value, value != provider || !hasExplicitAnswerProvider else { return }
            let legacyModel = !hasExplicitAnswerProvider && chosenProvider(.answer) == value ? model : ""
            let legacyPlanner = (modelRoutes[ModelRole.planner.rawValue] ?? "").isEmpty &&
                !hasExplicitAnswerProvider && chosenProvider(.planner) == value ? planner : ""
            provider = value
            if model.isEmpty, !legacyModel.isEmpty { model = legacyModel }
            if planner.isEmpty, !legacyPlanner.isEmpty { planner = legacyPlanner }
        case .episode: episodeProvider = value
        case .planner:
            if let value, chosenProvider(.planner) == value, (modelRoutes[role.rawValue] ?? "").isEmpty,
               modelRoutes[role.rawValue + "." + value.rawValue] == nil, !planner.isEmpty {
                modelRoutes[role.rawValue + "." + value.rawValue] = planner
            }
            modelRoutes[role.rawValue] = value?.rawValue ?? "follow"
        default: modelRoutes[role.rawValue] = value?.rawValue ?? "follow"
        }
    }

    func setModel(_ name: String, for role: ModelRole) {
        guard let service = chosenProvider(role) else { return }
        switch role {
        case .answer: model = name
        case .episode:
            if service == .local { summaryModel = name }
            else { episodeCloudModels[service.rawValue] = name }
        default:
            modelRoutes[role.rawValue] = service.rawValue
            modelRoutes[role.rawValue + "." + service.rawValue] = name
        }
    }

    func target(_ role: ModelRole) -> ModelConnection {
        if role == .episode { return episodeTarget }
        let content = role == .summary || role == .quality || role == .translation
        guard let service = chosenProvider(role) else {
            if role == .quality { return target(.summary) }
            if role == .translation { return episodeTarget }
            if role == .summary {
                let local = savedLocalModel.trimmingCharacters(in:.whitespacesAndNewlines)
                return .init(provider:.local, model:local.isEmpty ? "qwen3.8:27b-mlx" : local, podcast:true)
            }
            return target(.answer)
        }
        let name: String
        if role == .answer { name = model }
        else {
            let legacy = role == .planner && (modelRoutes[role.rawValue] ?? "").isEmpty ? planner : ""
            name = modelRoutes[role.rawValue + "." + service.rawValue] ?? legacy
        }
        return .init(provider:service, model:name.trimmingCharacters(in:.whitespacesAndNewlines), podcast:content)
    }
}

extension Subscription {
    var usesEpisodeModel: Bool { kind == "播客" || kind == "会议" }
}
