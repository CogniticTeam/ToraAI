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

struct MessageMenuAction: Identifiable {
    let title: String
    let symbol: String
    let enabled: Bool
    var role: ButtonRole? = nil
    let action: () -> Void
    var id: String { title }
}

/// Uses the system's contextual presentation to focus the Covey message bubble.
struct MessageLongPressMenu: ViewModifier {
    var isEnabled = true
    var timestamp: Date? = nil
    var actions: () -> [MessageMenuAction]

    func body(content: Content) -> some View {
        content.contextMenu {
            if isEnabled {
                if let timestamp {
                    Section(timestamp.formatted(.dateTime.weekday(.abbreviated).hour().minute().locale(L10n.locale))) {
                        menuActions
                    }
                } else {
                    menuActions
                }
            }
        }
        .menuOrder(.fixed)
    }

    private var menuActions: some View {
        ForEach(actions()) { item in
            Button(item.title, systemImage: item.symbol, role: item.role, action: item.action)
                .disabled(!item.enabled)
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
