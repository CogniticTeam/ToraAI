import Foundation

@MainActor
protocol VoiceHapticHardware: AnyObject {
    var invalidated: (() -> Void)? { get set }
    func prepare(completion: @escaping @MainActor (Bool) -> Void)
    func play() throws
    func suspend()
}

/// Readiness and invalidation are independent of UIKit and can be verified without
/// a Taptic Engine. A pulse is never queued behind engine startup or replayed later.
@MainActor
final class VoiceHapticController {
    enum State: Equatable { case idle, preparing, ready }
    private(set) var state = State.idle
    private var wanted = false
    private var generation = UUID()
    private let hardware: any VoiceHapticHardware

    init(hardware: any VoiceHapticHardware) {
        self.hardware = hardware
        hardware.invalidated = { [weak self] in
            guard let self else { return }
            self.generation = UUID(); self.state = .idle
            if self.wanted { self.prepare() }
        }
    }

    func prepare() {
        wanted = true
        guard state == .idle else { return }
        state = .preparing
        let request = UUID(); generation = request
        hardware.prepare { [weak self] success in
            guard let self, self.wanted, self.generation == request else { return }
            self.state = success ? .ready : .idle
        }
    }

    /// False requests an immediate system fallback, never a delayed second pulse.
    func pulse() -> Bool {
        guard wanted, state == .ready else { return false }
        do { try hardware.play(); return true }
        catch {
            generation = UUID(); state = .idle
            return false
        }
    }

    func suspend() {
        wanted = false; generation = UUID(); state = .idle
        hardware.suspend()
    }
}
