import SwiftUI
import UIKit
import QuartzCore

struct SidebarMotion<Content: View>: View {
    var progress: Double
    var isDragging: Bool
    var isTransitioning: Bool
    var reduceMotion: Bool
    var maximumFrameRate: Int
    var onSettled: () -> Void
    @ViewBuilder var content: (Double) -> Content
    @StateObject private var clock = SidebarDisplayClock()

    private var input: SidebarMotionInput {
        SidebarMotionInput(progress: progress, dragging: isDragging, active: isTransitioning,
                           reduceMotion: reduceMotion, maximumFrameRate: maximumFrameRate)
    }

    var body: some View {
        content(clock.progress)
            .transaction { transaction in
                if isTransitioning { transaction.animation = nil; transaction.disablesAnimations = true }
            }
            .onChange(of: input, initial: true) { _, input in
                if !input.active || input.reduceMotion {
                    clock.snap(to: input.progress)
                    if input.active && !input.dragging { onSettled() }
                } else if input.dragging {
                    clock.follow(input.progress, maximumFrameRate: input.maximumFrameRate)
                } else {
                    clock.animate(to: input.progress, maximumFrameRate: input.maximumFrameRate, completion: onSettled)
                }
            }
            .onDisappear { clock.stop() }
    }
}

private struct SidebarMotionInput: Equatable {
    let progress: Double
    let dragging: Bool
    let active: Bool
    let reduceMotion: Bool
    let maximumFrameRate: Int
}

/// One display-synchronized clock owns dragging, release and interrupted/reversed slides.
@MainActor
private final class SidebarDisplayClock: ObservableObject {
    @Published private(set) var progress = 0.0
    private var link: CADisplayLink?
    private var mode: Mode = .idle
    private var requestedRate = 60
    #if DEBUG
    private var samples: [CFTimeInterval] = []
    #endif

    private enum Mode {
        case idle
        case dragging(Double)
        case animating(from: Double, to: Double, start: CFTimeInterval, duration: Double, completion: () -> Void)
        case settled(() -> Void)
    }

    func snap(to value: Double) {
        stop()
        publish(value)
    }

    func follow(_ value: Double, maximumFrameRate: Int) {
        let target = min(1, max(0, value))
        // Deliver finger movement immediately; waiting for a second display callback adds a frame of lag.
        publish(target)
        mode = .dragging(target)
        start(maximumFrameRate: maximumFrameRate)
    }

    func animate(to value: Double, maximumFrameRate: Int, completion: @escaping () -> Void) {
        let target = min(1, max(0, value))
        let distance = abs(target - progress)
        if distance < 0.00001 {
            publish(target)
            mode = .settled(completion)
        } else {
            mode = .animating(from: progress, to: target, start: CACurrentMediaTime(),
                              duration: 0.32 * max(0.4, distance), completion: completion)
        }
        start(maximumFrameRate: maximumFrameRate)
    }

    private func start(maximumFrameRate: Int) {
        let maximum = Float(min(120, max(1, maximumFrameRate)))
        if link == nil {
            let target = FrameTarget(owner: self)
            let displayLink = CADisplayLink(target: target, selector: #selector(FrameTarget.tick(_:)))
            link = displayLink
            displayLink.add(to: .main, forMode: .common)
            #if DEBUG
            samples.removeAll(keepingCapacity: true)
            #endif
        }
        if requestedRate == Int(maximum), link?.preferredFrameRateRange.preferred == maximum { return }
        requestedRate = Int(maximum)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: min(80, maximum), maximum: maximum, preferred: maximum)
    }

    private func publish(_ value: Double) {
        let value = min(1, max(0, value))
        guard progress != value else { return }
        progress = value
    }

    fileprivate func tick(_ link: CADisplayLink) {
        #if DEBUG
        if CommandLine.arguments.contains("--sidebar-frame-metrics") { samples.append(link.timestamp) }
        #endif
        switch mode {
        case .idle: stop()
        case .dragging(let target): publish(target)
        case .animating(let from, let to, let start, let duration, let completion):
            let elapsed = max(0, link.targetTimestamp - start)
            let fraction = min(1, elapsed / duration)
            let eased = 1 - pow(1 - fraction, 3)
            publish(fraction >= 1 ? to : from + (to - from) * eased)
            // Let the final layout commit before releasing its scroll-position observers.
            if fraction >= 1 { mode = .settled(completion) }
        case .settled(let completion):
            stop()
            completion()
        }
    }

    func stop() {
        guard link != nil else { mode = .idle; return }
        link?.invalidate()
        link = nil
        mode = .idle
        #if DEBUG
        if CommandLine.arguments.contains("--sidebar-frame-metrics"), samples.count > 1 {
            let intervals = zip(samples.dropFirst(), samples).map(-).filter { $0 > 0 }
            if !intervals.isEmpty {
                let mean = intervals.reduce(0, +) / Double(intervals.count)
                print("SIDEBAR_FRAME_TIMING requested_hz=\(requestedRate) callbacks=\(samples.count) mean_callback_hz=\(1 / mean) max_interval_ms=\((intervals.max() ?? 0) * 1000) callback_timing_only=true")
            }
        }
        samples.removeAll(keepingCapacity: true)
        #endif
    }

    @MainActor
    private final class FrameTarget: NSObject {
        weak var owner: SidebarDisplayClock?
        init(owner: SidebarDisplayClock) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.tick(link)
        }
    }
}
