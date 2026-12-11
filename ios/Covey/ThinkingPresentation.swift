import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// Present over both Duo panes without taking focus from the native text view.
struct ThinkingPresentation: UIViewRepresentable {
    let presented: Bool
    var keyboardBounds: CGRect? = nil
    let steps: [ComposerThinkingStep]
    let selected: Int
    let choose: (Int) -> Void
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ anchor: UIView, context: Context) {
        let coordinator = context.coordinator
        guard presented, !steps.isEmpty, let source = anchor.window, let scene = source.windowScene else {
            coordinator.close(animated: !reduceMotion)
            return
        }
        let point = anchor.convert(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: source)
        if coordinator.backdrop == nil { coordinator.backdrop = FocusBand.capture(source) }
        let editor = Coordinator.focusedEditor(in: source)
        let keyboardFrame = keyboardBounds ?? source.keyboardLayoutGuide.layoutFrame
        let keyboardTop = editor != nil && keyboardFrame.height > 60 ? keyboardFrame.minY : nil
        let overlay = ThinkingOverlay(steps: steps, selected: selected, origin: point, backdrop: coordinator.backdrop,
                                      keyboardTop: keyboardTop, reduceMotion: reduceMotion, direction: direction,
                                      choose: choose, dismiss: dismiss)
        if let controller = coordinator.controller {
            controller.rootView = overlay
        } else {
            let window = OverlayWindow(windowScene: scene)
            window.frame = source.frame
            window.backgroundColor = .clear
            window.isOpaque = false
            let highest = scene.windows.filter { !$0.isHidden }.map(\.windowLevel.rawValue).max() ?? 0
            window.windowLevel = UIWindow.Level(rawValue: max(UIWindow.Level.alert.rawValue, highest) + 1)
            let controller = UIHostingController(rootView: overlay)
            controller.view.backgroundColor = .clear
            controller.view.accessibilityViewIsModal = true
            window.rootViewController = controller
            coordinator.controller = controller
            coordinator.window = window
            window.isHidden = false
        }
        coordinator.window?.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) { coordinator.close(animated: false) }

    @MainActor
    final class Coordinator {
        fileprivate var window: UIWindow?
        fileprivate var controller: UIHostingController<ThinkingOverlay>?
        fileprivate var backdrop: UIView?
        static func focusedEditor(in view: UIView) -> UITextView? {
            if let editor = view as? UITextView, editor.isFirstResponder { return editor }
            for child in view.subviews {
                if let editor = focusedEditor(in: child) { return editor }
            }
            return nil
        }
        func close(animated: Bool) {
            guard let closing = window else { return }
            closing.isUserInteractionEnabled = false
            window = nil
            controller = nil
            backdrop = nil
            let release = { closing.isHidden = true; closing.rootViewController = nil }
            if animated {
                UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                    closing.alpha = 0
                } completion: { _ in release() }
            } else { release() }
        }
    }

    private final class OverlayWindow: UIWindow {
        override var canBecomeKey: Bool { false }
    }
}

private struct ThinkingBackdrop: UIViewRepresentable {
    let snapshot: UIView?
    let canvas: CGSize

    func makeUIView(context: Context) -> Backdrop {
        let backdrop = Backdrop()
        if let snapshot {
            snapshot.isUserInteractionEnabled = false
            backdrop.insertSubview(snapshot, at: 0)
        }
        backdrop.canvas = canvas
        return backdrop
    }

    func updateUIView(_ view: Backdrop, context: Context) { view.canvas = canvas }

    final class Backdrop: UIView {
        var canvas: CGSize = .zero { didSet { if oldValue != canvas { setNeedsLayout() } } }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            clipsToBounds = true
        }

        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            for subview in subviews { subview.frame = CGRect(origin: .zero, size: canvas) }
        }
    }
}

private enum FocusBand {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    @MainActor
    static func capture(_ source: UIWindow) -> UIView {
        let container = UIView(frame: source.bounds)
        if let snapshot = source.snapshotView(afterScreenUpdates: false) {
            snapshot.frame = container.bounds
            snapshot.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(snapshot)
        }
        let overlay = UIImageView(frame: container.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(overlay)
        DispatchQueue.main.async { [weak source, weak overlay] in
            guard let source, let overlay else { return }
            render(source, into: overlay)
        }
        return container
    }

    @MainActor
    private static func render(_ source: UIWindow, into overlay: UIImageView) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, source.screen.scale)
        format.opaque = true
        var captured = false
        let frame = UIGraphicsImageRenderer(bounds: source.bounds, format: format).image { _ in
            captured = source.drawHierarchy(in: source.bounds, afterScreenUpdates: false)
        }
        guard captured, let pixels = frame.cgImage else { return }
        let scale = format.scale
        DispatchQueue.global(qos: .userInitiated).async { [weak overlay] in
            let input = CIImage(cgImage: pixels)
            let extent = input.extent
            // A one-pixel-wide mask spans the image. Only the band around the
            // control is out of focus; content above and below stays legible.
            let height = pixels.height
            let center = CGFloat(height) / 2 + 42 * scale
            let width = max(1, CGFloat(height) * 0.166)
            let weights = (0..<height).map { row -> UInt8 in
                let distance = (CGFloat(row) - center) / width
                return UInt8((255 * exp(-distance * distance)).rounded())
            }
            guard let provider = CGDataProvider(data: Data(weights) as CFData),
                  let strip = CGImage(width: 1, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 1,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return }
            let mask = CIImage(cgImage: strip).transformed(by: CGAffineTransform(scaleX: extent.width, y: 1))
            let blur = CIFilter.maskedVariableBlur()
            blur.inputImage = input.clampedToExtent()
            blur.mask = mask.clampedToExtent()
            blur.radius = Float(14 * scale)
            guard let blurred = blur.outputImage?.cropped(to: extent),
                  let output = context.createCGImage(blurred, from: extent) else { return }
            DispatchQueue.main.async { [weak overlay] in overlay?.image = UIImage(cgImage: output, scale: scale, orientation: .up) }
        }
    }
}

private struct ThinkingOverlay: View {
    let steps: [ComposerThinkingStep]
    let selected: Int
    let origin: CGPoint
    let backdrop: UIView?
    let keyboardTop: CGFloat?
    let reduceMotion: Bool
    let direction: LayoutDirection
    let choose: (Int) -> Void
    let dismiss: () -> Void
    @State private var opened = false
    @State private var dragging: Int?
    @Environment(\.colorScheme) private var scheme

    private var index: Int { min(max(0, dragging ?? selected), steps.count - 1) }
    private var transition: Animation? { reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.06) }

    var body: some View {
        GeometryReader { area in
            let preferredY = area.size.height / 2 + 20.5
            let center = CGPoint(x: area.size.width / 2, y: min(preferredY, (keyboardTop ?? area.size.height) - 59))
            let width = min(340, max(160, area.size.width - 40))
            ZStack {
                ThinkingBackdrop(snapshot: backdrop, canvas: area.size)
                    .frame(height: min(area.size.height, keyboardTop ?? area.size.height))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .opacity(opened ? 1 : 0)
                    .allowsHitTesting(false)
                Button(action: close) {
                    Color.clear.frame(width: area.size.width, height: area.size.height).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("关闭"))
                .accessibilityIdentifier("dismiss-composer-thinking")
                .opacity(opened ? 1 : 0)
                VStack(spacing: 19) {
                    Text(steps[index].title)
                        .font(.system(size: 20, weight: .semibold))
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: index)
                        .frame(minHeight: 26)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("thinking-current-label")
                    track(width: width)
                }
                .foregroundStyle(.primary)
                .scaleEffect(opened || reduceMotion ? 1 : 0.18)
                .opacity(opened ? 1 : 0)
                .position(opened || reduceMotion ? center : origin)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("composer-thinking-picker")
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
        .onAppear { withAnimation(transition) { opened = true } }
        .accessibilityAction(.escape, close)
    }

    private func track(width: CGFloat) -> some View {
        let stride = (width - 72) / CGFloat(max(1, steps.count - 1))
        let thumbX = 36 + CGFloat(index) * stride
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    let light = scheme == .light
                    Capsule().fill(LinearGradient(stops: [
                        .init(color: Color(white: light ? 1 : 0.25), location: 0.015),
                        .init(color: Color(white: light ? 0.970 : 0.13), location: 0.14),
                        .init(color: Color(white: light ? 0.985 : 0.15), location: 0.36),
                        .init(color: Color(white: light ? 0.982 : 0.15), location: 0.50),
                        .init(color: light ? Color(red: 0.934, green: 0.938, blue: 0.95) : Color(white: 0.10), location: 0.88),
                        .init(color: Color(white: light ? 0.984 : 0.23), location: 1)
                    ], startPoint: .top, endPoint: .bottom).opacity(0.94))
                }
                .overlay { Capsule().strokeBorder(.primary.opacity(0.26), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.035), radius: 9, y: 3)
            Capsule().fill(.primary)
                .frame(width: thumbX + 12, height: 48)
                .padding(.leading, 12)
            ForEach(steps.indices, id: \.self) { n in
                Circle()
                    .fill(n < index ? Color(uiColor: .systemBackground).opacity(0.22) : Color.primary.opacity(0.20))
                    .frame(width: 12, height: 12)
                    .padding(.leading, 30 + CGFloat(n) * stride)
            }
            Circle().fill(Color(uiColor: .systemBackground))
                .frame(width: 40, height: 40)
                .padding(.leading, thumbX - 20)
            HStack(spacing: 0) {
                ForEach(steps.indices, id: \.self) { n in
                    Button { commit(n) } label: {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(steps[n].title)
                    .accessibilityAddTraits(n == index ? .isSelected : [])
                    .accessibilityIdentifier("thinking-step-" + String(n))
                }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 5)
                .onChanged { value in
                    let next = tick(at: value.location.x, width: width, stride: stride)
                    if index != next { CoveyHaptics.selection() }
                    dragging = next
                }
                .onEnded { value in commit(tick(at: value.location.x, width: width, stride: stride)) })
        }
        .frame(width: width, height: 72)
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.10), value: index)
    }

    private func tick(at x: CGFloat, width: CGFloat, stride: CGFloat) -> Int {
        let position = direction == .rightToLeft ? width - x : x
        return min(steps.count - 1, max(0, Int(((position - 36) / max(1, stride)).rounded())))
    }

    private func commit(_ n: Int) {
        if selected != n {
            if index != n { CoveyHaptics.selection() }
            choose(n)
        }
        dragging = nil
    }

    private func close() {
        dismiss()
    }
}
