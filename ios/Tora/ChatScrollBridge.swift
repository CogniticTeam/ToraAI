import SwiftUI
import UIKit

@MainActor
final class ChatScrollController: NSObject, ObservableObject {
    @Published private(set) var interactionGeneration = 0
    @Published private(set) var isAnimatingMessageJump = false
    private var jumpLink: CADisplayLink?
    private var jumpTimestamp: CFTimeInterval = 0
    private var jumpMotion: MessageScrollMotion?
    private var queuedRestoration: UUID?
    private var sizeObservation: NSKeyValueObservation?
    private var offsetObservation: NSKeyValueObservation?
    private var restoringPosition = false
    private(set) var reflowLayout: ChatReflowLayout?
    private var finishingAfterLayout = false
    private var fullLayout = true
    private var measuredContentHeight: CGFloat = 0
    private var measuredContentWidth: CGFloat = 0
    private var finishingWidth: CGFloat?
    private var paragraphs: [ChatParagraphID: CGRect] = [:]
    private weak var geometryProbe: UIView?
    private var reflow: (id: UUID, anchor: ChatParagraphID?, viewportY: CGFloat, atBottom: Bool)?

    func updateParagraphs(_ rectangles: [ChatParagraphID: CGRect], probe: UIView, contentHeight: CGFloat, fullLayout: Bool) {
        paragraphs = rectangles
        geometryProbe = probe
        measuredContentHeight = contentHeight
        self.fullLayout = fullLayout
        restoreReadingPosition()
    }

    func beginWidthReflow() {
        finishingAfterLayout = false
        finishingWidth = nil
        guard reflow == nil, let scroll = scrollView else { return }
        stopMomentum()
        let top = scroll.contentOffset.y + scroll.adjustedContentInset.top
        let bottom = scroll.contentOffset.y + scroll.bounds.height - scroll.adjustedContentInset.bottom
        var anchor: ChatParagraphID?
        var closest = CGFloat.greatestFiniteMagnitude
        let origin = geometryOrigin(in: scroll)
        for (id, localFrame) in paragraphs {
            let frame = localFrame.offsetBy(dx: origin.x, dy: origin.y)
            guard frame.maxY > top, frame.minY < bottom else { continue }
            let distance = abs(frame.minY - top)
            if distance < closest { closest = distance; anchor = id }
        }
        let y = anchor.flatMap { paragraphs[$0] }.map { $0.minY + origin.y - scroll.contentOffset.y } ?? 0
        reflow = (UUID(), anchor, y, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.contentOffset.y - scroll.bounds.height < 72)
        let bufferedTop = top - 160, bufferedBottom = bottom + 160
        let visible = Set(paragraphs.compactMap { id, frame in
            frame.maxY + origin.y > bufferedTop && frame.minY + origin.y < bufferedBottom ? id : nil
        })
        reflowLayout = ChatReflowLayout(id: UUID(), frames: paragraphs, visible: visible, readingAnchor: anchor)
        sizeObservation = scroll.observe(\.contentSize, options: [.new]) { [weak self] _, _ in self?.restoreReadingPosition() }
        offsetObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in self?.restoreReadingPosition() }
    }

    func contentDidMeasureWidth(_ width: CGFloat) {
        measuredContentWidth = width
        #if DEBUG
        if CommandLine.arguments.contains("--sidebar-layout-metrics") {
            print("CHAT_TRANSCRIPT_WIDTH width=\(width) reflow_active=\(reflow != nil) awaiting_final_width=\(finishingWidth != nil)")
        }
        #endif
        guard let pending = reflow, queuedRestoration != pending.id else { return }
        queuedRestoration = pending.id
        DispatchQueue.main.async { [weak self] in
            guard let self, self.reflow?.id == pending.id else { return }
            self.queuedRestoration = nil
            self.restoreReadingPosition()
        }
    }

    func geometryProbeDidLayout() { restoreReadingPosition() }

    private func geometryOrigin(in scroll: UIScrollView) -> CGPoint {
        guard let probe = geometryProbe, probe.window != nil else { return .zero }
        return probe.convert(probe.bounds.origin, to: scroll)
    }

    private func restoreReadingPosition() {
        guard !restoringPosition, let pending = reflow, let scroll = scrollView else { return }
        restoringPosition = true
        defer {
            restoringPosition = false
            if finishingAfterLayout, fullLayout,
               finishingWidth.map({ abs(measuredContentWidth - $0) < 1 }) ?? true,
               abs(scroll.contentSize.height - measuredContentHeight) < 1 {
                cancelWidthReflow()
            }
        }
        let minY = -scroll.adjustedContentInset.top
        let maxY = max(minY, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        var y = scroll.contentOffset.y
        if let anchor = pending.anchor, let frame = paragraphs[anchor] {
            y = frame.minY + geometryOrigin(in: scroll).y - pending.viewportY
        } else if pending.atBottom { y = maxY }
        let target = min(maxY, max(minY, y))
        if abs(scroll.contentOffset.y - target) > 0.25 {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
        }
    }

    func finishWidthReflow(at width: CGFloat) {
        guard reflow != nil else { cancelWidthReflow(); return }
        // The sidebar has stopped, but the new text width may not have reached layout yet.
        finishingWidth = width
        finishingAfterLayout = true
        restoreReadingPosition()
    }
    func cancelWidthReflow() {
        reflow = nil; queuedRestoration = nil; reflowLayout = nil; finishingAfterLayout = false; finishingWidth = nil
        sizeObservation = nil; offsetObservation = nil
    }

    weak var scrollView: UIScrollView? {
        didSet {
            guard scrollView !== oldValue else { return }
            cancelMessageJump()
            cancelWidthReflow()
            oldValue?.panGestureRecognizer.removeTarget(self, action: #selector(userPanBegan))
            scrollView?.panGestureRecognizer.addTarget(self, action: #selector(userPanBegan))
        }
    }

    var maximumFrameRate: Int {
        min(120, max(1, scrollView?.window?.windowScene?.screen.maximumFramesPerSecond ?? 60))
    }

    var isUserInteracting: Bool {
        guard let scrollView else { return false }
        return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
    }

    @objc private func userPanBegan(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began { cancelMessageJump(); cancelWidthReflow(); interactionGeneration += 1 }
    }

    // Animate offsets directly instead of animating the long Markdown hierarchy.
    // The target is measured each frame, so streaming text and keyboard dismissal
    // do not leave a stale destination or interrupt the movement with a snap.
    @discardableResult
    func moveToLatestMessage(animated: Bool) -> Bool {
        guard let scroll = scrollView else { return false }
        if isAnimatingMessageJump { return true }
        let target = latestOffset(in: scroll)
        guard animated, abs(target - scroll.contentOffset.y) > 1 else {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            return true
        }
        cancelWidthReflow()
        jumpMotion = MessageScrollMotion(position: Double(scroll.contentOffset.y), distance: Double(target - scroll.contentOffset.y))
        jumpTimestamp = CACurrentMediaTime()
        isAnimatingMessageJump = true
        let targetProxy = MessageJumpFrameTarget(controller: self)
        let link = CADisplayLink(target: targetProxy, selector: #selector(MessageJumpFrameTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: Float(min(60, maximumFrameRate)), maximum: Float(maximumFrameRate), preferred: Float(maximumFrameRate))
        jumpLink = link
        link.add(to: .main, forMode: .common)
        return true
    }

    fileprivate func advanceMessageJump(_ link: CADisplayLink) {
        guard let scroll = scrollView, scroll.window != nil, !scroll.isTracking, !scroll.isDragging else { cancelMessageJump(); return }
        let target = latestOffset(in: scroll)
        let minY = -scroll.adjustedContentInset.top
        guard var motion = jumpMotion else { cancelMessageJump(); return }
        let now = CACurrentMediaTime()
        let y = max(minY, CGFloat(motion.advance(target: Double(target), elapsed: now - jumpTimestamp)))
        jumpTimestamp = now; jumpMotion = motion
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        if motion.settled(at: Double(target)) {
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            cancelMessageJump()
        }
    }

    func cancelMessageJump() {
        jumpLink?.invalidate(); jumpLink = nil
        jumpMotion = nil
        if isAnimatingMessageJump { isAnimatingMessageJump = false }
    }

    private func latestOffset(in scroll: UIScrollView) -> CGFloat {
        max(-scroll.adjustedContentInset.top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
    }

    func stopMomentum() {
        cancelMessageJump()
        guard let scrollView else { return }
        let pan = scrollView.panGestureRecognizer
        let wasEnabled = pan.isEnabled
        if scrollView.isTracking || scrollView.isDragging { pan.isEnabled = false }
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        if wasEnabled { pan.isEnabled = true }
    }
}

@MainActor
private final class MessageJumpFrameTarget: NSObject {
    weak var controller: ChatScrollController?
    init(controller: ChatScrollController) { self.controller = controller }
    @objc func tick(_ link: CADisplayLink) {
        guard let controller else { link.invalidate(); return }
        controller.advanceMessageJump(link)
    }
}

struct ChatScrollProbe: UIViewRepresentable {
    let controller: ChatScrollController

    func makeUIView(context: Context) -> ProbeView { ProbeView(controller: controller) }
    func updateUIView(_ view: ProbeView, context: Context) { view.resolveScrollView() }

    final class ProbeView: UIView {
        weak var controller: ChatScrollController?
        init(controller: ChatScrollController) {
            self.controller = controller
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() { super.didMoveToWindow(); resolveScrollView() }
        override func didMoveToSuperview() { super.didMoveToSuperview(); resolveScrollView() }
        func resolveScrollView() {
            var parent = superview
            while let candidate = parent {
                if let scroll = candidate as? UIScrollView { controller?.scrollView = scroll; return }
                parent = candidate.superview
            }
        }
    }
}

struct ChatReflowLayout: Equatable {
    let id: UUID
    let frames: [ChatParagraphID: CGRect]
    let visible: Set<ChatParagraphID>
    let readingAnchor: ChatParagraphID?
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    var hasDeferredParagraphs: Bool { visible.count < frames.count }
    func deferredHeight(for id: ChatParagraphID) -> CGFloat? {
        visible.contains(id) ? nil : frames[id]?.height
    }
}

struct ChatParagraphID: Hashable {
    let messageID: UUID
    let reasoning: Bool
    let index: Int
}

struct ChatParagraphAnchors: PreferenceKey {
    static let defaultValue: [ChatParagraphID: Anchor<CGRect>] = [:]
    static func reduce(value: inout [ChatParagraphID: Anchor<CGRect>], nextValue: () -> [ChatParagraphID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct ChatParagraphGeometryProbe: UIViewRepresentable {
    let controller: ChatScrollController
    let rectangles: [ChatParagraphID: CGRect]
    let contentHeight: CGFloat
    let fullLayout: Bool
    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView(); view.controller = controller
        view.isUserInteractionEnabled = false; view.isAccessibilityElement = false
        controller.updateParagraphs(rectangles, probe: view, contentHeight: contentHeight, fullLayout: fullLayout)
        return view
    }
    func updateUIView(_ view: ProbeView, context: Context) {
        view.controller = controller
        controller.updateParagraphs(rectangles, probe: view, contentHeight: contentHeight, fullLayout: fullLayout)
    }
    final class ProbeView: UIView {
        weak var controller: ChatScrollController?
        override func layoutSubviews() { super.layoutSubviews(); controller?.geometryProbeDidLayout() }
        override func didMoveToWindow() { super.didMoveToWindow(); controller?.geometryProbeDidLayout() }
    }
}
