import ActivityKit
import Foundation

/// Starts, updates and ends the Tora Live Activity for the reply being written.
/// Visible text is localized here; the widget extension only draws what it receives.
@MainActor
final class ReplyLiveActivityController {
    static let enabledKey = "chat.liveActivity"
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private var activity: Activity<ToraReplyActivityAttributes>?
    private var generationID: UUID?
    private var lastUpdate = Date.distantPast
    private var lastPhase: ToraReplyActivityAttributes.ContentState.Phase?

    func start(id: UUID, context: GenerationContext, stop: @escaping @MainActor () -> Void) {
        endImmediately()
        ToraReplyActivityControl.stop = { [weak self] value in
            guard let self, self.generationID?.uuidString == value else { return }
            stop()
        }
        guard Self.isEnabled, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = ToraReplyActivityAttributes(
            generationID: id.uuidString, conversationID: context.conversationID.uuidString,
            title: context.title, modelName: context.modelName, startedAt: Date(),
            stopLabel: L10n.text("停止"), openLabel: L10n.text("打开对话"))
        let state = ToraReplyActivityAttributes.ContentState(phase: .preparing, status: L10n.text("正在思考"), endedAt: nil)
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

    func received(id: UUID, characters: Int) {
        guard generationID == id, let activity, characters > 0 else { return }
        // The first characters switch the phase at once; later counts are throttled.
        guard lastPhase != .writing || Date().timeIntervalSince(lastUpdate) >= 2 else { return }
        lastPhase = .writing
        lastUpdate = Date()
        let state = ToraReplyActivityAttributes.ContentState(
            phase: .writing, status: L10n.text("正在回答 · \(characters) 字"), endedAt: nil)
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    func finish(id: UUID, outcome: GenerationOutcome, appIsActive: Bool) {
        guard generationID == id else { return }
        generationID = nil
        ToraReplyActivityControl.stop = nil
        guard let activity else { return }
        self.activity = nil
        let state: ToraReplyActivityAttributes.ContentState
        switch outcome {
        case .complete: state = .init(phase: .complete, status: L10n.text("回答已完成"), endedAt: Date())
        case .stopped: state = .init(phase: .stopped, status: L10n.text("已停止"), endedAt: Date())
        case .failed: state = .init(phase: .failed, status: L10n.text("回答未完成"), endedAt: Date())
        }
        // In the app the result is already on screen; outside it, leave the result up for a short while.
        let dismissal: ActivityUIDismissalPolicy = appIsActive ? .immediate : .after(Date().addingTimeInterval(10 * 60))
        Task { await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: dismissal) }
    }

    private func endImmediately() {
        generationID = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// Activities left behind when the app was terminated mid-reply.
    static func endStaleActivities() {
        for activity in Activity<ToraReplyActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
