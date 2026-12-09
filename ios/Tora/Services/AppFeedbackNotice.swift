import Foundation

struct AppFeedbackNotice: Identifiable, Equatable, Sendable {
    let id = UUID()
    let message: String
    let createdAt = Date()

    func remainingDuration(voiceOver: Bool, now: Date = Date()) -> TimeInterval {
        max(0, createdAt.addingTimeInterval(voiceOver ? 6 : 3).timeIntervalSince(now))
    }
}

struct AppErrorNotice: Identifiable {
    let id = UUID()
    let title: String?
    var message: String? = nil
    /// The cancel button's title; "关闭" when nil.
    var dismissTitle: String? = nil
    var isAccountSuspension = false
    let retry: (@MainActor () -> Void)?
    /// Runs when the cancel button is tapped.
    var onDismiss: (@MainActor () -> Void)? = nil

    static let appealEmail = "mahirodeng@gmail.com"

    /// Shown once the server reports the account as banned. Cancel signs out and returns to sign-in.
    static func accountSuspension(onDismiss: @escaping @MainActor () -> Void) -> AppErrorNotice {
        AppErrorNotice(
            title: L10n.text("您的账户已被暂停"),
            message: L10n.text("我们对您的账户进行了检测，结果表明您可能违反了《AI 模型使用准则》。因此，我们已撤销您对 Covey 的访问权限。\n\n如果您需对我们的决定提出申诉，请将您的申诉邮件发送至 \(appealEmail)，我们将对您的账户信息进行重新审核。\n\n（注意，这是您唯一的一次申诉机会，若您后续再次违反我们的使用准则，我们的团队将不再对您的账户进行恢复）"),
            dismissTitle: L10n.text("取消"),
            isAccountSuspension: true,
            retry: nil,
            onDismiss: onDismiss
        )
    }
}
