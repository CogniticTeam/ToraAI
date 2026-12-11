import SwiftUI

@main
struct CoveyApp: App {
    @UIApplicationDelegateAdaptor(CoveyAppDelegate.self) private var appDelegate
    @StateObject private var model: AppModel

    init() {
        let model = AppModel(regionalRouting: true)
        model.generationLifecycle = IOSGenerationLifecycle()
        model.conversationSync = CloudKitConversationSync.shared
        _model = StateObject(wrappedValue: model)
        AppleIntentRouter.shared.bind(model)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onOpenURL { url in
                    if !QQAccountSignIn.handle(url) { GoogleAccountSignIn.handle(url) }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { QQAccountSignIn.handle(url) }
                }
                .tint(CoveyColor.accent)
                .preferredColorScheme(colorScheme)
                .environment(\.locale, L10n.locale)
                .environment(\.layoutDirection, .leftToRight)
                #if DEBUG
                .task {
                    if CommandLine.arguments.contains("--voice-haptic-diagnostic") { await CoveyHaptics.diagnoseVoiceHardware() }
                }
                #endif
        }
    }

    private var colorScheme: ColorScheme? {
        switch model.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
