import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct CoveyWidgetsBundle: WidgetBundle {
    var body: some Widget {
        CoveyReplyLiveActivity()
    }
}

/// Lock Screen and Dynamic Island presentation of a reply Covey is writing.
struct CoveyReplyLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CoveyReplyActivityAttributes.self) { context in
            LockScreenReplyView(attributes: context.attributes, state: context.state)
                .widgetURL(context.attributes.openURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        CoveyMark().frame(width: 18, height: 18)
                        Text("Covey").font(.system(size: 15, weight: .semibold))
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedText(attributes: context.attributes, state: context.state)
                        .font(.system(size: 15, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.attributes.title)
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                        HStack(spacing: 10) {
                            StatusLine(state: context.state)
                            Spacer(minLength: 8)
                            if context.state.isRunning { StopButton(attributes: context.attributes) }
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                CoveyMark().frame(width: 16, height: 16).padding(.leading, 2)
            } compactTrailing: {
                CompactTrailing(attributes: context.attributes, state: context.state)
            } minimal: {
                CoveyMark().frame(width: 15, height: 15)
            }
            .widgetURL(context.attributes.openURL)
            .keylineTint(.white)
        }
    }
}

private struct LockScreenReplyView: View {
    let attributes: CoveyReplyActivityAttributes
    let state: CoveyReplyActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                CoveyMark().frame(width: 18, height: 18)
                Text("Covey").font(.system(size: 15, weight: .semibold))
                Text(attributes.modelName)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                ElapsedText(attributes: attributes, state: state)
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(attributes.title)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(2)
            HStack(alignment: .center, spacing: 12) {
                StatusLine(state: state)
                Spacer(minLength: 8)
                if state.isRunning { StopButton(attributes: attributes) }
            }
        }
        .padding(16)
        .activityBackgroundTint(nil)
        .accessibilityElement(children: .contain)
    }
}

private struct StatusLine: View {
    let state: CoveyReplyActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            switch state.phase {
            case .preparing, .writing:
                ProgressDots()
            case .complete:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .stopped:
                Image(systemName: "stop.circle.fill").foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
            }
            Text(state.status)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// Three dots that read as "working" without pretending to know how far along the reply is.
private struct ProgressDots: View {
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Circle().frame(width: 4, height: 4).opacity(0.35 + Double(index) * 0.3)
            }
        }
        .foregroundStyle(.primary)
        .accessibilityHidden(true)
    }
}

private struct StopButton: View {
    let attributes: CoveyReplyActivityAttributes

    var body: some View {
        Button(intent: StopCoveyReplyIntent(generationID: attributes.generationID)) {
            Label(attributes.stopLabel, systemImage: "stop.fill")
                .font(.system(size: 13, weight: .semibold))
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(Color.primary.opacity(0.14))
        .foregroundStyle(.primary)
    }
}

private struct ElapsedText: View {
    let attributes: CoveyReplyActivityAttributes
    let state: CoveyReplyActivityAttributes.ContentState

    var body: some View {
        if let endedAt = state.endedAt {
            Text(Duration.seconds(max(0, endedAt.timeIntervalSince(attributes.startedAt))),
                 format: .time(pattern: .minuteSecond))
        } else {
            Text(timerInterval: attributes.startedAt...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct CompactTrailing: View {
    let attributes: CoveyReplyActivityAttributes
    let state: CoveyReplyActivityAttributes.ContentState

    var body: some View {
        switch state.phase {
        case .preparing, .writing:
            Text(timerInterval: attributes.startedAt...Date.distantFuture, countsDown: false)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 44)
        case .complete:
            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.green)
        case .stopped:
            Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.orange)
        }
    }
}

/// The Covey mark: a left chevron resting on an underline, drawn so it stays crisp at every size.
struct CoveyMark: View {
    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            let line = max(1.5, size * 0.14)
            Path { path in
                path.move(to: CGPoint(x: size * 0.46, y: size * 0.16))
                path.addLine(to: CGPoint(x: size * 0.10, y: size * 0.50))
                path.addLine(to: CGPoint(x: size * 0.46, y: size * 0.84))
                path.move(to: CGPoint(x: size * 0.52, y: size * 0.84))
                path.addLine(to: CGPoint(x: size * 0.94, y: size * 0.84))
            }
            .stroke(style: StrokeStyle(lineWidth: line, lineCap: .square, lineJoin: .miter))
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("Covey")
    }
}
