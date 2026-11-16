import Foundation

struct ChatToolCall: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let arguments: String
    func chatValue() -> JSONValue {
        .object(["id": .string(id), "type": .string("function"), "function": .object(["name": .string(name), "arguments": .string(arguments)])])
    }
}

struct ImageToolArguments: Codable, Equatable, Sendable {
    let prompt: String
    let use_reference_image: Bool
}

enum ImageGenerationTool {
    static let name = "generate_image"
    static let description = "Generate or edit exactly one image using the app-selected Seedream model and display it in this conversation. Call only when the user wants an actual image, not for capability, pricing, or prompt-writing questions. Supply a complete, self-contained image prompt, including relevant conversation details. Set use_reference_image=true to edit or build on a supplied or earlier image; false for a fresh image. At most one image call per user turn."
    static var parameters: JSONValue {
        .object(["type": .string("object"), "properties": .object([
            "prompt": .object(["type": .string("string"), "description": .string("Complete image description, desired edits, and any exact text to include."), "minLength": .integer(1), "maxLength": .integer(6000)]),
            "use_reference_image": .object(["type": .string("boolean"), "description": .string("Use the latest available reference image for an edit.")])
        ]), "required": .array([.string("prompt"), .string("use_reference_image")]), "additionalProperties": .bool(false)])
    }
    static var chatDefinition: JSONValue { .object(["type": .string("function"), "function": .object(["name": .string(name), "description": .string(description), "parameters": parameters])]) }
    static var responsesDefinition: JSONValue { .object(["type": .string("function"), "name": .string(name), "description": .string(description), "parameters": parameters, "strict": .bool(true)]) }

    static func arguments(for call: ChatToolCall) throws -> ImageToolArguments {
        guard call.name == name, !call.id.isEmpty, call.id.utf8.count <= 256, call.arguments.utf8.count <= 32000,
              let data = call.arguments.data(using: .utf8), let value = try? JSONDecoder().decode(ImageToolArguments.self, from: data) else { throw ChatError.invalidResponse(L10n.text("模型返回了无法解析的流式数据，已保留此前内容。")) }
        let prompt = value.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.count <= 6000 else { throw ChatError.invalidResponse(L10n.text("模型返回了无法解析的流式数据，已保留此前内容。")) }
        return ImageToolArguments(prompt: prompt, use_reference_image: value.use_reference_image)
    }
}

struct ImageToolAccumulator {
    private var id = "", name = "", arguments = ""
    private(set) var hasCalls = false
    mutating func append(index: Int?, id: String?, name: String?, arguments: String?) throws {
        guard index == nil || index == 0 else { throw ChatError.invalidResponse(L10n.text("此聊天接口返回了未启用的工具调用。请检查模型配置。")) }
        if let id, !self.id.isEmpty, self.id != id { throw ChatError.invalidResponse(L10n.text("此聊天接口返回了未启用的工具调用。请检查模型配置。")) }
        hasCalls = true
        if let id { self.id = id }
        if let name { self.name += name }
        if let arguments { self.arguments += arguments }
        guard self.id.utf8.count <= 256, self.name.utf8.count <= 128, self.arguments.utf8.count <= 32000 else { throw ChatError.invalidResponse(L10n.text("模型返回了无法解析的流式数据，已保留此前内容。")) }
    }
    func finish() throws -> ChatToolCall? {
        guard hasCalls else { return nil }
        let call = ChatToolCall(id: id, name: name, arguments: arguments)
        _ = try ImageGenerationTool.arguments(for: call)
        return call
    }
}
