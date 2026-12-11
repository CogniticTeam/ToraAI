import Foundation

enum ModelBrand: String, Sendable {
    case deepSeek = "DeepSeek", openAI = "OpenAI", claude = "Claude", gemini = "Gemini", gemma = "Gemma"
    case qwen = "Qwen", doubao = "Doubao", kimi = "Kimi", miniMax = "MiniMax", glm = "GLM"
    case grok = "Grok", hunyuan = "Hunyuan", mistral = "Mistral", meta = "Meta", stepFun = "StepFun", miMo = "MiMo"
    case alibabaCloud = "AlibabaCloud", siliconFlow = "SiliconFlow", volcengine = "Volcengine"
    case openRouter = "OpenRouter", ppio = "PPIO", ollama = "Ollama", zai = "ZAI"
    case apple, unknown

    static func resolve(_ option: ChatModel?) -> Self {
        guard let option else { return .unknown }
        if option.source == .appleLocal || option.source == .appleCloud { return .apple }
        if option.source == .chatGPT { return .openAI }
        // Resolve the actual model before its hosting service. Display names may be arbitrary aliases.
        let model = option.model.lowercased()
        let families: [(String, Self)] = [
            (#"deepseek"#, .deepSeek), (#"claude|anthropic"#, .claude), (#"gemini"#, .gemini), (#"gemma"#, .gemma),
            (#"qwen|qwq|qvq"#, .qwen), (#"doubao|(^|[/_-])seed-"#, .doubao), (#"kimi|moonshot"#, .kimi),
            (#"minimax|(^|/)abab"#, .miniMax), (#"(^|[/_-])glm[\d-]"#, .glm), (#"grok"#, .grok),
            (#"hunyuan"#, .hunyuan), (#"mistral|codestral|pixtral|devstral|ministral"#, .mistral),
            (#"llama"#, .meta), (#"(^|[/_-])step[\d-]"#, .stepFun), (#"mimo"#, .miMo),
            (#"(^|/)(gpt-|chatgpt-|o[134]([-.]|$))|codex"#, .openAI)
        ]
        if let match = families.first(where: { model.range(of: $0.0, options: .regularExpression) != nil }) { return match.1 }
        switch option.providerID {
        case "deepseek": return .deepSeek
        case "openai": return .openAI
        case "anthropic": return .claude
        case "google", "gemini": return .gemini
        case "xai", "grok": return .grok
        case "minimax-cn", "minimax-global": return .miniMax
        case "bigmodel": return .glm
        case "zai": return .zai
        case "kimi-cn", "kimi-global": return .kimi
        case "hunyuan": return .hunyuan
        case "mimo": return .miMo
        case "stepfun", "stepfun-global": return .stepFun
        case "volcengine": return .volcengine
        case "dashscope": return .alibabaCloud
        case "siliconflow": return .siliconFlow
        case "openrouter": return .openRouter
        case "ppio": return .ppio
        case "ollama": return .ollama
        default: return .unknown
        }
    }
}
