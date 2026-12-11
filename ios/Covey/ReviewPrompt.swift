import StoreKit
import SwiftUI

/// Asks for an App Store rating at two calm moments: shortly after a successful reply once the person
/// has used Covey for a while, and after a new subscription once the subscription page is closed.
private struct ReviewPromptModifier: ViewModifier {
    @ObservedObject var model: AppModel
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @State private var afterPurchase = false
    private let policy = ReviewPromptPolicy()

    private var isCalm: Bool {
        scenePhase == .active && model.canUseAccount && !model.isGenerating && !model.isVoiceBusy
            && model.sheet?.isModalSheet != true && model.sheet != .login
    }

    func body(content: Content) -> some View {
        content
            .onAppear { policy.recordUse() }
            .onChange(of: model.replyCompletion) { _, completion in
                guard completion != nil else { return }
                policy.recordCompletedReply()
                guard policy.shouldPromptAfterReply() else { return }
                // Let the reply settle on screen before the system sheet appears.
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    guard isCalm, policy.shouldPromptAfterReply() else { return }
                    prompt()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AppStoreSubscriptions.activated)) { _ in
                afterPurchase = true
            }
            .onChange(of: model.sheet) { _, sheet in
                guard afterPurchase, sheet == nil || sheet == .history else { return }
                afterPurchase = false
                guard policy.shouldPromptAfterPurchase() else { return }
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    guard isCalm else { return }
                    prompt()
                }
            }
    }

    private func prompt() {
        policy.markPrompted()
        requestReview()
    }
}

extension View {
    func coveyReviewPrompt(model: AppModel) -> some View { modifier(ReviewPromptModifier(model: model)) }
}
