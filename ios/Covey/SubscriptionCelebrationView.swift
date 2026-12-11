import SwiftUI

struct SubscriptionCelebrationView: View {
    let planName: String
    var playsEffects = true
    let onClose: () -> Void
    let onViewQuota: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReducesMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = 57.0
    @State private var startedAt: Date?
    @State private var settled = false
    @State private var confirmed = false

    private let ink = Color(red: 0.15, green: 0.13, blue: 0.20)
    private var reduceMotion: Bool { systemReducesMotion || !playsEffects }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: geometry.size.height * 0.55)

                    Text(L10n.text("订阅已生效"))
                        .font(.headline.weight(.medium))
                        .foregroundStyle(ink.opacity(0.78))
                        .accessibilityAddTraits(.isHeader)

                    Text(planName)
                        .font(.system(size: titleSize, weight: .bold))
                        .foregroundStyle(ink)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .opacity(confirmed ? 1 : 0)
                        .offset(y: confirmed ? 0 : 8)
                        .accessibilityHidden(!confirmed)
                        .accessibilityIdentifier("ios-subscription-celebration-plan")
                        .padding(.top, 2)

                    Button(action: onViewQuota) {
                        Text(L10n.text("查看额度"))
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: 248, minHeight: 51)
                            .foregroundStyle(.white)
                            .background(ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ios-subscription-celebration-quota")
                    .padding(.top, 24)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.bottom, max(24, geometry.size.height * 0.10))
                .frame(minHeight: geometry.size.height)
            }
            .scrollIndicators(.hidden)
        }
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.92, green: 0.91, blue: 0.95),
                                        Color(red: 0.98, green: 0.94, blue: 0.91)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(red: 0.90, green: 0.90, blue: 0.98), .clear],
                               center: .init(x: 0.17, y: 0.43), startRadius: 6, endRadius: 410)
                RadialGradient(colors: [Color(red: 1, green: 0.94, blue: 0.84), .clear],
                               center: .init(x: 0.92, y: 0.29), startRadius: 0, endRadius: 450)
                LinearGradient(stops: [
                    .init(color: ink.opacity(0.13), location: 0),
                    .init(color: .clear, location: 0.26),
                    .init(color: .clear, location: 0.73),
                    .init(color: ink.opacity(0.10), location: 1)
                ], startPoint: .top, endPoint: .bottom)
                artwork
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ink)
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.64), in: Circle())
                    .overlay { Circle().strokeBorder(ink.opacity(0.13), lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .padding(18)
            .accessibilityLabel(L10n.text("关闭"))
            .accessibilityIdentifier("ios-subscription-celebration-close")
        }
        .preferredColorScheme(.light)
        .accessibilityAction(.escape, onClose)
        .task(id: reduceMotion) { await performCelebration() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                confirmed = true
                settled = true
            }
        }
    }

    private func performCelebration() async {
        guard !settled else { return }
        guard !reduceMotion, let design = MobileSubscriptionArtwork.bundled?.design else {
            acknowledge(animated: false)
            settled = true
            return
        }

        do {
            // Begin the first stroke once the full-screen cover has arrived.
            try await Task.sleep(for: .seconds(0.36))
            guard !settled else { return }
            startedAt = Date()
            try await Task.sleep(for: .seconds(design.confirmationTime))
            acknowledge(animated: true)
            try await Task.sleep(for: .seconds(design.duration - design.confirmationTime))
            settled = true
        } catch { return }
    }

    private func acknowledge(animated: Bool) {
        guard !confirmed else { return }
        withAnimation(animated ? .easeOut(duration: 0.36) : nil) { confirmed = true }
        CoveyHaptics.success()
    }

    @ViewBuilder private var artwork: some View {
        if let artwork = MobileSubscriptionArtwork.bundled {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || settled || startedAt == nil)) { timeline in
                let elapsed = startedAt.map { timeline.date.timeIntervalSince($0) } ?? 0
                let time = reduceMotion || settled ? artwork.design.duration : min(artwork.design.duration, max(0, elapsed))
                Canvas { context, size in
                    artwork.paint(context, size: size, time: time)
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }
}

private struct SubscriptionInkDesign: Decodable {
    struct Track: Decodable {
        struct Stroke: Decodable {
            let start: [Double]
            let curves: [[Double]]
        }

        let startAt: Double
        let endAt: Double
        let width: Double
        let strokes: [Stroke]
    }

    struct Palette: Decodable {
        struct Stop: Decodable {
            let offset: Double
            let color: String
        }

        let startX: Double
        let endX: Double
        let stops: [Stop]
    }

    let duration: Double
    let confirmationTime: Double
    let panEnd: Double
    let zoomStart: Double
    let zoomEnd: Double
    let markCenterX: Double
    let baseline: Double
    let palette: Palette
    let writing: [Track]
    let mark: Track
}

private struct MobileSubscriptionArtwork {
    let design: SubscriptionInkDesign
    private let writing: [Track]
    private let mark: Track
    private let gradient: Gradient

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "CoveySubscriptionStrokes", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let design = try? JSONDecoder().decode(SubscriptionInkDesign.self, from: bytes) else { return nil }
        return Self(design: design)
    }()

    private struct Sample {
        let point: CGPoint
        let distance: Double
    }

    private struct Track {
        struct Stroke {
            let samples: [Sample]
            let path: Path
        }

        let source: SubscriptionInkDesign.Track
        let strokes: [Stroke]
        let length: Double

        init(_ source: SubscriptionInkDesign.Track) {
            self.source = source
            var travelled = 0.0
            strokes = source.strokes.map { stroke in
                var point = CGPoint(x: stroke.start[0], y: stroke.start[1])
                var path = Path()
                path.move(to: point)
                var samples = [Sample(point: point, distance: travelled)]
                for curve in stroke.curves {
                    let a = CGPoint(x: curve[0], y: curve[1])
                    let b = CGPoint(x: curve[2], y: curve[3])
                    let end = CGPoint(x: curve[4], y: curve[5])
                    path.addCurve(to: end, control1: a, control2: b)
                    for index in 1...14 {
                        let t = Double(index) / 14
                        let s = 1 - t
                        let startWeight = s * s * s
                        let aWeight = 3 * s * s * t
                        let bWeight = 3 * s * t * t
                        let endWeight = t * t * t
                        let x = point.x * startWeight + a.x * aWeight + b.x * bWeight + end.x * endWeight
                        let y = point.y * startWeight + a.y * aWeight + b.y * bWeight + end.y * endWeight
                        let previous = samples[samples.count - 1].point
                        travelled += hypot(x - previous.x, y - previous.y)
                        samples.append(Sample(point: CGPoint(x: x, y: y), distance: travelled))
                    }
                    point = end
                }
                return Stroke(samples: samples, path: path)
            }
            length = travelled
        }

        func draw(_ context: GraphicsContext, with ink: GraphicsContext.Shading, time: Double) {
            let amount = MobileSubscriptionArtwork.progress(time, from: source.startAt, to: source.endAt)
            guard amount > 0 else { return }
            let smoothed = MobileSubscriptionArtwork.smooth(amount)
            let distance = length * MobileSubscriptionArtwork.mix(amount, smoothed, 0.45)
            let style = StrokeStyle(lineWidth: source.width, lineCap: .round, lineJoin: .round)
            for stroke in strokes {
                let samples = stroke.samples
                guard distance > samples[0].distance else { break }
                if distance >= samples[samples.count - 1].distance {
                    context.stroke(stroke.path, with: ink, style: style)
                    continue
                }
                var path = Path()
                path.move(to: samples[0].point)
                for index in 1..<samples.count {
                    let sample = samples[index]
                    if sample.distance >= distance {
                        let previous = samples[index - 1]
                        let weight = (distance - previous.distance) / (sample.distance - previous.distance)
                        path.addLine(to: CGPoint(
                            x: MobileSubscriptionArtwork.mix(previous.point.x, sample.point.x, weight),
                            y: MobileSubscriptionArtwork.mix(previous.point.y, sample.point.y, weight)
                        ))
                        break
                    }
                    path.addLine(to: sample.point)
                }
                context.stroke(path, with: ink, style: style)
            }
        }
    }

    private init(design: SubscriptionInkDesign) {
        self.design = design
        writing = design.writing.map(Track.init)
        mark = Track(design.mark)
        gradient = Gradient(stops: design.palette.stops.map { stop in
            let rgb = UInt32(stop.color.dropFirst(), radix: 16) ?? 0
            return .init(color: Color(red: Double((rgb >> 16) & 255) / 255,
                                      green: Double((rgb >> 8) & 255) / 255,
                                      blue: Double(rgb & 255) / 255),
                         location: stop.offset)
        })
    }

    private static func progress(_ time: Double, from: Double, to: Double) -> Double {
        min(1, max(0, (time - from) / (to - from)))
    }

    private static func smooth(_ amount: Double) -> Double { amount * amount * (3 - 2 * amount) }

    private static func mix(_ start: Double, _ end: Double, _ amount: Double) -> Double {
        start + (end - start) * amount
    }

    func paint(_ context: GraphicsContext, size: CGSize, time: Double) {
        let portrait = size.width < size.height
        let sentenceEnd = 7.78
        // Make room for the last word before the camera follows the flourish.
        let sentence = Self.smooth(Self.progress(time, from: 4.70, to: sentenceEnd))
        let letteringWidth = portrait ? Self.mix(920, 1010, sentence) : 1100
        let markFocus = Self.smooth(Self.progress(time, from: design.mark.startAt, to: design.panEnd))
        let viewWidth = Self.mix(letteringWidth, portrait ? 1090 : 1280, markFocus)
        let scale = min(size.width / viewWidth, size.height / 396)
        let writingCenter = portrait ? Self.mix(550, 617, sentence) : 640
        let pan = Self.smooth(Self.progress(time, from: portrait ? 7.55 : 7.04, to: design.panEnd))
        let camera = Self.mix(writingCenter, design.markCenterX, pan)
        let arriving = time >= design.zoomEnd
        let push = Self.progress(time, from: design.zoomStart, to: design.zoomEnd)
        let markSettle = Self.smooth(Self.progress(time, from: design.zoomEnd, to: design.duration))
        let magnification = arriving ? Self.mix(1.18, 1.08, markSettle) : 1 + 17 * pow(push, 2.6)

        var scene = context
        scene.translateBy(x: size.width / 2, y: size.height * (portrait ? 0.45 : 0.40))
        scene.scaleBy(x: scale * magnification, y: scale * magnification)
        scene.translateBy(x: -camera, y: -design.baseline)
        let ink = GraphicsContext.Shading.linearGradient(gradient,
            startPoint: CGPoint(x: design.palette.startX, y: 0),
            endPoint: CGPoint(x: design.palette.endX, y: 0))
        if !arriving {
            for track in writing { track.draw(scene, with: ink, time: time) }
        }
        mark.draw(scene, with: ink, time: time)

        let light = arriving
            ? 1 - Self.smooth(Self.progress(time, from: design.zoomEnd, to: 14.33))
            : Self.smooth(Self.progress(time, from: 13.24, to: design.zoomEnd))
        if light > 0 {
            let flash = Color(red: 1, green: 0.992, blue: 0.976).opacity(light)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(flash))
        }
    }
}
