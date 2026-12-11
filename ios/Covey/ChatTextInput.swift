import SwiftUI
import UIKit

/// Owns the native editor so Return and IME composition have explicit behavior.
struct ChatTextFocus {
    var id = UUID()
    let focused: Bool
}

struct ChatTextInput: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focus: ChatTextFocus
    @Environment(\.isEnabled) private var inheritedEnabled
    var isEnabled: Bool
    var writingTools: Bool
    var maximumLines: Int
    var send: () -> Void
    var isRecording = false
    var allowsVoiceHold = true
    var voiceRegions: ComposerVoiceRegions? = nil
    var focusChanged: (Bool) -> Void = { _ in }
    private var canEdit: Bool { isEnabled && inheritedEnabled }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        voiceRegions?.editor = view
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .send
        view.enablesReturnKeyAutomatically = true
        view.delegate = context.coordinator
        let focusTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.activateEditor(_:)))
        focusTap.cancelsTouchesInView = false
        focusTap.delaysTouchesBegan = false
        focusTap.delaysTouchesEnded = false
        focusTap.delegate = context.coordinator
        view.addGestureRecognizer(focusTap)
        view.accessibilityLabel = L10n.text("消息")
        view.accessibilityIdentifier = "chat-message-field"
        view.accessibilityHint = allowsVoiceHold ? L10n.text("按回车键发送，长按语音输入，松手发送，上滑取消") : L10n.text("按回车键发送")
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.installPlaceholder(in: view)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        if let voiceRegions, voiceRegions.editor !== view { voiceRegions.editor = view }
        view.accessibilityLabel = L10n.text("消息")
        view.accessibilityHint = allowsVoiceHold ? L10n.text("按回车键发送，长按语音输入，松手发送，上滑取消") : L10n.text("按回车键发送")
        let direction: UISemanticContentAttribute = L10n.isRTL ? .forceRightToLeft : .forceLeftToRight
        if view.semanticContentAttribute != direction { view.semanticContentAttribute = direction }
        if view.textAlignment != .natural { view.textAlignment = .natural }
        let focusChanged = context.coordinator.lastFocusID != focus.id
        context.coordinator.lastFocusID = focus.id
        context.coordinator.parent = self
        if view.markedTextRange == nil, view.text != text {
            view.text = text
            view.invalidateIntrinsicContentSize()
        }
        if view.isEditable != canEdit { view.isEditable = canEdit }
        if view.isSelectable != canEdit { view.isSelectable = canEdit }
        if view.isAccessibilityElement != canEdit { view.isAccessibilityElement = canEdit }
        let behavior: UIWritingToolsBehavior = writingTools ? .complete : .none
        if view.writingToolsBehavior != behavior { view.writingToolsBehavior = behavior }
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: view.traitCollection)
        if view.font != font { view.font = font; view.invalidateIntrinsicContentSize() }
        context.coordinator.updatePlaceholder(in: view)
        if focusChanged && focus.focused && canEdit && !view.isFirstResponder {
            let request = focus.id
            DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
                guard let view, let coordinator, view.window != nil, coordinator.parent.focus.id == request, coordinator.parent.focus.focused, coordinator.parent.canEdit else { return }
                view.becomeFirstResponder()
            }
        } else if ((!focus.focused && focusChanged) || !canEdit) && view.isFirstResponder { view.resignFirstResponder() }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let line = uiView.font?.lineHeight ?? 21
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(max(line, height), line * CGFloat(maximumLines)))
    }
    static func dismantleUIView(_ view: UITextView, coordinator: Coordinator) {
        view.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: ChatTextInput
        var lastFocusID: UUID?
        private let placeholderLabel = UILabel()

        init(parent: ChatTextInput) { self.parent = parent }

        func installPlaceholder(in view: UITextView) {
            placeholderLabel.textColor = UIColor(CoveyColor.inputHint)
            placeholderLabel.lineBreakMode = .byTruncatingTail
            placeholderLabel.isUserInteractionEnabled = false
            placeholderLabel.isAccessibilityElement = false
            placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(placeholderLabel)
            // The hint shares the native editor's viewport throughout the keyboard animation.
            let viewport = view.frameLayoutGuide
            NSLayoutConstraint.activate([
                placeholderLabel.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
                placeholderLabel.trailingAnchor.constraint(equalTo: viewport.trailingAnchor),
                placeholderLabel.topAnchor.constraint(equalTo: viewport.topAnchor),
                placeholderLabel.bottomAnchor.constraint(lessThanOrEqualTo: viewport.bottomAnchor)
            ])
            updatePlaceholder(in: view)
        }

        func updatePlaceholder(in view: UITextView) {
            if placeholderLabel.text != parent.placeholder { placeholderLabel.text = parent.placeholder }
            if placeholderLabel.font != view.font { placeholderLabel.font = view.font }
            placeholderLabel.textAlignment = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
            placeholderLabel.isHidden = !(view.text ?? "").isEmpty
        }

        @objc func activateEditor(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? UITextView, view.isEditable, parent.canEdit, !parent.isRecording else { return }
            view.becomeFirstResponder()
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            parent.canEdit && !parent.isRecording
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        func textViewShouldBeginEditing(_ textView: UITextView) -> Bool { !parent.isRecording && parent.canEdit }
        func textViewDidBeginEditing(_ textView: UITextView) { reportFocus(true, view: textView) }
        func textViewDidEndEditing(_ textView: UITextView) { reportFocus(false, view: textView) }
        private func reportFocus(_ focused: Bool, view: UITextView) {
            // Programmatic dismissal can call the delegate during a SwiftUI update.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let view, view.isFirstResponder == focused else { return }
                self?.parent.focusChanged(focused)
            }
        }
        func textViewDidChange(_ view: UITextView) {
            updatePlaceholder(in: view)
            parent.text = view.text
            view.invalidateIntrinsicContentSize()
        }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard !parent.isRecording else { return false }
            if text == "\n", view.markedTextRange == nil { parent.send(); return false }
            return true
        }
    }
}
