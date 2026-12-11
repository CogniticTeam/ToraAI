import Foundation

struct ChatToolCall: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let arguments: String
    func chatValue() -> JSONValue {
        .object(["id": .string(id), "type": .string("function"), "function": .object(["name": .string(name), "arguments": .string(arguments)])])
    }
}
