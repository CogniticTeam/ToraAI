import ActivityKit
import Foundation
import UIKit

/// Starts, updates and ends the Covey Live Activity for the reply being written.
/// Visible text is localized here; the widget extension only draws what it receives.
@MainActor
final class ReplyLiveActivityController {
    static let enabledKey = "chat.liveActivity"
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private var activity: Activity<CoveyReplyActivityAttributes>?
    private var generationID: UUID?
    private var lastUpdate = Date.distantPast
    private var lastPhase: CoveyReplyActivityAttributes.ContentState.Phase?

    func start(id: UUID, context: GenerationContext, stop: @escaping @MainActor () -> Void) {
        endImmediately()
        CoveyReplyActivityControl.stop = { [weak self] value in
            guard let self, self.generationID?.uuidString == value else { return }
            stop()
        }
        guard Self.isEnabled, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = CoveyReplyActivityAttributes(
            generationID: id.uuidString, conversationID: context.conversationID.uuidString,
            title: context.title, modelName: context.modelName, startedAt: Date(),
            stopLabel: L10n.text("停止"), openLabel: L10n.text("打开对话"))
        let state = CoveyReplyActivityAttributes.ContentState(phase: .preparing, status: L10n.text("正在思考"), endedAt: nil, label: L10n.text("思考中"))
        do {
            activity = try Activity.request(attributes: attributes, content: .init(state: state, staleDate: nil), pushType: nil)
            generationID = id
            lastPhase = .preparing
            lastUpdate = Date()
        } catch {
            activity = nil
            generationID = id
        }
    }

    func received(id: UUID, characters: Int, text: String) {
        guard generationID == id, let activity, characters > 0 else { return }
        // The first characters switch the phase at once; later updates are throttled.
        guard lastPhase != .writing || Date().timeIntervalSince(lastUpdate) >= 1.5 else { return }
        lastPhase = .writing
        lastUpdate = Date()
        let state = CoveyReplyActivityAttributes.ContentState(
            phase: .writing, status: L10n.text("正在回答 · \(characters) 字"), endedAt: nil,
            preview: Self.preview(of: text), label: L10n.text("输出中"))
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    func finish(id: UUID, outcome: GenerationOutcome, text: String, appIsActive: Bool) {
        guard generationID == id else { return }
        generationID = nil
        CoveyReplyActivityControl.stop = nil
        guard let activity else { return }
        self.activity = nil
        let attributes = activity.attributes
        let preview = Self.preview(of: text)
        let state: CoveyReplyActivityAttributes.ContentState
        switch outcome {
        case .complete: state = .init(phase: .complete, status: L10n.text("回答已完成"), endedAt: Date(), preview: preview, label: L10n.text("已完成"))
        case .stopped: state = .init(phase: .stopped, status: L10n.text("已停止"), endedAt: Date(), preview: preview, label: L10n.text("已停止"))
        case .failed: state = .init(phase: .failed, status: L10n.text("回答未完成"), endedAt: Date(), preview: preview, label: L10n.text("未完成"))
        }
        // In the app the result is already on screen; outside it, leave the result up for a short while.
        let dismissal: ActivityUIDismissalPolicy = appIsActive ? .immediate : .after(Date().addingTimeInterval(10 * 60))
        let content = ActivityContent(state: state, staleDate: nil)
        guard !appIsActive, outcome == .complete else {
            Task { await activity.end(content, dismissalPolicy: dismissal) }
            return
        }
        // Outside the app, a finished reply pops the island open (on the Lock Screen it lights the screen
        // and shows the activity) so the user sees the answer is ready. Ending an activity removes it from
        // the island at once, so it stays up showing 已完成 for a few seconds before it ends; a short
        // background task keeps the app alive for that wait.
        let alert = AlertConfiguration(
            title: LocalizedStringResource(stringLiteral: L10n.text("回答已完成")),
            body: LocalizedStringResource(stringLiteral: preview ?? attributes.title),
            sound: .default)
        let background = UIApplication.shared.beginBackgroundTask(withName: "Covey reply finished") {}
        Task {
            await activity.update(content, alertConfiguration: alert)
            try? await Task.sleep(for: .seconds(Self.completedIslandSeconds))
            await activity.end(content, dismissalPolicy: dismissal)
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
    }

    /// How long a finished reply stays in the island after it pops open.
    static let completedIslandSeconds: Double = 6

    /// The reply's lead paragraph as plain text. Covey opens every reply with a short paragraph that
    /// carries the main point (see `CoveyPrompt`), so that paragraph is what the island shows; the body
    /// after the first blank line stays in the app. Payloads are capped at 4 KB, so long leads keep their tail.
    static func preview(of text: String, limit: Int = 280) -> String? {
        var plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let blank = plain.range(of: "\\n[ \\t]*\\n", options: .regularExpression) {
            plain = String(plain[..<blank.lowerBound])
        }
        for pattern in ["```[a-zA-Z0-9_+-]*", "(?m)^\\s{0,3}#{1,6}\\s+", "(?m)^\\s*[-*+]\\s+", "(?m)^\\s*>\\s?", "\\*\\*|__|`"] {
            plain = plain.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        plain = plain.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        plain = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return nil }
        guard plain.count > limit else { return plain }
        var tail = String(plain.suffix(limit))
        // Start at a sentence or line boundary when one is close, so the first line doesn't begin mid-word.
        if let cut = tail.prefix(80).lastIndex(where: { "\n。！？.!?".contains($0) }) {
            tail = String(tail[tail.index(after: cut)...])
        }
        return "…" + tail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func endImmediately() {
        generationID = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// Activities left behind when the app was terminated mid-reply.
    static func endStaleActivities() {
        for activity in Activity<CoveyReplyActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
