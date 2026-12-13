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
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedReplyView(attributes: context.attributes, state: context.state)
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

/// The expanded island is the reply itself: large white text on the black island, newest words last,
/// like reading over the model's shoulder. Before any text arrives it shows the question and progress.
private struct ExpandedReplyView: View {
    let attributes: CoveyReplyActivityAttributes
    let state: CoveyReplyActivityAttributes.ContentState

    var body: some View {
        if let preview = state.preview, !preview.isEmpty {
            // Show the newest words: try longer tails first and keep the longest one that fits the island,
            // so the text always ends with what the model just wrote instead of being cut mid-line.
            ViewThatFits(in: .vertical) {
                ForEach([200, 150, 120, 96, 80, 64, 48, 32], id: \.self) { length in
                    previewText(tail(of: preview, length: length))
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 10)
            // The camera sits right above the first line, so the text can't move up any further; a
            // little extra room below balances it inside the black island instead.
            .padding(.top, -3)
            .padding(.bottom, 12)
            .accessibilityLabel(preview)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(attributes.title)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                HStack(spacing: 10) {
                    StatusLine(state: state)
                    Spacer(minLength: 8)
                    if state.isRunning { StopButton(attributes: attributes) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }

    private func previewText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 18, weight: .regular))
            .lineSpacing(1)
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tail(of text: String, length: Int) -> String {
        guard text.count > length else { return text }
        var tail = String(text.suffix(length))
        if let cut = tail.prefix(length / 3).lastIndex(where: { " \n，。！？,.!?".contains($0) }) {
            tail = String(tail[tail.index(after: cut)...])
        }
        let body = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.hasPrefix("…") ? body : "…" + body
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

/// The state in words, "思考中", "输出中" or "已完成", where the elapsed clock used to be.
private struct CompactTrailing: View {
    let attributes: CoveyReplyActivityAttributes
    let state: CoveyReplyActivityAttributes.ContentState

    var body: some View {
        Text(state.label ?? state.status)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(state.phase == .failed ? Color.orange : Color.white)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .contentTransition(.opacity)
            .padding(.trailing, 2)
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
