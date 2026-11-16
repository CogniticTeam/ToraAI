import SwiftUI
import UIKit
import CoreHaptics
import QuartzCore
import OSLog

@MainActor
enum ToraHaptics {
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

enum ToraVoiceInteraction {
    static let holdDuration: TimeInterval = 0.10
}

enum ToraMotion {
    static func page(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.9)
    }
}

enum ToraColor {
    static let paper = paired(0xFFFFFF, 0x101010)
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
    static let settingsSecondary = paired(0x969696, 0xA5A5A5)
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
            .foregroundStyle(ToraColor.ink)
            .frame(maxWidth: fill ? .infinity : nil)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 32)
            .glassEffect(.regular.tint(ToraColor.accent.opacity(0.12)).interactive(), in: Capsule())
            .clipShape(Capsule())
            .frame(minHeight: 44)
            .contentShape([.interaction, .contextMenuPreview], Capsule())
    }
}

extension View {
    func toraComposerPicker(fill: Bool = false) -> some View { modifier(ComposerPicker(fill: fill)) }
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

private struct AdaptivePanelSizing: PresentationSizing {
    let usesForm: Bool

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        if usesForm {
            return FormPresentationSizing.form.proposedSize(for: root, context: context)
        }
        return PagePresentationSizing.page.proposedSize(for: root, context: context)
    }
}

private struct AdaptivePanelModifier: ViewModifier {
    @Environment(\.appWindowLayout) private var windowLayout
    var idealWidth: CGFloat
    var idealHeight: CGFloat
    var compactDetents: Set<PresentationDetent>

    func body(content: Content) -> some View {
        content
            .frame(idealWidth: idealWidth, idealHeight: idealHeight)
            .presentationSizing(AdaptivePanelSizing(usesForm: windowLayout.usesFormPresentation))
            .presentationDetents(windowLayout.usesFormPresentation ? [.height(idealHeight)] : compactDetents)
            .presentationBackground(ToraColor.sheet)
            .presentationCornerRadius(32)
            .presentationDragIndicator(.hidden)
    }
}

struct ToraPanelConfirmationKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

struct ToraPanelBusyKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

enum ToraLayout {
    static let pageInset: CGFloat = 22
    static let contentWidth: CGFloat = 680
    static let composerWidth: CGFloat = 760
    static let messageSpacing: CGFloat = 30
}

struct ToraMark: View {
    var size: CGFloat = 22

    var body: some View {
        Image("ToraMark")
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
            .foregroundStyle(isEnabled ? ToraColor.accentForeground : ToraColor.stone)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(isEnabled ? ToraColor.accent : ToraColor.mist, in: Capsule())
            .opacity(configuration.isPressed ? 0.86 : 1)
    }
}

struct MistButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(isEnabled ? ToraColor.ink : ToraColor.stone)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(ToraColor.paper, in: Capsule())
            .overlay { Capsule().stroke(ToraColor.line, lineWidth: 1) }
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct MonochromeButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(ToraColor.authPrimaryText)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(ToraColor.authPrimary, in: Capsule())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
    }
}

struct ChromeButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(ToraColor.ink)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .glassEffect(.regular.interactive(), in: Circle())
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.65 : 1)
    }
}

private struct ToraFeedback: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRetryingStorage = false

    var body: some View {
        Group {
            if let notice = model.feedbackNotice {
                ToraFeedbackCard(notice: notice, isRetryingStorage: $isRetryingStorage)
                    .id(notice.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.22), value: model.feedbackNotice?.id)
    }
}

private struct ToraFeedbackCard: View {
    let notice: AppFeedbackNotice
    @Binding var isRetryingStorage: Bool
    @State private var appeared = false
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        Group {
            VStack(spacing: 10) {
                VStack(spacing: 10) {
                    if notice.kind == .storage {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .font(.title3)
                            .accessibilityHidden(true)
                        Text(L10n.text("聊天记录未保存")).font(.subheadline.weight(.semibold))
                    }
                    Text(notice.message)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
                .onTapGesture { ToraHaptics.tap(); model.dismissFeedback(notice.id) }
                if notice.kind == .storage {
                    Button {
                        ToraHaptics.tap()
                        isRetryingStorage = true
                        model.dismissFeedback(notice.id)
                        Task {
                            await model.retryStorage()
                            isRetryingStorage = false
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if isRetryingStorage { ProgressView().controlSize(.small) }
                            Text(L10n.text("重试保存"))
                        }
                        .font(.footnote.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(isRetryingStorage || model.isGenerating)
                }
            }
            .foregroundStyle(ToraColor.ink)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 340)
            .glassEffect(.regular.tint(ToraColor.paper.opacity(0.6)), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.1), radius: 16, y: 4)
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("app-feedback-toast")
            .accessibilityAction(named: L10n.text("关闭提示")) { ToraHaptics.tap(); model.dismissFeedback(notice.id) }
            .opacity(appeared ? 1 : 0)
            .onAppear { withAnimation(.easeInOut(duration: reduceMotion ? 0.12 : 0.22)) { appeared = true } }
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
    func toraScreen() -> some View {
        background(ToraColor.paper)
            .foregroundStyle(ToraColor.ink)
            .toolbarBackground(ToraColor.paper, for: .navigationBar)
    }

    func toraPanel() -> some View {
        background(ToraColor.sheet)
            .foregroundStyle(ToraColor.ink)
            .toolbarBackground(ToraColor.sheet, for: .navigationBar)
    }

    func adaptivePanel(idealWidth: CGFloat = 600, idealHeight: CGFloat = 720,
                       compactDetents: Set<PresentationDetent> = [.large]) -> some View {
        modifier(AdaptivePanelModifier(idealWidth: idealWidth, idealHeight: idealHeight, compactDetents: compactDetents))
    }

    func toraFeedback(isActive: Bool = true) -> some View {
        overlay {
            GeometryReader { geometry in
                if isActive {
                    ToraFeedback()
                        .frame(maxWidth: .infinity, alignment: .top)
                        .padding(.top, max(56, geometry.size.height * 0.21))
                }
            }
        }
    }
}
