import SwiftUI
import UIKit

/// One text container for the entire message, in the original chat row. Selection can
/// cross paragraphs, lists and code; it never opens a sheet or the software keyboard.
struct InlineMessageTextSelection: UIViewRepresentable {
    let text: NSAttributedString
    @Binding var isSelecting: Bool

    func makeCoordinator() -> Coordinator { Coordinator(isSelecting: $isSelecting) }

    func makeUIView(context: Context) -> UITextView {
        let view = MessageSelectionTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.tintColor = .systemBlue
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.attributedText = text
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "user-message-selectable-text"
        // Let SwiftUI finish placing the row before native selection handles appear.
        DispatchQueue.main.async { [weak view] in
            guard let view, view.window != nil else { return }
            view.becomeFirstResponder()
            view.select(nil)
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.isSelecting = $isSelecting
        // The snapshot is stable while selected, including during streamed updates.
        if !view.attributedText.isEqual(to: text) { view.attributedText = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return CGSize(width: width, height: ceil(uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var isSelecting: Binding<Bool>
        init(isSelecting: Binding<Bool>) { self.isSelecting = isSelecting }

        func textViewDidEndEditing(_ textView: UITextView) {
            DispatchQueue.main.async { [weak self] in self?.isSelecting.wrappedValue = false }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            // Standard responder-chain commands keep native selection behavior;
            // no custom copy handler or Share service is injected.
            UIMenu(children: [
                UICommand(title: L10n.text("复制"), action: #selector(UIResponderStandardEditActions.copy(_:))),
                UICommand(title: L10n.text("全选"), action: #selector(UIResponderStandardEditActions.selectAll(_:)))
            ])
        }
    }
}

/// The native vertical menu is anchored by a UIKit view owned by SwiftUI. The
/// text is not a context-menu preview and is never lifted or highlighted.
struct MessageLongPressMenu: ViewModifier {
    var isEnabled = true
    var actions: () -> [UIMenuElement]
    @State private var request: MessageMenuRequest?

    func body(content: Content) -> some View {
        content
            .background(MessageMenuPresenter(request: request, actions: actions))
            .gesture(MessageMenuPressGesture(isEnabled: isEnabled) { point in
                ToraHaptics.tap()
                request = MessageMenuRequest(point: point)
            })
    }
}

private struct MessageMenuRequest {
    let id = UUID()
    let point: CGPoint // Window coordinates, independent of sidebar positioning.
}

private struct MessageMenuPressGesture: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var present: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.4
        recognizer.allowableMovement = 10
        recognizer.isEnabled = isEnabled
        return recognizer
    }
    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }
    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        guard recognizer.state == .began, let view = recognizer.view, let window = view.window else { return }
        present(view.convert(recognizer.location(in: view), to: window))
    }
}

private struct MessageMenuPresenter: UIViewRepresentable {
    let request: MessageMenuRequest?
    var actions: () -> [UIMenuElement]
    func makeUIView(context: Context) -> PresenterView { PresenterView() }
    func updateUIView(_ view: PresenterView, context: Context) {
        guard let request, request.id != view.requestID else { return }
        view.requestID = request.id
        let menu = UIMenu(children: actions())
        DispatchQueue.main.async { [weak view] in view?.present(menu, at: request.point) }
    }

    final class PresenterView: UIView {
        var requestID: UUID?
        private var anchor: UIButton?

        // This background only hosts the menu; all chat touches pass through it.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        func present(_ menu: UIMenu, at point: CGPoint) {
            guard let window else { return }
            anchor?.removeFromSuperview()
            let location = convert(point, from: window)
            let button = UIButton(type: .custom)
            button.frame = CGRect(x: location.x - 0.5, y: location.y - 0.5, width: 1, height: 1)
            button.backgroundColor = .clear
            button.isAccessibilityElement = false
            button.menu = menu
            button.showsMenuAsPrimaryAction = true
            button.preferredMenuElementOrder = .fixed
            addSubview(button)
            anchor = button
            button.performPrimaryAction()
        }
    }
}

/// UIKit normally omits Select All for some read-only text views. Keep that
/// standard command available so an entire multi-paragraph reply can be copied.
private final class MessageSelectionTextView: UITextView {
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.selectAll(_:)) { return !text.isEmpty }
        return super.canPerformAction(action, withSender: sender)
    }
}
