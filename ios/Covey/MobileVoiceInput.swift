import SwiftUI
import AVFoundation

@MainActor
protocol MobileAudioRecording: AnyObject {
    var recording: Bool { get }
    var preparing: Bool { get }
    var level: Double { get }
    var elapsed: Double { get }
    var completed: ((URL) -> Void)? { get set }
    var failed: ((String) -> Void)? { get set }
    var transcriptionCompleted: ((String) -> Void)? { get set }
    var partialTranscript: ((String) -> Void)? { get set }
    func requestPermission() async -> Bool
    func start() async
    func stop()
    func cancel()
}

extension MobileAudioRecording {
    var transcriptionCompleted: ((String) -> Void)? { get { nil } set {} }
    var partialTranscript: ((String) -> Void)? { get { nil } set {} }
}

@MainActor
final class MobileAudioRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate, MobileAudioRecording {
    @Published private(set) var recording = false
    @Published private(set) var preparing = false
    @Published private(set) var level: Double = 0
    @Published private(set) var elapsed: Double = 0
    var completed: ((URL) -> Void)?
    var failed: ((String) -> Void)?
    private var recorder: AVAudioRecorder?
    private var file: URL?
    private var meter: Task<Void, Never>?
    private var operation: UUID?
    private var originalInputGain: Float?

    func requestPermission() async -> Bool { await AVAudioApplication.requestRecordPermission() }

    func start() async {
        let request = UUID()
        operation = request
        preparing = true
        let granted = await AVAudioApplication.requestRecordPermission()
        guard operation == request else { return }
        guard granted else { cancel(); failed?(L10n.text("请在系统设置中允许 Covey 使用麦克风后重试。")); return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
            try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try session.setActive(true)
            if session.isInputGainSettable {
                originalInputGain = session.inputGain
                try? session.setInputGain(max(session.inputGain, 0.8))
            }
            let url = FileManager.default.temporaryDirectory.appending(path: "tora-voice-" + UUID().uuidString + ".wav")
            file = url
            let value = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
            recorder = value
            value.delegate = self
            value.isMeteringEnabled = true
            guard value.record(forDuration: 28) else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            preparing = false
            recording = true
            CoveyHaptics.prepareVoice()
            elapsed = 0
            meter = Task { @MainActor in
                while !Task.isCancelled && operation == request && recording {
                    value.updateMeters()
                    let measured = VoiceAmplitude.normalized(decibels: Double(value.averagePower(forChannel: 0)))
                    level += (measured - level) * (measured > level ? 0.65 : 0.25)
                    elapsed = value.currentTime
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
                }
            }
        } catch { cancel(); failed?(L10n.text("无法开始录音，请检查麦克风是否被占用后重试。")) }
    }

    func stop() {
        guard recording else { return }
        recording = false
        meter?.cancel()
        meter = nil
        recorder?.stop()
    }

    func cancel() {
        operation = nil
        preparing = false
        recording = false
        meter?.cancel()
        meter = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        level = 0
        deactivateMicrophoneIfIdle()
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let id = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in self?.finish(recorderID: id, successfully: flag) }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let id = ObjectIdentifier(recorder)
        Task { @MainActor [weak self] in self?.finish(recorderID: id, successfully: false) }
    }

    private func finish(recorderID: ObjectIdentifier, successfully flag: Bool) {
        guard let recorder, ObjectIdentifier(recorder) == recorderID, operation != nil, let file else { return }
        self.file = nil
        self.recorder = nil
        self.operation = nil
        recording = false
        preparing = false
        meter?.cancel()
        meter = nil
        level = 0
        if flag && elapsed >= 0.2 {
            completed?(file)
            // Let the upload task start before potentially blocking audio-session teardown.
            Task(priority: .utility) { @MainActor [weak self] in self?.deactivateMicrophoneIfIdle() }
        } else {
            deactivateMicrophoneIfIdle()
            try? FileManager.default.removeItem(at: file); failed?(L10n.text("录音过短或未完成，请重试。"))
        }
    }

    private func deactivateMicrophoneIfIdle() {
        guard operation == nil, recorder == nil else { return }
        let session = AVAudioSession.sharedInstance()
        let gain = originalInputGain; originalInputGain = nil
        guard session.category == .record else { return }
        if let gain, session.isInputGainSettable { try? session.setInputGain(gain) }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}

struct MobileRecorderFactory {
    var make: @MainActor () -> any MobileAudioRecording = { MobileAudioRecorder() }
}
private struct MobileRecorderFactoryKey: EnvironmentKey {
    static let defaultValue = MobileRecorderFactory()
}
extension EnvironmentValues {
    var mobileRecorderFactory: MobileRecorderFactory {
        get { self[MobileRecorderFactoryKey.self] }
        set { self[MobileRecorderFactoryKey.self] = newValue }
    }
}

@MainActor
final class MobileVoiceController: ObservableObject {
    @Published private(set) var modeEnabled = false
    @Published private(set) var permissionReady = false
    @Published private(set) var phase = VoiceHoldState.idle
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var level: Double = 0
    @Published private(set) var waveformSamples: [Double] = []
    private(set) var waveformTime = CACurrentMediaTime()
    static let waveformInterval = 0.045
    private var recorder: (any MobileAudioRecording)?
    private var context: VoiceInputContext?
    private var recordedFile: URL?
    private var recordedTranscript: String?
    private var sendsWhenReady = true
    private var work: Task<Void, Never>?
    private var meter: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var modeEpoch = UUID()
    var isCapturing: Bool { phase.isCapturing }

    func configure(_ factory: MobileRecorderFactory, replace: Bool = false) {
        if replace { recorder?.cancel(); recorder = nil }
        if recorder == nil { recorder = factory.make() }
        CoveyHaptics.prepareVoice()
    }

    func toggleMode(model: AppModel) {
        if model.isVoiceBusy { cancel(model: model); return }
        CoveyHaptics.prepareVoice()
        CoveyHaptics.tap()
        modeEnabled.toggle()
        modeEpoch = UUID()
        permissionTask?.cancel()
        guard modeEnabled, let recorder else { return }
        permissionReady = false
        let epoch = modeEpoch
        permissionTask = Task { @MainActor [weak self, weak model] in
            let allowed = await recorder.requestPermission()
            guard let self, let model, !Task.isCancelled, epoch == self.modeEpoch, self.modeEnabled else { return }
            self.permissionReady = allowed
            if allowed { CoveyHaptics.prepareVoice() }
            if !allowed { self.modeEnabled = false; model.showError() }
        }
    }

    func begin(model: AppModel, fromEditor: Bool = false, sendWhenReady: Bool = true, willStart: () -> Void = {}) {
        guard (fromEditor || (modeEnabled && permissionReady)), phase == .idle, let recorder,
              model.canBeginVoiceInput else { return }
        // Respond to recognition before model snapshots, publishers, keyboard
        // dismissal or microphone work can occupy the main thread.
        CoveyHaptics.voicePulse()
        guard let request = model.beginVoiceInput() else { return }
        willStart()
        sendsWhenReady = sendWhenReady
        context = request
        phase.begin()
        elapsed = 0
        level = 0
        waveformSamples.removeAll(keepingCapacity: true)
        recorder.transcriptionCompleted = { [weak self, weak model] text in
            guard let self, let model, self.context?.id == request.id, model.voiceRequestID == request.id else { return }
            self.recordedTranscript = text
            if self.phase == .finishing { self.submit(model: model, request: request) }
        }
        recorder.partialTranscript = { [weak model] text in
            guard let model, model.voiceRequestID == request.id else { return }
            model.voicePartialTranscript = text
        }
        recorder.completed = { [weak self, weak model] url in
            guard let self, let model, self.context?.id == request.id, model.voiceRequestID == request.id else {
                try? FileManager.default.removeItem(at: url); return
            }
            self.recordedFile = url
            if self.phase == .finishing { self.submit(model: model, request: request) }
        }
        recorder.failed = { [weak self, weak model] _ in
            guard let self, let model, self.context?.id == request.id, model.voiceRequestID == request.id else { return }
            self.cancel(model: model, feedback: self.phase.isCapturing)
            model.showError()
        }
        work = Task { @MainActor [weak self, weak model] in
            guard let self, let model, self.phase.isCapturing, model.voiceRequestID == request.id, !Task.isCancelled else { return }
            if !self.permissionReady {
                let allowed = await recorder.requestPermission()
                guard !Task.isCancelled, self.phase.isCapturing, self.context?.id == request.id, model.voiceRequestID == request.id else { return }
                self.permissionReady = allowed
                if !allowed {
                    self.cancel(model: model)
                    model.showError()
                    return
                }
            }
            await recorder.start()
        }
        meter = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.phase.isCapturing {
                self.elapsed = recorder.elapsed
                self.level = max(0, min(1, recorder.level))
                self.waveformTime = CACurrentMediaTime()
                self.waveformSamples.append(self.level)
                if self.waveformSamples.count > 200 { self.waveformSamples.removeFirst() }
                do { try await Task.sleep(for: .seconds(Self.waveformInterval)) } catch { break }
            }
        }
    }

    func drag(vertical: Double) {
        var next = phase
        next.drag(vertical: vertical)
        if next != phase && next.isCapturing && phase.isCapturing { CoveyHaptics.voicePulse() }
        if next != phase { phase = next }
    }

    func release(model: AppModel, sendWhenReady: Bool? = nil) {
        if let sendWhenReady { sendsWhenReady = sendWhenReady }
        var next = phase
        let result = next.release()
        if result != .ignore { CoveyHaptics.voicePulse() }
        if next != phase { phase = next }
        switch result {
        case .ignore: return
        case .cancel: cancel(model: model, feedback: false)
        case .submit:
            meter?.cancel()
            guard let context else { cancel(model: model, feedback: false); return }
            if recordedFile != nil || recordedTranscript != nil { submit(model: model, request: context) }
            else if recorder?.recording == true { recorder?.stop() }
            else { cancel(model: model, feedback: false) }
        }
    }

    private func submit(model: AppModel, request: VoiceInputContext) {
        if let text = recordedTranscript {
            recordedTranscript = nil; model.submitLocalVoiceInput(text, context: request, sendWhenReady: sendsWhenReady); return
        }
        guard let url = recordedFile else { return }
        recordedFile = nil
        model.submitVoiceInput(wav: url, context: request, sendWhenReady: sendsWhenReady)
    }

    func synchronize(requestID: UUID?) { if context != nil, requestID != context?.id { resetCapture() } }

    func cancel(model: AppModel, leaveMode: Bool = false, feedback: Bool = true) {
        if feedback && (context != nil || model.isVoiceBusy) { CoveyHaptics.voicePulse() }
        if let context, context.id == model.voiceRequestID { model.cancelVoiceInput() }
        resetCapture()
        if leaveMode {
            modeEnabled = false; permissionReady = false; modeEpoch = UUID(); permissionTask?.cancel()
        }
    }

    private func resetCapture() {
        let ownsRecording = context != nil || recorder?.recording == true || recorder?.preparing == true
        guard ownsRecording || phase != .idle || work != nil || meter != nil || recordedFile != nil else { return }
        work?.cancel(); meter?.cancel()
        if ownsRecording { recorder?.cancel() }
        work = nil; meter = nil; context = nil; phase = .idle
        level = 0
        if let recordedFile { try? FileManager.default.removeItem(at: recordedFile) }
        recordedFile = nil; recordedTranscript = nil
    }
}

struct MobileVoiceInput: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var controller: MobileVoiceController
    var onModeChange: (Bool) -> Void

    var body: some View {
        Button {
            controller.toggleMode(model: model)
            onModeChange(controller.modeEnabled)
        } label: {
            Group {
                if model.isVoiceBusy { Image(systemName: "xmark") }
                else { Image(systemName: controller.modeEnabled ? "keyboard" : "waveform") }
            }
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(CoveyColor.ink)
            .frame(width: 36, height: 36)
            .background(CoveyColor.mist.opacity(0.7), in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canUseAccount || (!model.isVoiceBusy && (model.isGenerating || model.isAppleBusy || model.isImportingAttachments)))
        .accessibilityLabel(model.isVoiceBusy ? L10n.text("取消语音输入") : controller.modeEnabled ? L10n.text("切换键盘输入") : L10n.text("语音输入"))
        .accessibilityHint(L10n.text("切换到按住说话，松手后转写并发送，上滑取消"))
    }
}

struct HoldToSpeakInput: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.isEnabled) private var isEnabled
    @ObservedObject var controller: MobileVoiceController
    var onBegin: () -> Void = {}

    var body: some View {
        NativeHoldToSpeakInput(
            title: model.isVoiceBusy && !controller.isCapturing ? L10n.text("正在转写…") : !controller.permissionReady ? L10n.text("正在准备麦克风…") : L10n.text("按住说话"),
            enabled: isEnabled && model.canUseAccount && controller.permissionReady &&
                (controller.isCapturing || (!model.isVoiceBusy && !model.isGenerating && !model.isAppleBusy && !model.isImportingAttachments)),
            began: { controller.begin(model: model, willStart: onBegin) },
            moved: { controller.drag(vertical: $0) },
            ended: { controller.release(model: model) },
            cancelled: { controller.cancel(model: model) },
            activated: {
                if controller.isCapturing { controller.release(model: model) }
                else { controller.begin(model: model, willStart: onBegin) }
            })
            .frame(maxWidth: .infinity, minHeight: 52)
    }
}

struct AttachmentVoiceHold: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.isEnabled) private var isEnabled
    @ObservedObject var controller: MobileVoiceController
    var onBegin: () -> Void
    var body: some View {
        NativeHoldToSpeakInput(
            title: L10n.text("按住说话"),
            enabled: isEnabled && model.canUseAccount && !model.isGenerating && !model.isAppleBusy && !model.isImportingAttachments,
            began: {
                if model.isVoiceBusy && !controller.isCapturing { controller.cancel(model: model) }
                else { controller.begin(model: model, fromEditor: true, willStart: onBegin) }
            },
            moved: { controller.drag(vertical: $0) },
            ended: { controller.release(model: model) },
            cancelled: { controller.cancel(model: model) },
            activated: {
                if controller.isCapturing { controller.release(model: model) }
                else if model.isVoiceBusy { controller.cancel(model: model) }
                else { controller.begin(model: model, fromEditor: true, willStart: onBegin) }
            },
            compact: true, symbolName: model.isVoiceBusy && !controller.isCapturing ? "xmark" : "waveform"
        )
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
}

private struct NativeHoldToSpeakInput: UIViewRepresentable {
    let title: String
    let enabled: Bool
    var began: () -> Void
    var moved: (Double) -> Void
    var ended: () -> Void
    var cancelled: () -> Void
    var activated: () -> Void
    var compact = false
    var symbolName = "waveform"

    func makeUIView(context: Context) -> VoiceHoldControl { VoiceHoldControl() }
    func updateUIView(_ view: VoiceHoldControl, context: Context) {
        view.accessibilityLabel = compact && symbolName == "xmark" ? L10n.text("取消语音输入") : L10n.text("按住说话")
        view.accessibilityIdentifier = compact ? "attachment-voice-hold" : "hold-to-speak-input"
        view.compact = compact
        view.symbol.image = UIImage(systemName: symbolName)
        view.accessibilityHint = L10n.text("按住录音，松手发送，上滑取消。使用旁白时双击开始，再次双击结束。")
        view.accessibilityCustomActions?.first?.name = L10n.text("取消录音")
        if view.label.text != title {
            view.label.text = title
            view.invalidateIntrinsicContentSize()
        }
        if view.isEnabled != enabled { view.isEnabled = enabled }
        view.began = began; view.moved = moved; view.ended = ended
        view.cancelled = cancelled; view.activated = activated
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: VoiceHoldControl, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return CGSize(width: width, height: compact ? 44 : max(52, uiView.label.font.lineHeight + 30))
    }
    static func dismantleUIView(_ view: VoiceHoldControl, coordinator: ()) { view.cancelHold() }
}

/// Native touch-down avoids the SwiftUI drag recognizer's negotiation delay.
final class VoiceHoldControl: UIControl {
    let label = UILabel()
    let symbol = UIImageView()
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            label.isHidden = compact; symbol.isHidden = !compact
            invalidateIntrinsicContentSize(); setNeedsLayout()
        }
    }
    var began: () -> Void = {}
    var moved: (Double) -> Void = { _ in }
    var ended: () -> Void = {}
    var cancelled: () -> Void = {}
    var activated: () -> Void = {}
    private var origin: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.textColor = .label
        label.isUserInteractionEnabled = false
        addSubview(label)
        symbol.contentMode = .scaleAspectFit
        symbol.tintColor = .label
        symbol.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        symbol.isHidden = true
        addSubview(symbol)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = L10n.text("按住说话")
        accessibilityIdentifier = "hold-to-speak-input"
        accessibilityHint = L10n.text("按住录音，松手发送，上滑取消。使用旁白时双击开始，再次双击结束。")
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: L10n.text("取消录音"), target: self, selector: #selector(cancelAccessibilityRecording))]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: compact ? 44 : max(52, label.intrinsicContentSize.height + 30)) }
    override func layoutSubviews() { super.layoutSubviews(); label.frame = bounds; symbol.frame = bounds.insetBy(dx: 11, dy: 11) }
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { CoveyHaptics.prepareVoice() } }
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isEnabled else { return false }
        origin = touch.location(in: window)
        began()
        return true
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        if let origin { moved(Double(touch.location(in: window).y - origin.y)) }
        return true
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        guard let start = origin else { return }
        if let touch { moved(Double(touch.location(in: window).y - start.y)) }
        origin = nil
        ended()
    }
    override func cancelTracking(with event: UIEvent?) { cancelHold() }
    func cancelHold() { guard origin != nil else { return }; origin = nil; cancelled() }
    override func accessibilityActivate() -> Bool { guard isEnabled else { return false }; activated(); return true }
    @objc private func cancelAccessibilityRecording() -> Bool { cancelled(); return true }
}

struct VoiceRecordingOverlay: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var controller: MobileVoiceController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let cancelling = controller.phase == .cancelling
            VStack(spacing: 40) {
                Text(cancelling ? L10n.text("松开取消") : controller.elapsed >= 27.8 ? L10n.text("已达 28 秒，松手发送") : L10n.text("松手发送，上滑取消"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(cancelling ? Color.red : CoveyColor.ink.opacity(0.7))
                VoiceSoundWaves(level: controller.level, reduceMotion: reduceMotion, cancelling: cancelling)
                    .frame(maxWidth: 320)
                    .frame(height: 60)
                if !model.voicePartialTranscript.isEmpty {
                    Text(model.voicePartialTranscript).font(.callout).multilineTextAlignment(.center)
                        .lineLimit(3).frame(maxWidth: 440).padding(.horizontal, 20)
                }
            }
            .foregroundStyle(CoveyColor.ink)
            .frame(maxWidth: .infinity)
            .frame(height: min(geometry.size.height * 0.5, 340))
            .background {
                ZStack {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: CoveyColor.paper, location: 0.2), .init(color: CoveyColor.voiceRecording, location: 1)], startPoint: .top, endPoint: .bottom)
                    if cancelling {
                        LinearGradient(colors: [.clear, .red.opacity(0.3)], startPoint: .top, endPoint: .bottom)
                    }
                }
                    .ignoresSafeArea(edges: .bottom)
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(cancelling ? L10n.text("松开取消录音") : L10n.text("正在录音，松手发送，上滑取消"))
            .accessibilityValue(controller.elapsed >= 27.8 ? L10n.text("已达 28 秒，松手发送") : L10n.text("已录音 \(Int(controller.elapsed)) 秒"))
        }
        .ignoresSafeArea(.all, edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityIdentifier("voice-recording-overlay")
    }
}

/// Fixed, mirrored bars respond to live volume around the center, without scrolling history.
private struct VoiceSoundWaves: View {
    let level: Double
    let reduceMotion: Bool
    let cancelling: Bool
    private let barCount = 48

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<barCount, id: \.self) { index in
                let distance = abs(Double(index) - Double(barCount - 1) / 2) / (Double(barCount) / 2)
                let envelope = pow(max(0, 1 - distance), 0.7)
                let shape = 0.35 + 0.65 * pow(cos(distance * .pi * 6), 2)
                Capsule()
                    .fill(cancelling ? Color.red : CoveyColor.ink.opacity(0.8))
                    .frame(width: 2, height: 4 + pow(level, 0.75) * envelope * shape * 52)
            }
        }
        .frame(height: 60)
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .white, location: 0.18),
                .init(color: .white, location: 0.82), .init(color: .clear, location: 1)
            ], startPoint: .leading, endPoint: .trailing)
        }
        .animation(reduceMotion ? nil : .linear(duration: 0.04), value: level)
        .accessibilityHidden(true)
        .accessibilityIdentifier("voice-sound-waves")
    }
}

struct VoiceRecordingAppearanceKey: PreferenceKey {
    static let defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        if let next = nextValue() { value = next }
    }
}
