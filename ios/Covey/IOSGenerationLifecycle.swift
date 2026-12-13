import Foundation
import UIKit
import BackgroundTasks
import UserNotifications

@MainActor
final class IOSGenerationLifecycle: GenerationLifecycle {
    private var current: UUID?
    private var scheduledIdentifier: String?
    private var cancellation: (@MainActor () -> Void)?
    private var continued: BGContinuedProcessingTask?
    private var grace = UIBackgroundTaskIdentifier.invalid
    private var characters = 0
    private var lastUpdate = Date.distantPast
    private let liveActivity = ReplyLiveActivityController()

    init() {
        ReplyLiveActivityController.endStaleActivities()
    }

    func begin(id: UUID, context: GenerationContext, cancel: @escaping @MainActor () -> Void) {
        if let current { finish(id: current, outcome: .failed, conversationID: nil, text: "") }
        current = id; cancellation = cancel; characters = 0; lastUpdate = .distantPast
        liveActivity.start(id: id, context: context, stop: cancel)
        // Keep the reply alive during the handoff while iOS starts the continued task.
        beginGracePeriod(id: id)
        guard UIApplication.shared.applicationState == .active,
              let bundleID = Bundle.main.bundleIdentifier,
              let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
              permitted.contains(bundleID + ".generation.*") else {
            return
        }
        let identifier = bundleID + ".generation." + UUID().uuidString
        let scheduler = BGTaskScheduler.shared
        // The wildcard belongs in Info.plist. The launch handler uses the exact submitted identifier.
        let registered = scheduler.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            Task { @MainActor in
                guard let owner = self, owner.current == id, owner.scheduledIdentifier == identifier,
                      let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                owner.continued = task
                task.progress.totalUnitCount = -1
                task.expirationHandler = { [weak owner] in Task { @MainActor in
                    guard let owner, owner.current == id else { return }
                    owner.expire()
                } }
                owner.endGracePeriod()
                task.updateTitle(L10n.text("Covey 正在回答"), subtitle: L10n.text("已接收 \(owner.characters) 个字符"))
            }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: L10n.text("Covey 正在回答"), subtitle: L10n.text("正在准备"))
        request.strategy = .fail
        scheduledIdentifier = identifier
        do {
            try scheduler.submit(request)
        } catch {
            scheduledIdentifier = nil
        }
    }

    private func beginGracePeriod(id: UUID) {
        grace = UIApplication.shared.beginBackgroundTask(withName: "Covey response") { [weak self] in
            Task { @MainActor in
                guard let self, self.current == id, self.grace != .invalid, self.continued == nil else { return }
                self.expire()
            }
        }
    }

    private func endGracePeriod() {
        guard grace != .invalid else { return }
        let task = grace
        grace = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }
    func received(id: UUID, characters: Int, text: String) {
        guard current == id else { return }
        self.characters = characters
        liveActivity.received(id: id, characters: characters, text: text)
        guard Date().timeIntervalSince(lastUpdate) >= 1 else { return }; lastUpdate = Date()
        continued?.updateTitle(L10n.text("Covey 正在回答"), subtitle: L10n.text("已接收 \(characters) 个字符"))
        // Unknown output length is genuinely indeterminate, not a fabricated percent.
        continued?.progress.totalUnitCount = -1
        continued?.progress.completedUnitCount = Int64(characters)
    }
    func finish(id: UUID, outcome: GenerationOutcome, conversationID: UUID?, text: String) {
        guard current == id else { return }
        let success = outcome == .complete
        liveActivity.finish(id: id, outcome: outcome, text: text, appIsActive: UIApplication.shared.applicationState == .active)
        if success { continued?.progress.totalUnitCount = max(1,continued?.progress.completedUnitCount ?? 0); continued?.progress.completedUnitCount = continued?.progress.totalUnitCount ?? 1 }
        continued?.setTaskCompleted(success: success); continued = nil
        if let scheduledIdentifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: scheduledIdentifier)
            self.scheduledIdentifier = nil
        }
        endGracePeriod()
        current = nil; cancellation = nil
        if success, conversationID != nil, UIApplication.shared.applicationState != .active, UserDefaults.standard.bool(forKey: "chat.completionNotifications") {
            let content = UNMutableNotificationContent(); content.title = L10n.text("回答已完成"); content.sound = .default
            if UserDefaults.standard.bool(forKey: "chat.notificationPreview") { content.body = String(text.prefix(140)) }
            if let conversationID { content.userInfo = ["conversationID":conversationID.uuidString] }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
        }
    }
    private func expire() {
        let cancel = cancellation
        if let current { finish(id: current, outcome: .failed, conversationID: nil, text: "") }
        cancel?()
    }
    func updateHistory(_ rows: [ConversationSummary], owner: String?) {
        SystemSearchIndexer.shared.update(rows, owner: owner)
    }
}
