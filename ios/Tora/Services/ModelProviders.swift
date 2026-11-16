import Foundation

struct ModelProvider: Identifiable, Equatable, Sendable {
    let id: String
    private let titleKey: String
    var title: String { L10n.runtime(titleKey) }
    let baseURL: String
    let keyURL: URL?
    let requiresKey: Bool
    let allowsCustomAddress: Bool

    init(_ id: String, _ title: String, _ baseURL: String, keyURL: String? = nil,
         requiresKey: Bool = true, allowsCustomAddress: Bool = false) {
        self.id = id
        self.titleKey = title
        self.baseURL = baseURL
        self.keyURL = keyURL.flatMap(URL.init(string:))
        self.requiresKey = requiresKey
        self.allowsCustomAddress = allowsCustomAddress
    }

    static let all: [ModelProvider] = [
        ModelProvider("custom", "自定义", "", allowsCustomAddress: true),
        ModelProvider("deepseek", "DeepSeek", "https://api.deepseek.com/v1", keyURL: "https://platform.deepseek.com/api_keys"),
        ModelProvider("volcengine", "火山引擎", "https://ark.cn-beijing.volces.com/api/v3", keyURL: "https://console.volcengine.com/ark"),
        ModelProvider("minimax-cn", "MiniMax CN", "https://api.minimax.chat/v1", keyURL: "https://platform.minimaxi.com"),
        ModelProvider("minimax-global", "MiniMax Global", "https://api.minimax.io/v1", keyURL: "https://www.minimax.io"),
        ModelProvider("bigmodel", "Bigmodel", "https://open.bigmodel.cn/api/paas/v4", keyURL: "https://open.bigmodel.cn/usercenter/apikeys"),
        ModelProvider("dashscope", "阿里云百炼", "https://dashscope.aliyuncs.com/compatible-mode/v1", keyURL: "https://bailian.console.aliyun.com"),
        ModelProvider("mimo", "Xiaomi MIMO", "https://api.xiaomimimo.com/v1", keyURL: "https://www.xiaomimimo.com"),
        ModelProvider("siliconflow", "硅基流动", "https://api.siliconflow.cn/v1", keyURL: "https://cloud.siliconflow.cn/account/ak"),
        ModelProvider("zai", "Z.ai", "https://api.z.ai/api/paas/v4", keyURL: "https://z.ai"),
        ModelProvider("openrouter", "OpenRouter", "https://openrouter.ai/api/v1", keyURL: "https://openrouter.ai/keys"),
        ModelProvider("kimi-cn", "Kimi CN", "https://api.moonshot.cn/v1", keyURL: "https://platform.moonshot.cn/console/api-keys"),
        ModelProvider("kimi-global", "Kimi Global", "https://api.moonshot.ai/v1", keyURL: "https://platform.moonshot.ai/console/api-keys"),
        ModelProvider("byteplus", "BytePlus", "https://ark.ap-southeast.bytepluses.com/api/v3", keyURL: "https://www.byteplus.com"),
        ModelProvider("hunyuan", "腾讯混元", "https://api.hunyuan.cloud.tencent.com/v1", keyURL: "https://console.cloud.tencent.com/hunyuan"),
        ModelProvider("ppio", "PPIO", "https://api.ppinfra.com/v3/openai", keyURL: "https://ppinfra.com"),
        ModelProvider("ollama", "Ollama（本地）", "", requiresKey: false, allowsCustomAddress: true)
    ]

    static func find(_ id: String?) -> ModelProvider {
        all.first { $0.id == (id ?? "custom") } ?? all[0]
    }
}
