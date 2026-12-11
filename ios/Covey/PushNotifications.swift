import SwiftUI
import UIKit
import UserNotifications

/// Remote notifications: permission, the APNs device token, and where a tapped notification leads.
@MainActor
final class PushNotifications: ObservableObject {
    static let shared = PushNotifications()

    @Published private(set) var status: UNAuthorizationStatus = .notDetermined
    @Published private(set) var token: String?

    var isAllowed: Bool { [.authorized, .provisional, .ephemeral].contains(status) }

    /// What to send with the device registration: the token while allowed, "" to stop pushes once
    /// the person turns notifications off, nil while nothing is known yet.
    var registrationToken: String? {
        switch status {
        case .denied: ""
        case .notDetermined: nil
        default: token
        }
    }

    /// Store and TestFlight builds use production APNs; builds signed for development use the sandbox.
    static let environment: String = {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<plist"), let end = text.range(of: "</plist>"),
              let plist = try? PropertyListSerialization.propertyList(from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let value = entitlements["aps-environment"] as? String else { return "production" }
        return value == "development" ? "development" : "production"
    }()

    func refresh() async {
        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        if isAllowed { UIApplication.shared.registerForRemoteNotifications() }
    }

    /// Asks once; afterwards only Settings can change the answer.
    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refresh()
    }

    func receive(deviceToken: Data) {
        token = deviceToken.map { String(format: "%02x", $0) }.joined()
    }

    /// Only Covey's own links are opened from a notification.
    static func link(from content: UNNotificationContent) -> URL? {
        let candidates = [content.userInfo["link"] as? String, content.targetContentIdentifier]
        return candidates.compactMap { $0.flatMap(URL.init(string:)) }.first { $0.scheme == "cognitic-tora" }
    }
}

final class CoveyAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Task { await PushNotifications.shared.refresh() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushNotifications.shared.receive(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Without a token Covey simply receives no remote notifications; local ones still work.
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let url = PushNotifications.link(from: response.notification.request.content) else { return }
        // Routed through the app's own URL handling, like any other Covey link.
        await MainActor.run { UIApplication.shared.open(url) }
    }
}

/// "通知" in Settings: shows whether Covey may notify and asks for permission.
struct NotificationSettingsView: View {
    @ObservedObject private var push = PushNotifications.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                LabeledContent(L10n.text("通知"), value: statusText)
                    .accessibilityIdentifier("settings-notification-status")
                switch push.status {
                case .notDetermined:
                    Button(L10n.text("允许通知")) { Task { await push.requestAuthorization() } }
                        .accessibilityIdentifier("settings-notification-allow")
                case .denied:
                    Button(L10n.text("前往系统设置")) {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                default:
                    EmptyView()
                }
            } footer: {
                Text(L10n.text("用于通知节日活动、订阅到期等重要消息，以及分享到 Covey 的内容已就绪。不会用于广告推送。"))
            }
        }
        .navigationTitle(L10n.text("通知"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await push.refresh() }
    }

    private var statusText: String {
        switch push.status {
        case .notDetermined: L10n.text("未设置")
        case .denied: L10n.text("已关闭")
        default: L10n.text("已开启")
        }
    }
}
