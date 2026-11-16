import Foundation

enum ChatImageReference: Identifiable, Equatable, Sendable {
    case generated(UUID)
    case attachment(ChatAttachment)

    var id: String {
        switch self {
        case .generated(let id): "generated-" + id.uuidString
        case .attachment(let item): "attachment-" + item.id.uuidString
        }
    }
}
