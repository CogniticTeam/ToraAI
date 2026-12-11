import SwiftUI

struct ComposerSlot: LayoutValueKey {
    enum Control { case leading, editor, thinking, dictation, action, unspecified }
    static let defaultValue: Control = .unspecified
}

struct ComposerSurface: ViewModifier {
    var expanded = false

    func body(content: Content) -> some View {
        content.background {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: expanded ? 28 : 24, style: .continuous))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

struct ComposerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct MicrophoneIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 8, y: 2, width: 8, height: 13), cornerSize: CGSize(width: 4, height: 4))
        path.move(to: CGPoint(x: 4, y: 12))
        path.addQuadCurve(to: CGPoint(x: 12, y: 19), control: CGPoint(x: 4.5, y: 19))
        path.addQuadCurve(to: CGPoint(x: 20, y: 12), control: CGPoint(x: 19.5, y: 19))
        path.move(to: CGPoint(x: 12, y: 19))
        path.addLine(to: CGPoint(x: 12, y: 22))
        return path.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}

struct ComposerControlSlot<Content: View>: View {
    let isVisible: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        ZStack {
            if isVisible {
                content().transition(.opacity)
            }
        }
        .frame(width: 44, height: 44)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
    }
}

struct ThinkingGauge: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height * 0.58)
            let radius = size.width * 0.455
            let angle = 146 + 248 * min(1, max(0, progress))
            func arc(to degrees: Double) -> Path {
                var path = Path()
                path.addArc(center: center, radius: radius, startAngle: .degrees(146), endAngle: .degrees(degrees), clockwise: false)
                return path
            }
            let stroke = StrokeStyle(lineWidth: 1.9, lineCap: .round)
            context.stroke(arc(to: 394), with: .color(.secondary.opacity(0.45)), style: stroke)
            context.stroke(arc(to: angle), with: .foreground, style: stroke)
            let radians = angle * .pi / 180
            var needle = Path()
            needle.move(to: center)
            needle.addLine(to: CGPoint(x: center.x + cos(radians) * radius * 0.71, y: center.y + sin(radians) * radius * 0.71))
            context.stroke(needle, with: .foreground, style: stroke)
            context.fill(Path(ellipseIn: CGRect(x: center.x - 3.4, y: center.y - 3.4, width: 6.8, height: 6.8)), with: .foreground)
            context.fill(Path(ellipseIn: CGRect(x: center.x - 1.15, y: center.y - 1.15, width: 2.3, height: 2.3)), with: .color(Color(uiColor: .systemBackground)))
        }
        .frame(width: 24, height: 23)
        .accessibilityHidden(true)
    }
}

struct DictationMeter: View {
    let samples: [Double]
    let sampleTime: CFTimeInterval
    let listening: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || !listening)) { _ in
            Canvas { context, size in
                let pitch: CGFloat = 4
                let fraction = listening && !reduceMotion
                    ? min(1, max(0, (CACurrentMediaTime() - sampleTime) / MobileVoiceController.waveformInterval)) : 0
                let count = max(1, Int(ceil(size.width / pitch)) + 1)
                let first = samples.count - count
                for bar in 0..<count {
                    let position = first + bar
                    let value = position >= 0 ? samples[position] : 0
                    let height = 3 + min(1, max(0, value)) * (size.height - 3)
                    let rect = CGRect(x: (CGFloat(bar) + 0.5 - fraction) * pitch - 0.8,
                                      y: (size.height - height) / 2, width: 1.6, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(CoveyColor.inputHint))
                }
            }
        }
        .frame(height: 28)
        .clipped()
        .allowsHitTesting(false)
    }
}

/// Keeps a single native text editor mounted while it moves above the controls.
struct ComposerControlsLayout: Layout {
    var expansion: CGFloat
    let showsPrimaryAction: Bool
    private let side: CGFloat = 2
    private let button: CGFloat = 44

    var animatableData: CGFloat {
        get { expansion }
        set { expansion = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let editor = subviews.first { $0[ComposerSlot.self] == .editor }
        let metrics = metrics(width: width, editor: editor)
        return CGSize(width: width, height: 48 + expansion * (max(22, metrics.height) + 24))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let editor = subviews.first { $0[ComposerSlot.self] == .editor }
        let metrics = metrics(width: bounds.width, editor: editor)
        let controlY = bounds.maxY - side - button
        let lastButton = bounds.maxX - side - button
        let pitch: CGFloat = 48
        let microphoneX = showsPrimaryAction ? lastButton - pitch : lastButton
        let square = ProposedViewSize(width: button, height: button)
        for view in subviews {
            switch view[ComposerSlot.self] {
            case .leading:
                view.place(at: CGPoint(x: bounds.minX + side, y: controlY), anchor: .topLeading,
                           proposal: ProposedViewSize(width: button, height: button))
            case .editor:
                view.place(at: CGPoint(x: bounds.minX + metrics.x, y: bounds.minY + metrics.y), anchor: .topLeading,
                           proposal: ProposedViewSize(width: metrics.width, height: metrics.height))
            case .thinking: view.place(at: CGPoint(x: microphoneX - pitch, y: controlY), anchor: .topLeading, proposal: square)
            case .dictation: view.place(at: CGPoint(x: microphoneX, y: controlY), anchor: .topLeading, proposal: square)
            case .action: view.place(at: CGPoint(x: lastButton, y: controlY), anchor: .topLeading, proposal: square)
            case .unspecified: break
            }
        }
    }

    private func metrics(width: CGFloat, editor: LayoutSubview?) -> (x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        let compactX: CGFloat = 50
        let compactWidth = max(1, width - compactX - (showsPrimaryAction ? 98 : 50))
        let expandedWidth = max(1, width - 32)
        let editorWidth = compactWidth + (expandedWidth - compactWidth) * expansion
        let height = editor?.sizeThatFits(ProposedViewSize(width: editorWidth, height: nil)).height ?? 22
        let compactY = max(0, (48 - min(height, 32)) / 2)
        return (compactX + (16 - compactX) * expansion, compactY + (16 - compactY) * expansion, editorWidth, height)
    }
}

