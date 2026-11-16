import SwiftUI

@main
struct ToraApp: App {
    @StateObject private var model: AppModel

    init() {
        let model = AppModel()
        _model = StateObject(wrappedValue: model)
        AppleIntentRouter.shared.bind(model)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .tint(ToraColor.accent)
                .preferredColorScheme(colorScheme)
                .environment(\.locale, L10n.locale)
                .environment(\.layoutDirection, .leftToRight)
                #if DEBUG
                .task {
                    if CommandLine.arguments.contains("--voice-haptic-diagnostic") { await ToraHaptics.diagnoseVoiceHardware() }
                    if CommandLine.arguments.contains("--image-tool-diagnostic") {
                        for _ in 0..<160 {
                            if model.canUseAccount && !model.officialModels.isEmpty { break }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        await model.diagnoseModelImageTools()
                    }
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
