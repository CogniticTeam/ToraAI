import Foundation

enum SpeechVoice: String, CaseIterable, Codable, Identifiable, Sendable {
    case stella
    case tide

    var id: String { rawValue }
    var title: String {
        switch self {
        case .stella: return L10n.text("海星")
        case .tide: return L10n.text("暗潮")
        }
    }
    var displayName: String { title + " · " + subtitle }
    var subtitle: String {
        switch self {
        case .stella: return L10n.text("女声")
        case .tide: return L10n.text("男声")
        }
    }
}
