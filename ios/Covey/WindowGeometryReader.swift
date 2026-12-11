import SwiftUI
import UIKit

@MainActor
struct WindowGeometryReader: UIViewRepresentable {
    var onChange: (AppWindowGeometry) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.backgroundColor = .clear
        view.isOpaque = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onChange = onChange
        uiView.measureWindow()
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: ()) {
        uiView.onChange = nil
    }

    final class ProbeView: UIView {
        var onChange: ((AppWindowGeometry) -> Void)?

        private weak var measuredWindow: UIWindow?
        private var lastDeliveredGeometry: AppWindowGeometry?
        private var deliveryScheduled = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            measureWindow()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measureWindow()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            measureWindow()
        }

        override func updateConstraints() {
            // Reading on this view in a constraint pass registers system-region change tracking.
            measureWindow()
            super.updateConstraints()
        }

        func measureWindow() {
            measuredWindow = window
            guard let window else { return }
            let geometry = readGeometry(from: window)
            guard geometry != lastDeliveredGeometry, !deliveryScheduled else { return }

            deliveryScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.deliverMeasurement()
            }
        }

        private func deliverMeasurement() {
            deliveryScheduled = false
            guard let window, window === measuredWindow, let onChange else { return }

            // Re-read rather than deliver a snapshot from a previous window or layout pass.
            let geometry = readGeometry(from: window)
            guard geometry != lastDeliveredGeometry else { return }
            lastDeliveredGeometry = geometry
            onChange(geometry)
        }

        private func readGeometry(from window: UIWindow) -> AppWindowGeometry {
            // Window bounds stay independent of SwiftUI's keyboard-adjusted viewport.
            let bounds = window.bounds
            let insets = window.safeAreaInsets
            var occlusions: [CGRect] = []
            var hasFold = false
            if #available(iOS 27.1, *) {
                // Frames already include their margins; convert once into the snapshot's window coordinates.
                occlusions = reservedRegions(kind: .occlusion).map { convert($0.frame, to: window) }
                // A flat Duo has an inactive, zero-width fold. It still identifies the inner display.
                hasFold = !reservedRegions(kind: .division, options: .includeInactive).isEmpty
            }
            let statusBarFrame: CGRect
            if let scene = window.windowScene, let manager = scene.statusBarManager {
                let sceneFrame = manager.statusBarFrame
                statusBarFrame = sceneFrame.isEmpty
                    ? .zero
                    : window.convert(sceneFrame, from: scene.effectiveGeometry.coordinateSpace)
            } else {
                statusBarFrame = .zero
            }

            return AppWindowGeometry(
                width: Double(bounds.width),
                height: Double(bounds.height),
                topInset: Double(insets.top),
                leadingInset: Double(insets.left),
                bottomInset: Double(insets.bottom),
                trailingInset: Double(insets.right),
                isPhone: UIDevice.current.userInterfaceIdiom == .phone || window.traitCollection.userInterfaceIdiom == .phone,
                statusBarFrame: statusBarFrame,
                occlusionFrames: occlusions,
                hasDisplayFold: hasFold
            )
        }
    }
}
