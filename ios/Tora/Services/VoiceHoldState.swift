import Foundation

enum VoiceHoldState: Equatable {
    case idle, holding, cancelling, finishing
    enum Release: Equatable { case ignore, cancel, submit }
    var isCapturing: Bool { self == .holding || self == .cancelling }

    mutating func begin() { if self == .idle { self = .holding } }
    mutating func drag(vertical: Double) {
        guard isCapturing else { return }
        self = vertical <= -64 ? .cancelling : .holding
    }
    mutating func release() -> Release {
        switch self {
        case .holding: self = .finishing; return .submit
        case .cancelling: self = .idle; return .cancel
        case .idle, .finishing: return .ignore
        }
    }
}
