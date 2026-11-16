import SwiftUI
import UIKit

/// Observes touches on the canvas without laying an invisible view over buttons or text.
@MainActor
struct SidebarPanGesture: UIGestureRecognizerRepresentable {
    var layout: AppWindowLayout
    var isOpen: Bool
    var isEnabled: Bool
    var onChange: (Double) -> Void
    var onEnd: (Double, Double) -> Void
    var onCancel: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(configuration: self, converter: converter)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.isEnabled = isEnabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.configuration = self
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let x = Double(context.converter.localTranslation?.x ?? recognizer.translation(in: recognizer.view).x)
        switch recognizer.state {
        case .began, .changed:
            onChange(x)
        case .ended:
            let velocity = Double(context.converter.localVelocity?.x ?? recognizer.velocity(in: recognizer.view).x)
            // Limit projection to avoid a small diagonal flick flinging the whole panel.
            let projection = min(layout.historyWidth, max(-layout.historyWidth, velocity * 0.18))
            onEnd(x, x + projection)
        case .cancelled, .failed:
            onCancel()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var configuration: SidebarPanGesture
        let converter: CoordinateSpaceConverter

        init(configuration: SidebarPanGesture, converter: CoordinateSpaceConverter) {
            self.configuration = configuration
            self.converter = converter
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard configuration.isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let translation = converter.localTranslation ?? pan.translation(in: pan.view)
            let point = converter.localLocation
            let velocity = converter.localVelocity ?? pan.velocity(in: pan.view)
            return SidebarDragPolicy.canBegin(
                startX: Double(point.x - translation.x), startY: Double(point.y - translation.y),
                velocityX: Double(velocity.x), velocityY: Double(velocity.y),
                isOpen: configuration.isOpen, layout: configuration.layout
            )
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is VoiceHoldControl { return false }
                if current is UITextField || current is UISlider || current is UISwitch { return false }
                if let text = current as? UITextView, text.isEditable { return false }
                if let scroll = current as? UIScrollView,
                   scroll.contentSize.width > scroll.bounds.width + 1,
                   scroll.contentSize.height <= scroll.bounds.height + 1 { return false }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Only the direction-approved pan owns horizontal navigation. Vertical pans fail before beginning.
            false
        }
    }
}
