import SwiftUI
import UIKit
import WebKit

extension Notification.Name {
    static let coveyDismissInlineSelection = Notification.Name("tora.dismissInlineMessageSelection")
}

/// Marks SwiftUI controls that manage focus themselves, including a composer
/// that changes layout when its editor loses focus.
struct KeyboardDismissExclusion: UIViewRepresentable {
    final class Marker: UIView {}

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        return marker
    }

    func updateUIView(_ uiView: Marker, context: Context) {}
}

/// One non-canceling listener per App window also covers sheets, forms and padding around inputs.
@MainActor
struct KeyboardDismissRegion: UIViewRepresentable {
    func makeUIView(context: Context) -> ListenerView { ListenerView() }
    func updateUIView(_ uiView: ListenerView, context: Context) { uiView.attachToWindow() }
    static func dismantleUIView(_ uiView: ListenerView, coordinator: ()) { uiView.detach() }

    final class ListenerView: UIView, UIGestureRecognizerDelegate {
        private weak var observedWindow: UIWindow?
        private lazy var tap: UITapGestureRecognizer = {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachToWindow()
        }

        func attachToWindow() {
            guard observedWindow !== window else { return }
            detach()
            observedWindow = window
            window?.addGestureRecognizer(tap)
        }

        func detach() {
            observedWindow?.removeGestureRecognizer(tap)
            observedWindow = nil
        }

        @objc private func dismissKeyboard() {
            guard let window = observedWindow, Self.editingResponder(in: window) != nil else { return }
            let ended = window.endEditing(true)
            // Read-only UITextView selection does not deliver didEndEditing on
            // every OS version. Close the inline renderer explicitly as well.
            NotificationCenter.default.post(name: .coveyDismissInlineSelection, object: window)
            if ended { CoveyHaptics.tap() }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = observedWindow, touch.window === window,
                  Self.editingResponder(in: window) != nil else { return false }
            if Self.isExcluded(touch, in: window) { return false }
            var target = touch.view
            while let view = target {
                // Let alerts and controls commit their actions before changing the keyboard layout.
                if view.next is UIAlertController { return false }
                if view is UIControl || view is UITextView || view is WKWebView || view is UIPickerView { return false }
                target = view.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        private static func isExcluded(_ touch: UITouch, in view: UIView) -> Bool {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if view is KeyboardDismissExclusion.Marker {
                return view.bounds.contains(touch.location(in: view))
            }
            return view.subviews.contains { isExcluded(touch, in: $0) }
        }

        private static func editingResponder(in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == "user-message-selectable-text" { return view }
            if view.isFirstResponder, view is UITextField || view is UITextView { return view }
            for child in view.subviews {
                if let responder = editingResponder(in: child) { return responder }
            }
            return nil
        }
    }
}
