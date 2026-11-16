import Foundation

/// Critically damped motion: continuous position and velocity even when the
/// destination moves as streamed text or keyboard geometry changes.
struct MessageScrollMotion {
    private(set) var position: Double
    private(set) var velocity: Double = 0
    let frequency: Double

    init(position: Double, distance: Double) {
        self.position = position
        let duration = min(0.6, max(0.32, abs(distance).squareRoot() / 150))
        frequency = 8 / duration
    }

    mutating func advance(target: Double, elapsed: Double) -> Double {
        let dt = min(1.0 / 15, max(0, elapsed))
        let displacement = position - target
        let change = (velocity + frequency * displacement) * dt
        let decay = exp(-frequency * dt)
        position = target + (displacement + change) * decay
        velocity = (velocity - frequency * change) * decay
        return position
    }

    func settled(at target: Double) -> Bool { abs(position - target) < 0.25 && abs(velocity) < 2 }
}
