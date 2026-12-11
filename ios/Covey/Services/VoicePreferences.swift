import Foundation

enum SpeechInputProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepSeek, onDevice
    var id: String { rawValue }
    var title: String { self == .deepSeek ? "DeepSeek" : L10n.text("本地识别") }
}
enum SpeechOutputProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepSeek, system
    var id: String { rawValue }
    var title: String { self == .deepSeek ? "DeepSeek" : L10n.text("系统朗读") }
}
