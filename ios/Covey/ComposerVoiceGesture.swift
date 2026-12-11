import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import QuartzCore
import OSLog

@MainActor
final class ComposerVoiceRegions: ObservableObject {
    weak var surface: UIView?
    weak var editor: UITextView?
    private let controls = NSHashTable<UIView>.weakObjects()
    func add(_ view: UIView) { controls.add(view) }
    func allows(_ touch: UITouch) -> Bool {
        guard let surface, surface.window != nil, surface.bounds.contains(touch.location(in: surface)) else { return false }
        return !controls.allObjects.contains { view in
            view.window != nil && !view.bounds.isEmpty && view.bounds.contains(touch.location(in: view))
        }
    }
}

/// One native recognizer handles the editor and surrounding glass. Its common-mode
/// timer dispatches the hold directly, before UITextInteraction's deferred target
/// delivery; UIKit still owns cancellation, scrolling and the touch sequence.
@MainActor
struct ComposerVoiceGesture: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var capturing: Bool
    var regions: ComposerVoiceRegions
    var began: () -> Void
    var moved: (Double) -> Void
    var ended: () -> Void
    var cancelled: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(self) }
    func makeUIGestureRecognizer(context: Context) -> ComposerVoiceHoldRecognizer {
        let hold = ComposerVoiceHoldRecognizer()
        let coordinator = context.coordinator
        hold.delegate = coordinator
        hold.shouldStart = { [weak coordinator] in coordinator?.canStart == true }
        hold.began = { [weak coordinator] in
            guard let coordinator else { return }
            #if DEBUG
            if CommandLine.arguments.contains("--voice-hold-metrics"), let start = coordinator.receivedTimestamp {
                Logger(subsystem: "com.cogniticteam.tora", category: "VoiceHold").notice("voice_timer_began recognition_ms=\((CACurrentMediaTime() - start) * 1000, privacy: .public) requested_ms=\(CoveyVoiceInteraction.holdDuration * 1000, privacy: .public)")
            }
            #endif
            coordinator.configuration.began()
        }
        hold.moved = { [weak coordinator] in coordinator?.configuration.moved($0) }
        hold.ended = { [weak coordinator] in coordinator?.configuration.ended() }
        hold.cancelled = { [weak coordinator] in coordinator?.configuration.cancelled() }
        return hold
    }
    func updateUIGestureRecognizer(_ hold: ComposerVoiceHoldRecognizer, context: Context) {
        context.coordinator.configuration = self
        hold.isEnabled = enabled || hold.isHolding
    }
    // Callbacks run from the owned touch sequence, not UIKit's deferred targets.
    func handleUIGestureRecognizerAction(_ hold: ComposerVoiceHoldRecognizer, context: Context) {}
    static func dismantleUIGestureRecognizer(_ hold: ComposerVoiceHoldRecognizer, coordinator: Coordinator) { hold.cancelHold() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var configuration: ComposerVoiceGesture
        private var eligibleTouch = false
        var receivedTimestamp: TimeInterval?
        var canStart: Bool { configuration.enabled && !configuration.capturing && configuration.regions.editor?.markedTextRange == nil }
        init(_ configuration: ComposerVoiceGesture) { self.configuration = configuration }
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (recognizer as? ComposerVoiceHoldRecognizer)?.isHolding == true || canStart
        }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            eligibleTouch = false
            receivedTimestamp = CACurrentMediaTime()
            guard configuration.regions.allows(touch) else { return false }
            var candidate = touch.view
            while let view = candidate {
                if let editor = view as? UITextView, editor !== configuration.regions.editor { return false }
                if view is VoiceHoldControl || view is UITextField || view is UISlider || view is UISwitch { return false }
                candidate = view.superview
            }
            eligibleTouch = canStart
            if eligibleTouch { CoveyHaptics.prepareVoice() }
            return eligibleTouch
        }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { eligibleTouch }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
    }
}

@MainActor
final class ComposerVoiceHoldRecognizer: UIGestureRecognizer {
    var shouldStart: () -> Bool = { false }
    var began: () -> Void = {}
    var moved: (Double) -> Void = { _ in }
    var ended: () -> Void = {}
    var cancelled: () -> Void = {}
    private(set) var isHolding = false
    private var deliveredBegin = false
    private var timer: Timer?
    private var origin: CGPoint?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, numberOfTouches <= 1, origin == nil, shouldStart(), let touch = touches.first else {
            cancelHold(); return
        }
        origin = touch.location(in: view?.window)
        let timer = Timer(timeInterval: CoveyVoiceInteraction.holdDuration, target: self,
                          selector: #selector(activateHold), userInfo: nil, repeats: false)
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    @objc private func activateHold() {
        timer?.invalidate(); timer = nil
        guard origin != nil, shouldStart(), state == .possible else { cancelHold(); return }
        isHolding = true
        state = .began
        guard isHolding, state != .failed, state != .cancelled else { return }
        deliveredBegin = true
        began()
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let origin, let touch = touches.first else { return }
        let point = touch.location(in: view?.window)
        if isHolding {
            moved(Double(point.y - origin.y))
            if state == .began || state == .changed { state = .changed }
        } else if hypot(point.x - origin.x, point.y - origin.y) > 18 { cancelHold() }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        timer?.invalidate(); timer = nil
        if isHolding, deliveredBegin {
            if let origin, let touch = touches.first { moved(Double(touch.location(in: view?.window).y - origin.y)) }
            isHolding = false; deliveredBegin = false; origin = nil
            state = .ended
            ended()
        } else { cancelHold() }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { cancelHold() }
    func cancelHold() {
        timer?.invalidate(); timer = nil
        let notify = isHolding && deliveredBegin
        isHolding = false; deliveredBegin = false; origin = nil
        if state == .possible { state = .failed }
        else if state == .began || state == .changed { state = .cancelled }
        if notify { cancelled() }
    }
    override func reset() {
        let notify = isHolding && deliveredBegin
        timer?.invalidate(); timer = nil; origin = nil
        isHolding = false; deliveredBegin = false
        if notify { cancelled() }
        super.reset()
    }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
        // Quick drags can scroll before a hold begins. Text tap/loupe gestures
        // cannot defer the timer until the finger lifts.
        !isHolding && other is UIPanGestureRecognizer
    }
}

private struct ComposerVoiceControlMarker: UIViewRepresentable {
    let regions: ComposerVoiceRegions
    var isSurface = false
    func makeUIView(context: Context) -> Marker {
        let view = Marker(); view.regions = regions
        view.isUserInteractionEnabled = false; view.isAccessibilityElement = false
        if isSurface { regions.surface = view } else { regions.add(view) }
        return view
    }
    func updateUIView(_ view: Marker, context: Context) {
        guard view.regions !== regions else { return }
        view.regions = regions
        if isSurface { regions.surface = view } else { regions.add(view) }
    }
    final class Marker: UIView { weak var regions: ComposerVoiceRegions? }
}

extension View {
    func composerVoiceSurface(_ regions: ComposerVoiceRegions) -> some View {
        background(ComposerVoiceControlMarker(regions: regions, isSurface: true))
    }
    func composerVoiceControl(_ regions: ComposerVoiceRegions) -> some View {
        background(ComposerVoiceControlMarker(regions: regions))
    }
}
