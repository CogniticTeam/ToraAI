// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ToraChatCore",
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [.library(name: "ToraChatCore", targets: ["ToraChatCore"])],
    targets: [
        .target(
            name: "ToraChatCore",
            path: "Tora",
            exclude: ["ThinkingPresentation.swift", "ComposerControls.swift", "AccountDataViews.swift", "SubscriptionQuotaView.swift", "AppStoreSubscriptions.swift", "SubscriptionCelebrationView.swift", "CloudKitConversationSync.swift", "CloudSyncSettingsView.swift", "IOSGenerationLifecycle.swift", "NativeSpeechRecorder.swift", "VoiceSettingsView.swift", "ConversationTransferViews.swift", "ContentSharing.swift", "PrivacyInfo.xcprivacy", "MobileFeatureViews.swift", "ChatImageViewer.swift", "UserMessageActions.swift", "AppleAccountSignIn.swift", "GoogleAccountSignIn.swift", "QQAccountSignIn.swift", "LoginProviderButton.swift", "GitHubAccountSignIn.swift", "GuestChatView.swift", "ComposerVoiceGesture.swift", "SidebarMotion.swift", "ReplyFeedbackView.swift", "ReplySourcesView.swift", "Assets.xcassets", "ChatView.swift", "NowView.swift", "RootView.swift", "SessionsView.swift", "SidebarSearchView.swift", "Sheets.swift", "Theme.swift", "ToraApp.swift", "SettingsView.swift", "AuthenticationView.swift", "VerificationView.swift", "WindowGeometryReader.swift", "SidebarPanGesture.swift", "KeyboardDismissRegion.swift", "AppleIntents.swift", "AppleIntelligenceViews.swift", "MobileVoiceInput.swift", "MediaUploadViews.swift", "ModelBrandIcon.swift", "ChatReadout.swift", "ChatTextInput.swift", "ChatScrollBridge.swift", "Resources"],
            sources: ["ChatTypes.swift", "AppModel.swift", "Services"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "ToraChatCoreTests",
            dependencies: ["ToraChatCore"],
            path: "Tests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
