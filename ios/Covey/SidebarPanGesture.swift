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

    static func acceptsTouch(_ touch: UITouch) -> Bool {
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
            SidebarPanGesture.acceptsTouch(touch)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Only the direction-approved pan owns horizontal navigation. Vertical pans fail before beginning.
            false
        }
    }
}

extension EnvironmentValues {
    @Entry var workspaceSidebarAvailable = false
}

extension View {
    func workspaceSidebar(enabled: Bool = true, sheet: AppSheet? = nil) -> some View {
        modifier(ModalWorkspaceSidebar(enabled: enabled, sheet: sheet))
    }
}

private struct ModalWorkspaceSidebar: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Environment(\.appWindowLayout) private var layout
    @Environment(\.workspaceSidebarAvailable) private var sidebarAvailable
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.dismiss) private var dismiss
    @State private var isOpen = false
    @State private var navigating = false
    let enabled: Bool
    let sheet: AppSheet?

    func body(content: Content) -> some View {
        ZStack {
            content
                .accessibilityHidden(isOpen)
                .allowsHitTesting(!isOpen)
            if isOpen, model.canUseAccount, sidebarAvailable {
                ZStack(alignment: .topLeading) {
                    Button { setOpen(false) } label: {
                        Color.black.opacity(0.33).ignoresSafeArea()
                    }
                    .buttonStyle(.plain)
                    .disabled(navigating)
                    .accessibilityLabel(L10n.text("关闭聊天历史"))
                    SessionsView(
                        onClose: { setOpen(false) },
                        onChatNavigation: returnToWorkspace,
                        onOpenPanel: { destination in
                            setOpen(false)
                            guard destination != sheet else { return }
                            if sheet == nil { dismiss() }
                            model.sheet = destination
                        },
                        onNavigationBusyChange: { navigating = $0 }
                    )
                    .environment(\.layoutDirection, layoutDirection)
                    .frame(width: CGFloat(layout.historyWidth))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("modal-sidebar")
                    .accessibilityAddTraits(.isModal)
                    .transition(.offset(x: -CGFloat(layout.historyWidth)).combined(with: .opacity))
                }
                .environment(\.layoutDirection, .leftToRight)
            }
        }
        .background {
            ModalSidebarDragRegion(layout: layout, isOpen: isOpen,
                enabled: enabled && sidebarAvailable && model.canUseAccount && !model.isStopping && !model.isSigningOut && !navigating,
                update: setOpen)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: model.owner) { _, _ in isOpen = false }
        .onChange(of: model.canUseAccount) { _, available in
            if !available { isOpen = false }
        }
    }

    private func setOpen(_ open: Bool) {
        guard isOpen != open else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) { isOpen = open }
        CoveyHaptics.selection()
    }

    private func returnToWorkspace() {
        setOpen(false)
        model.sheet = nil
        if sheet == nil { dismiss() }
    }
}


/// Follow the active presentation so an inner scrolling view does not own every pan.
private struct ModalSidebarDragRegion: UIViewRepresentable {
    let layout: AppWindowLayout
    let isOpen: Bool
    let enabled: Bool
    let update: (Bool) -> Void

    func makeUIView(context: Context) -> Listener {
        let view = Listener()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Listener, context: Context) {
        view.configuration = self
        view.attach()
    }

    static func dismantleUIView(_ view: Listener, coordinator: ()) { view.detach() }

    final class Listener: UIView, UIGestureRecognizerDelegate {
        var configuration: ModalSidebarDragRegion?
        private weak var observedWindow: UIWindow?
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(finish(_:)))
            recognizer.delegate = self
            recognizer.maximumNumberOfTouches = 1
            recognizer.cancelsTouchesInView = true
            return recognizer
        }()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        func attach() {
            if observedWindow !== window {
                detach()
                observedWindow = window
                window?.addGestureRecognizer(pan)
            }
            pan.isEnabled = configuration?.enabled == true
        }

        func detach() {
            observedWindow?.removeGestureRecognizer(pan)
            observedWindow = nil
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard configuration?.enabled == true, let window = observedWindow,
                  touch.window === window, let hit = touch.view,
                  var presenter = window.rootViewController else { return false }
            while let presented = presenter.presentedViewController { presenter = presented }
            guard let surface = presenter.viewIfLoaded, isDescendant(of: surface),
                  hit.isDescendant(of: surface) else { return false }
            return SidebarPanGesture.acceptsTouch(touch)
        }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let configuration, configuration.enabled, let window = observedWindow else { return false }
            let location = pan.location(in: window)
            let translation = pan.translation(in: window)
            let velocity = pan.velocity(in: window)
            return SidebarDragPolicy.canBegin(
                startX: Double(location.x - translation.x),
                startY: Double(location.y - translation.y),
                velocityX: Double(velocity.x), velocityY: Double(velocity.y),
                isOpen: configuration.isOpen, layout: configuration.layout
            )
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }

        @objc private func finish(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, let configuration, configuration.enabled, let window = observedWindow else { return }
            let width = configuration.layout.historyWidth
            let translation = Double(pan.translation(in: window).x)
            let velocity = Double(pan.velocity(in: window).x)
            let projected = translation + min(width, max(-width, velocity * 0.18))
            configuration.update(SidebarDragPolicy.shouldOpen(initiallyOpen: configuration.isOpen,
                translation: translation, predictedTranslation: projected, width: width))
        }
    }
}
