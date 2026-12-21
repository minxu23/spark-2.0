import Foundation

extension ModelUsage {
    // Reference list for standard text requests. User overrides take precedence.
    // https://platform.claude.com/docs/en/about-claude/pricing and https://openrouter.ai/<model>
    static func reference(_ target: ModelConnection) -> Rate? {
        let name = target.model.trimmingCharacters(in:.whitespacesAndNewlines)
        switch (target.provider, name) {
        case (.claude,"claude-haiku-5-5"), (.router,"anthropic/claude-haiku-5.5"),
             (.router,"openai/gpt-6-luna"): return Rate(input:0.1,output:0.5)
        case (.claude,"claude-sonnet-5-5"), (.router,"anthropic/claude-sonnet-5.5"),
             (.router,"openai/gpt-6.2-sol"): return Rate(input:2,output:10)
        case (.claude,"claude-opus-5-5"), (.router,"anthropic/claude-opus-5.5"): return Rate(input:4,output:20)
        case (.claude,"claude-fable-5-1"): return Rate(input:10,output:50)
        case (.router,"google/gemini-3.8-flash"): return Rate(input:0.75,output:3.75)
        case (.router,"google/gemini-3.1-flash-lite"): return Rate(input:0.25,output:1.5)
        case (.router,"moonshotai/kimi-k2.6"): return Rate(input:0.57,output:2.4)
        case (.router,"openai/gpt-6.1-terra"): return Rate(input:1,output:5)
        case (.router,"deepseek/deepseek-v4-pro"): return Rate(input:0.8882,output:1.508)
        case (.router,"deepseek/deepseek-v4.1-flash"): return Rate(input:0.05,output:0.48)
        case (.router,"qwen/qwen3.8-flash"): return Rate(input:0.15,output:0.47)
        case (.router,"qwen/qwen4-max"): return Rate(input:1.425,output:4.275)
        case (.router,"z-ai/glm-5.3-flash"): return Rate(input:0.042,output:0.184)
        case (.router,"z-ai/glm-5.4"): return Rate(input:1.2,output:4)
        default: return nil
        }
    }
}
