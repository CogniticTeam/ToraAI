import Foundation

enum AttachmentKind: String, Codable, Sendable { case image, video, file }

struct MediaCapabilities: Equatable, Sendable {
    var images = false
    var videos = false
    var files = false
    var documentParsing = false
    var canUpload: Bool { images || videos || files }
    func accepts(_ kind: AttachmentKind) -> Bool {
        switch kind { case .image: images; case .video: videos; case .file: files }
    }

    static func resolve(model: String, types: [String]?, vision: Bool? = nil) -> Self {
        if let vision { return Self(images: vision) }
        if let types {
            let types = types.map { $0.lowercased() }
            return Self(images: types.contains { $0 == "image" || $0.hasPrefix("image/") },
                        videos: types.contains { $0 == "video" || $0.hasPrefix("video/") },
                        files: types.contains { $0 == "file" || $0 == "document" || $0 == "application/pdf" })
        }
        // Match the desktop's conservative vision-family detection. An explicit text-only catalog always wins.
        let expression = #"(gpt-4o|gpt-4\.1|gpt-4-turbo|gpt-[56]|o1(?!-mini)|o3(?!-mini)|o4|claude-(?:[3-9]|opus|sonnet|haiku)|gemini|gemma-3|qwen[\d.]*[-_]?vl|qvq|deepseek-vl|doubao-seed|seed-1\.[56]|kimi-(?:latest|vl|vision)|vision|multimodal|llava|minicpm-v|internvl|pixtral|grok-4|grok.*vision|step-1[vo]|step-3\.7-flash|glm-4v|glm-\d\.\dv|ernie.*vl|molmo|cogvlm)"#
        let hasImage = model.range(of: expression, options: [.regularExpression, .caseInsensitive]) != nil
            || model.lowercased().split(separator: "/").last == "deepseek-flash"
        return Self(images: hasImage)
    }
}

enum MediaInputPreset: String, CaseIterable {
    case automatic, text, image, imageVideo, imageFile, all
    var title: String {
        switch self {
        case .automatic: L10n.text("自动识别")
        case .text: L10n.text("纯文本")
        case .image: L10n.text("图片")
        case .imageVideo: L10n.text("图片与视频")
        case .imageFile: L10n.text("图片与文件")
        case .all: L10n.text("图片、视频与文件")
        }
    }
    var types: [String]? {
        switch self {
        case .automatic: nil
        case .text: ["text"]
        case .image: ["text", "image"]
        case .imageVideo: ["text", "image", "video"]
        case .imageFile: ["text", "image", "file"]
        case .all: ["text", "image", "video", "file"]
        }
    }
    static func matching(_ types: [String]?) -> Self {
        guard let types else { return .automatic }
        let caps = MediaCapabilities.resolve(model: "", types: types)
        if caps.videos && caps.files { return .all }
        if caps.videos { return .imageVideo }
        if caps.files { return .imageFile }
        return caps.images ? .image : .text
    }
}

struct ChatAttachment: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let kind: AttachmentKind
    let mimeType: String
    let name: String
    let byteCount: Int
}

struct WireAttachment: Equatable, Sendable {
    let kind: AttachmentKind
    let mimeType: String
    let name: String
    let data: Data
    var localID: UUID? = nil
    var deepSeekFileID: String? = nil
    var dataURL: String { "data:" + mimeType + ";base64," + data.base64EncodedString() }
    var isTextDocument: Bool { kind == .file && (mimeType.hasPrefix("text/") || mimeType == "application/json") }
}

enum MediaInputPolicy {
    static let maximumCount = 6
    static let maximumBytes = 10 * 1024 * 1024
    static let allowedFiles = ["application/pdf", "text/plain", "text/markdown", "text/csv", "application/json"]

    static func validate(_ attachments: [ChatAttachment], capabilities: MediaCapabilities, limitCount: Bool = true) throws {
        guard !limitCount || attachments.count <= maximumCount else { throw ChatError.invalidResponse(L10n.text("每次最多添加 6 个附件。")) }
        guard attachments.count <= 20 else { throw ChatError.invalidResponse(L10n.text("当前对话中的附件过多，请新建对话后继续上传。")) }
        var bytes = 0
        for attachment in attachments {
            if DeepSeekDocumentPolicy.officeTypes.values.contains(attachment.mimeType), !capabilities.documentParsing {
                throw ChatError.invalidResponse(L10n.text("当前模型不支持这类附件。请移除附件、选择兼容模型，或新建对话。"))
            }
            let textDocument = attachment.kind == .file && (attachment.mimeType.hasPrefix("text/") || attachment.mimeType == "application/json")
            guard capabilities.accepts(attachment.kind) || (textDocument && capabilities.canUpload) else { throw ChatError.invalidResponse(L10n.text("当前模型不支持这类附件。请移除附件、选择兼容模型，或新建对话。")) }
            guard attachment.byteCount > 0, attachment.byteCount <= maximumBytes else { throw ChatError.invalidResponse(L10n.text("单个附件最大 10 MB。")) }
            bytes += attachment.byteCount
        }
        guard bytes <= maximumBytes else { throw ChatError.invalidResponse(L10n.text("此次对话需发送的附件总量超过 10 MB，请减少附件或新建对话。")) }
    }
}

struct ModelCatalogDescriptor: Decodable, Sendable {
    let id: String
    let input_modalities: [String]?
    let input_types: [String]?
    let architecture: Architecture?
    let vision: Bool?
    struct Architecture: Decodable, Sendable { let input_modalities: [String]? }
    var declaredTypes: [String]? { input_types ?? input_modalities ?? architecture?.input_modalities ?? vision.map { $0 ? ["text", "image"] : ["text"] } }
    enum Keys: String, CodingKey { case id, input_modalities, input_types, architecture, vision }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        input_modalities = try? c.decode([String].self, forKey: .input_modalities)
        input_types = try? c.decode([String].self, forKey: .input_types)
        architecture = try? c.decode(Architecture.self, forKey: .architecture)
        vision = try? c.decode(Bool.self, forKey: .vision)
    }
}

struct DraftInputContext: Equatable, Sendable {
    let owner: String
    let identity: Int
    let draftEpoch: UUID
    let modelID: String?
}

struct VoiceInputContext: Equatable, Sendable {
    let id: UUID
    let draft: String
    let input: DraftInputContext
}
