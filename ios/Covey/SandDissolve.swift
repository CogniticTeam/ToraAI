import SwiftUI

/// Removal effect for a deleted message, after Covey for desktop's sand delete: a wind sweeps the
/// bubble from its leading edge, the swept part drifts up and away while it blurs and fades, and
/// the rows below close the gap as the list animates.
struct SandDissolve: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(SandDissolveEffect(progress: phase.isIdentity ? 0 : 1))
    }
}

private struct SandDissolveEffect: ViewModifier, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            // The swept area leads; a soft 25% band keeps the edge grainy instead of a hard cut.
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: max(0, progress * 1.25 - 0.25)),
                    .init(color: .black, location: min(1, progress * 1.25)),
                    .init(color: .black, location: 1),
                ], startPoint: .leading, endPoint: .trailing)
            }
            .blur(radius: progress * 6)
            .offset(x: progress * 18, y: -progress * 10)
            .opacity(1 - progress * progress)
    }
}
