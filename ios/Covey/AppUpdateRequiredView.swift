import SwiftUI
import UIKit

/// Holds the forced-update decision for the whole app. Checked at launch and each time the app
/// returns to the foreground; a failed check never blocks (offline people keep using the app).
@MainActor
final class AppUpdateGate: ObservableObject {
    static let shared = AppUpdateGate()

    @Published private(set) var requirement: AppUpdateRequirement?
    private var lastDecision: Date?
    private var running = false
    private static let recheckInterval: TimeInterval = 5 * 60

    func check(serviceBases: [String], force: Bool = false) async {
        guard !running else { return }
        #if DEBUG
        if CommandLine.arguments.contains("--app-update-fixture") {
            requirement = AppUpdateRequirement(installedVersion: "1.1", requiredVersion: "1.2", message: nil,
                                               storeURL: AppUpdateRule.storeURL(trackID: nil))
            return
        }
        #endif
        if !force, requirement == nil, let lastDecision, Date().timeIntervalSince(lastDecision) < Self.recheckInterval { return }
        running = true
        defer { running = false }
        switch await AppUpdateChecker(serviceBases: serviceBases).check() {
        case let .decided(result):
            lastDecision = Date()
            if requirement != result { requirement = result }
        case .unknown:
            break
        }
    }

    /// Official services to ask, the active one first. China proxies forward /mobile/ unchanged.
    static func serviceBases(active: String) -> [String] {
        var bases: [String] = []
        if CoveyServiceEdition.isOfficialOrigin(active) { bases.append(active) }
        bases += [CoveyServiceEdition.defaultOrigin, CoveyServiceEdition.global.origin, CoveyServiceEdition.chinaWebsiteBase]
        return bases
    }
}

/// Puts the update screen in its own window above every sheet, alert and the keyboard, so nothing
/// in the app can be reached until a newer build is installed.
struct AppUpdateWindowAnchor: UIViewRepresentable {
    let requirement: AppUpdateRequirement?

    func makeUIView(context: Context) -> AnchorView { AnchorView() }
    func updateUIView(_ view: AnchorView, context: Context) { view.requirement = requirement }
    static func dismantleUIView(_ view: AnchorView, coordinator: ()) { view.requirement = nil }

    final class AnchorView: UIView {
        private var overlay: UIWindow?
        var requirement: AppUpdateRequirement? { didSet { if oldValue != requirement { refresh() } } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            refresh()
        }

        private func refresh() {
            guard let requirement, let scene = window?.windowScene else {
                overlay?.isHidden = true
                overlay = nil
                return
            }
            let root = AppUpdateRequiredView(requirement: requirement)
            if let host = overlay?.rootViewController as? BlockingHost {
                host.rootView = root
                return
            }
            window?.endEditing(true)
            let host = BlockingHost(rootView: root)
            host.view.backgroundColor = .clear
            let overlay = UIWindow(windowScene: scene)
            overlay.windowLevel = .alert + 1000
            overlay.rootViewController = host
            overlay.overrideUserInterfaceStyle = window?.overrideUserInterfaceStyle ?? .unspecified
            overlay.makeKeyAndVisible()
            self.overlay = overlay
            UIAccessibility.post(notification: .screenChanged, argument: host.view)
        }
    }
}

/// The overlay becomes the key window, so app code that presents on the key window (error
/// alerts, sheets) would land on top of the update page. Nothing may cover it: drop those.
final class BlockingHost: UIHostingController<AppUpdateRequiredView> {
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        completion?()
    }
}

struct AppUpdateRequiredView: View {
    let requirement: AppUpdateRequirement
    @Environment(\.openURL) private var openURL

    private var detail: String {
        if let message = requirement.message { return message }
        if let version = requirement.requiredVersion {
            return L10n.text("当前版本 \(requirement.installedVersion) 已停止使用。请前往 App Store 更新到 \(version) 或更高版本后继续使用 Covey。")
        }
        return L10n.text("当前版本已停止使用。请前往 App Store 更新到最新版本后继续使用 Covey。")
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 18) {
                    CoveyMark(size: 44)
                        .foregroundStyle(CoveyColor.brand)
                        .accessibilityHidden(true)
                    Text(L10n.text("请更新 Covey"))
                        .font(.title.weight(.semibold))
                        .foregroundStyle(CoveyColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(detail)
                        .font(.body)
                        .foregroundStyle(CoveyColor.stone)
                    Button(L10n.text("前往 App Store 更新")) { openURL(requirement.storeURL) }
                        .buttonStyle(InkButtonStyle())
                        .frame(maxWidth: 340)
                        .padding(.top, 8)
                        .accessibilityIdentifier("app-update-open-store")
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(CoveyColor.paper.ignoresSafeArea())
        .environment(\.locale, L10n.locale)
        .accessibilityIdentifier("app-update-required")
        .accessibilityAddTraits(.isModal)
    }
}
