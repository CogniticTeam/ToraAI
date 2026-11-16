import SwiftUI
import UIKit
import WebKit

extension Notification.Name {
    static let toraDismissInlineSelection = Notification.Name("tora.dismissInlineMessageSelection")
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
            NotificationCenter.default.post(name: .toraDismissInlineSelection, object: window)
            if ended { ToraHaptics.tap() }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = observedWindow, touch.window === window,
                  Self.editingResponder(in: window) != nil else { return false }
            var target = touch.view
            while let view = target {
                // Keep focus changes, cursor positioning, text selection, controls and embedded verification native.
                if view is UIControl || view is UITextView || view is WKWebView || view is UIPickerView { return false }
                target = view.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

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
