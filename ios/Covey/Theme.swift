import SwiftUI
import UIKit
import CoreHaptics
import QuartzCore
import OSLog

@MainActor
enum CoveyHaptics {
    private static let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private static let impact = UIImpactFeedbackGenerator(style: .soft)
    private static let picker = UISelectionFeedbackGenerator()
    private static let notification = UINotificationFeedbackGenerator()
    private static let voiceImpact = UIImpactFeedbackGenerator(style: .heavy)
    private static let voiceDriver = VoiceHapticController(hardware: VoiceCoreHaptics())
    private static var voiceWanted = false
    private static var voiceWarmupScheduled = false
    private static var lastFeedback: CFTimeInterval = 0

    static func tap() {
        guard shouldPlay() else { return }
        impact.prepare()
        impact.impactOccurred()
    }

    static func selection() {
        guard shouldPlay() else { return }
        picker.prepare()
        picker.selectionChanged()
    }

    static func success() {
        guard shouldPlay() else { return }
        notification.notificationOccurred(.success)
    }

    static func warning() {
        guard shouldPlay() else { return }
        notification.notificationOccurred(.warning)
    }

    static func prepareVoice() {
        guard supported else { return }
        voiceImpact.prepare()
        voiceWanted = true
        guard !voiceWarmupScheduled, voiceDriver.state == .idle else { return }
        voiceWarmupScheduled = true
        Task { @MainActor in
            voiceWarmupScheduled = false
            guard voiceWanted else { return }
            voiceDriver.prepare()
        }
    }

    static func suspendVoice() {
        guard supported else { return }
        voiceWanted = false
        voiceDriver.suspend()
    }

    static func voicePulse() {
        guard supported else { return }
        // Play an already-warm hardware pattern directly. UIKit's impact path is
        // only a fallback; do not hold a pulse until an asynchronous start finishes.
        if !voiceDriver.pulse() { voiceImpact.impactOccurred(intensity: 1.0) }
        voiceImpact.prepare()
        if voiceDriver.state == .idle { prepareVoice() }
    }

    #if DEBUG
    /// Explicit device diagnostic: two haptic pulses, no microphone or messages.
    static func diagnoseVoiceHardware() async {
        guard supported else { print("VOICE_HAPTIC_DIAGNOSTIC unsupported"); return }
        let deadline = CACurrentMediaTime() + 6
        while voiceDriver.state != .ready && CACurrentMediaTime() < deadline {
            prepareVoice()
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard voiceDriver.state == .ready else { print("VOICE_HAPTIC_DIAGNOSTIC not_ready"); return }
        let first = CACurrentMediaTime()
        let firstPlayed = voiceDriver.pulse()
        print("VOICE_HAPTIC_DIAGNOSTIC first played=\(firstPlayed) submit_ms=\((CACurrentMediaTime() - first) * 1000)")
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        let wasReady = voiceDriver.state == .ready
        let second = CACurrentMediaTime()
        let secondPlayed = voiceDriver.pulse()
        print("VOICE_HAPTIC_DIAGNOSTIC idle5s ready=\(wasReady) played=\(secondPlayed) submit_ms=\((CACurrentMediaTime() - second) * 1000)")
    }
    #endif

    private static func shouldPlay() -> Bool {
        guard supported else { return false }
        let now = CACurrentMediaTime()
        guard now - lastFeedback >= 0.06 else { return false }
        lastFeedback = now
        return true
    }
}

/// Kept warm while chat is in the foreground; recording has already enabled
/// haptics through AVAudioSession. No sound events or microphone work run here.
@MainActor
private final class VoiceCoreHaptics: VoiceHapticHardware {
    var invalidated: (() -> Void)?
    private var engine: CHHapticEngine?
    private var player: (any CHHapticPatternPlayer)?
    private var generation = UUID()
    private let logger = Logger(subsystem: "com.cogniticteam.tora", category: "VoiceHapticHardware")

    func prepare(completion: @escaping @MainActor (Bool) -> Void) {
        guard UIApplication.shared.applicationState == .active else { completion(false); return }
        let request = UUID(); generation = request
        do {
            let current: CHHapticEngine
            if let engine { current = engine }
            else {
                current = try CHHapticEngine()
                current.playsHapticsOnly = true
                current.isAutoShutdownEnabled = false
                engine = current
                current.resetHandler = { [weak self, weak current] in
                    Task { @MainActor in
                        guard let self, let current, self.engine === current else { return }
                        self.generation = UUID(); self.player = nil; self.invalidated?()
                    }
                }
                current.stoppedHandler = { [weak self, weak current] reason in
                    Task { @MainActor in
                        guard let self, let current, self.engine === current else { return }
                        self.generation = UUID(); self.player = nil
                        self.logger.debug("engine_stopped reason=\(reason.rawValue, privacy: .public)")
                        self.invalidated?()
                    }
                }
            }
            current.start { [weak self, weak current] error in
                Task { @MainActor in
                    guard let self, let current, self.engine === current, self.generation == request else { completion(false); return }
                    guard error == nil else {
                        self.logger.error("engine_start_failed"); completion(false); return
                    }
                    do {
                        let event = CHHapticEvent(eventType: .hapticTransient, parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.45)
                        ], relativeTime: 0)
                        let pattern = try CHHapticPattern(events: [event], parameters: [])
                        self.player = try current.makePlayer(with: pattern)
                        self.logger.notice("engine_ready haptics_only=true")
                        completion(true)
                    } catch { self.player = nil; self.logger.error("player_prepare_failed"); completion(false) }
                }
            }
        } catch { logger.error("engine_create_failed"); completion(false) }
    }

    func play() throws {
        guard let player else { throw CocoaError(.featureUnsupported) }
        let began = CACurrentMediaTime()
        do { try player.start(atTime: CHHapticTimeImmediate) }
        catch { self.player = nil; logger.error("pulse_failed"); throw error }
        logger.debug("pulse_submitted api_ms=\((CACurrentMediaTime() - began) * 1000, privacy: .public)")
    }

    func suspend() {
        generation = UUID(); player = nil
        let previous = engine; engine = nil
        previous?.resetHandler = {}; previous?.stoppedHandler = { _ in }
        previous?.stop(completionHandler: nil)
    }
}

enum CoveyVoiceInteraction {
    static let holdDuration: TimeInterval = 0.10
}

enum CoveyMotion {
    static func page(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.9)
    }
}

enum CoveyColor {
    static let paper = paired(0xFFFFFF, 0x101010)
    static let chatCanvas = paired(0xFCFCFC, 0x101010)
    static let controlInk = paired(0x000000, 0xFFFFFF)
    static let controlFace = paired(0xFFFFFF, 0x111111)
    static let inputHint = paired(0x8D8D8D, 0xA1A1A1)
    static let authSecondary = paired(0x5D5D5D, 0xB6B6B6)
    static let guestBubble = paired(0xEEF2FF, 0x242C4B)
    static let guestText = paired(0x2E4ACE, 0xC2CDFF)
    static let sheet = paired(0xF5F5F5, 0x1F1F1F)
    static let ink = paired(0x1C1C1C, 0xF5F5F5)
    static let card = paired(0xF0F0F0, 0x2B2B2B)
    static let mist = paired(0xE5E5E5, 0x383838)
    static let voiceRecording = paired(0xD2D2D2, 0x202020)
    static let line = paired(0xDADADA, 0x444444)
    static let chrome = paired(0xEEEEEE, 0x303030)
    static let stone = paired(0x666666, 0xA5A5A5)
    static let faint = stone
    static let userBubble = paired(0xEEEEEE, 0x2D2D2D)
    static let composer = paired(0xF2F2F2, 0x2B2B2B)
    static let settingsBackground = paired(0xF7F7F7, 0x111111)
    static let settingsCard = paired(0xFFFFFF, 0x222222)
    static let settingsSeparator = paired(0xEAEAEA, 0x343434)
    static let settingsSecondary = paired(0x60636C, 0xB1B1B5)
    static let settingsPlanSurface = paired(0xEDF0FA, 0x22293A)
    static let settingsPlanInk = paired(0x333E66, 0xD3DBFF)
    static let signInProviderSurface = paired(0xF5F5F6, 0x242425)
    static let danger = paired(0x333333, 0xE8E8E8)
    static let accent = paired(0x1C1C1C, 0xF5F5F5)
    static let accentForeground = paired(0xFFFFFF, 0x141414)
    static let accentText = ink
    static let brand = ink
    static let authPrimary = paired(0x1C1C1C, 0xFFFFFF)
    static let authPrimaryText = paired(0xFFFFFF, 0x141414)

    private static func paired(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

private struct ComposerPicker: ViewModifier {
    var fill: Bool
    func body(content: Content) -> some View {
        content
            .font(.footnote.weight(.medium))
            .foregroundStyle(CoveyColor.ink)
            .frame(maxWidth: fill ? .infinity : nil)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 32)
            .glassEffect(.regular.tint(CoveyColor.accent.opacity(0.12)).interactive(), in: Capsule())
            .clipShape(Capsule())
            .frame(minHeight: 44)
            .contentShape([.interaction, .contextMenuPreview], Capsule())
    }
}

struct AIDataSharingView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    let disclosure: AIDataDisclosure

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: "hand.raised.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(CoveyColor.ink)
                        .frame(width: 50, height: 50)
                        .background(CoveyColor.mist, in: RoundedRectangle(cornerRadius: 15))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("第三方 AI 数据授权"))
                            .font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("ai-data-sharing-title")
                        Text(model.aiDataSharingStatus(for: disclosure.recipients))
                            .font(.subheadline)
                            .foregroundStyle(CoveyColor.stone)
                    }
                }

                ForEach(disclosure.providers, id: \.self) { provider in
                    providerCard(provider)
                }

                Link(destination: SettingsLinks.privacy) {
                    Label(L10n.text("隐私政策"), systemImage: "arrow.up.right")
                        .font(.subheadline)
                        .frame(minHeight: 44, alignment: .leading)
                }
            }
            .frame(maxWidth: 536, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                Text(L10n.text("选择“不授权”将撤回已有授权。"))
                    .font(.footnote)
                    .foregroundStyle(CoveyColor.stone)
                    .multilineTextAlignment(.center)
                if typeSize.isAccessibilitySize { VStack(spacing: 8) { actions } }
                else { HStack(spacing: 10) { actions } }
            }
            .frame(maxWidth: 536)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(CoveyColor.paper)
        }
        .navigationBarTitleDisplayMode(.inline)
        .foregroundStyle(CoveyColor.ink)
        .background(CoveyColor.paper.ignoresSafeArea())
    }

    private func providerCard(_ provider: AIDataDisclosure.Provider) -> some View {
        let recipients = disclosure.recipients.filter { $0.provider == provider }
        return VStack(alignment: .leading, spacing: 9) {
            Label(provider.title, systemImage: provider.icon)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(recipients, id: \.id) { recipient in
                Text(recipient.explanation)
                    .font(.subheadline)
                    .foregroundStyle(CoveyColor.stone)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(CoveyColor.card, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder private var actions: some View {
        Button(L10n.text("不授权")) {
            model.resolveAIDataDisclosure(disclosure.id, allowed: false)
        }
        .buttonStyle(MonochromeButtonStyle())
        .accessibilityIdentifier("ai-data-sharing-decline")

        Button(L10n.text("允许共享")) {
            model.resolveAIDataDisclosure(disclosure.id, allowed: true)
        }
        .buttonStyle(InkButtonStyle())
        .accessibilityIdentifier("ai-data-sharing-allow")
    }
}

private struct AIConsentAlert: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let isActive: Bool

    func body(content: Content) -> some View {
        let disclosure = isActive && model.aiDataDisclosure?.presentation == .action ? model.aiDataDisclosure : nil
        let presented = Binding(get: { disclosure != nil }, set: { visible in
            if !visible, let disclosure {
                // Native alerts can write the binding before invoking the selected action.
                Task { @MainActor in model.dismissAIDataDisclosure(disclosure.id) }
            }
        })
        content.alert(L10n.text("允许与第三方 AI 共享数据？"), isPresented: presented, presenting: disclosure) { request in
            Button(L10n.text("允许共享")) { model.resolveAIDataDisclosure(request.id, allowed: true) }
            Button(L10n.text("不授权"), role: .cancel) { model.resolveAIDataDisclosure(request.id, allowed: false) }
        } message: { request in
            Text(request.message)
        }
    }
}

extension View {
    func coveyAIConsentAlert(isActive: Bool = true) -> some View { modifier(AIConsentAlert(isActive: isActive)) }

    func coveyComposerPicker(fill: Bool = false) -> some View { modifier(ComposerPicker(fill: fill)) }
}

private struct AppWindowLayoutKey: EnvironmentKey {
    static let defaultValue = AppWindowLayout(width: 0)
}

extension EnvironmentValues {
    var appWindowLayout: AppWindowLayout {
        get { self[AppWindowLayoutKey.self] }
        set { self[AppWindowLayoutKey.self] = newValue }
    }
}

struct CoveyPanelConfirmationKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

struct CoveyPanelBusyKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

enum CoveyLayout {
    static let pageInset: CGFloat = 22
    static let contentWidth: CGFloat = 680
    static let headerControlSize: CGFloat = 44
    static let headerTopInset: CGFloat = 10
    static let composerWidth: CGFloat = 692
    static let composerBottomInset: CGFloat = 4
    static let messageSpacing: CGFloat = 30
}

struct CoveyMark: View {
    var size: CGFloat = 22

    var body: some View {
        Image("CoveyMark")
            .resizable()
            .renderingMode(.template)
            .scaledToFit()
            .scaleEffect(1.56)
            .frame(width: size, height: size)
            .clipped()
            .accessibilityHidden(true)
    }
}

struct InkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(isEnabled ? CoveyColor.accentForeground : CoveyColor.stone)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(isEnabled ? CoveyColor.accent : CoveyColor.mist, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.86 : 1)
    }
}

struct MistButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(isEnabled ? CoveyColor.ink : CoveyColor.stone)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(CoveyColor.paper, in: Capsule())
            .overlay { Capsule().strokeBorder(CoveyColor.line, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct MonochromeButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(CoveyColor.authPrimaryText)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(CoveyColor.authPrimary, in: Capsule())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}

struct SidebarHeaderButton: View {
    let usesOverlay: Bool
    let title: String
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: usesOverlay ? "line.3.horizontal.decrease" : "sidebar.left")
        }
        .buttonStyle(ChromeButtonStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }
}

struct ChromeButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(CoveyColor.ink)
            .frame(width: CoveyLayout.headerControlSize, height: CoveyLayout.headerControlSize)
            .contentShape(Rectangle())
            .glassEffect(.regular.interactive(), in: Circle())
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.65 : 1)
    }
}

struct CoveyErrorAlertPresenter: UIViewRepresentable {
    @ObservedObject var model: AppModel

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        view.schedulePresentation(for: model)
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) {
        view.cancelPendingPresentation()
    }

    final class Anchor: UIView {
        private weak var sceneWindow: UIWindow?
        private var scheduledID: UUID?
        private var pending: Task<Void, Never>?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { sceneWindow = window }
        }

        func schedulePresentation(for model: AppModel) {
            let id = model.errorNotice?.id
            guard id != scheduledID else { return }
            cancelPendingPresentation()
            scheduledID = id
            guard let id else { return }
            pending = Task { @MainActor [weak self, weak model] in
                while !Task.isCancelled {
                    guard let self, let model, let notice = model.errorNotice, notice.id == id else { return }
                    if let presenter = self.activePresenter {
                        let alert = UIAlertController(
                            title: notice.title ?? L10n.text("我们遇到了一些错误，请稍后再试"),
                            message: notice.message,
                            preferredStyle: .alert
                        )
                        alert.addAction(UIAlertAction(title: notice.dismissTitle ?? L10n.text("关闭"), style: .cancel) { [weak model] _ in
                            model?.dismissError(id)
                        })
                        if notice.retry != nil {
                            alert.addAction(UIAlertAction(title: L10n.text("重试"), style: .default) { [weak model] _ in
                                model?.dismissError(id, retry: true)
                            })
                        }
                        presenter.present(alert, animated: true)
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                }
            }
        }

        func cancelPendingPresentation() {
            pending?.cancel()
            pending = nil
        }

        private var activePresenter: UIViewController? {
            guard let sceneWindow, let scene = sceneWindow.windowScene, scene.activationState == .foregroundActive,
                  var presenter = (scene.keyWindow ?? sceneWindow).rootViewController else { return nil }
            while let next = presenter.presentedViewController {
                guard !(next is UIAlertController), !next.isBeingPresented, !next.isBeingDismissed else { return nil }
                presenter = next
            }
            guard presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed else { return nil }
            return presenter
        }
    }
}

private struct CoveyFeedback: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedNotice: AppFeedbackNotice?
    @State private var isPresented = false
    @State private var isExiting = false

    var body: some View {
        Group {
            if let notice = displayedNotice {
                CoveyFeedbackCard(notice: notice)
                    .id(notice.id)
                    .opacity(isPresented ? 1 : 0)
                    .offset(y: isPresented || reduceMotion ? 0 : -16)
                    .allowsHitTesting(isPresented)
                    .onAppear {
                        guard model.feedbackNotice?.id == notice.id, !isExiting else { return }
                        withAnimation(.easeOut(duration: reduceMotion ? 0.14 : 0.28)) {
                            isPresented = true
                        }
                    }
            }
        }
        .onChange(of: model.feedbackNotice, initial: true) { _, notice in
            guard displayedNotice?.id != notice?.id, !isExiting else { return }
            guard let current = displayedNotice, isPresented else {
                displayedNotice = notice
                return
            }
            isExiting = true
            // Keep the card mounted until SwiftUI finishes drawing the exit.
            withAnimation(.easeInOut(duration: reduceMotion ? 0.16 : 0.34), completionCriteria: .removed) {
                isPresented = false
            } completion: {
                guard displayedNotice?.id == current.id else { return }
                displayedNotice = model.feedbackNotice
                isExiting = false
            }
        }
    }
}

private struct CoveyFeedbackCard: View {
    let notice: AppFeedbackNotice
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorScheme) private var colorScheme

    private var fill: Color {
        colorScheme == .dark ? Color(red: 0.13, green: 0.13, blue: 0.14) : Color(red: 0.96, green: 0.96, blue: 0.97)
    }

    var body: some View {
        Group {
            Text(notice.message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .onTapGesture { CoveyHaptics.tap(); model.dismissFeedback(notice.id) }
            .foregroundStyle(CoveyColor.ink)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 340)
            .background(fill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.1), radius: 16, y: 4)
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("app-feedback-toast")
            .accessibilityAction(named: L10n.text("关闭提示")) { CoveyHaptics.tap(); model.dismissFeedback(notice.id) }
            .task(id: notice.id) {
                let duration = notice.remainingDuration(voiceOver: voiceOver)
                guard duration > 0 else { model.dismissFeedback(notice.id); return }
                UIAccessibility.post(notification: .announcement, argument: notice.message)
                do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                guard !Task.isCancelled else { return }
                model.dismissFeedback(notice.id)
            }
        }
    }
}

extension View {
    func coveyScreen() -> some View {
        background(CoveyColor.paper)
            .foregroundStyle(CoveyColor.ink)
            .toolbarBackground(CoveyColor.paper, for: .navigationBar)
    }

    func coveyPanel() -> some View {
        background(CoveyColor.sheet)
            .foregroundStyle(CoveyColor.ink)
            .toolbarBackground(CoveyColor.sheet, for: .navigationBar)
    }



    func coveyFeedback(isActive: Bool = true) -> some View {
        overlay {
            GeometryReader { geometry in
                if isActive {
                    CoveyFeedback()
                        .frame(maxWidth: .infinity, alignment: .top)
                        .padding(.top, max(56, geometry.size.height * 0.21))
                }
            }
        }
    }
}
