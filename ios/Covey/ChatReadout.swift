import SwiftUI
import AVFoundation
import CryptoKit
import NaturalLanguage

@MainActor
final class ChatReadoutController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var messageID: UUID?
    @Published private(set) var loading = false
    private let systemSpeaker = AVSpeechSynthesizer()
    private var systemUtterance: AVSpeechUtterance?
    override init() { super.init(); systemSpeaker.delegate = self }
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var request: UUID?
    private var work: Task<Void, Never>?
    private var ownsAudioSession = false
    private var queuedBuffers = 0
    private var inputFinished = false
    private var receivedAudio: Data?
    private let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>(); cache.countLimit = 3; cache.totalCostLimit = 16 * 1024 * 1024; return cache
    }()

    func toggle(_ message: ChatMessage, model: AppModel) {
        CoveyHaptics.tap()
        if messageID == message.id { stop(); return }
        play(message, model: model)
    }

    func play(_ message: ChatMessage, model: AppModel) {
        guard model.canUseAccount, !model.isGenerating, !model.isVoiceBusy, message.status == .complete,
              message.finishReason != "content_filter",
              model.conversation?.messages.contains(where: { $0.id == message.id && $0.text == message.text && $0.replyVersionID == message.replyVersionID }) == true else { return }
        stop()
        if model.speechOutputProvider == .system {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio); try session.setActive(true); ownsAudioSession = true
                let plain = (try? AttributedString(markdown: message.text)).map { String($0.characters) } ?? message.text
                let utterance = AVSpeechUtterance(string: plain)
                let recognizer = NLLanguageRecognizer(); recognizer.processString(plain)
                let language = recognizer.dominantLanguage?.rawValue ?? L10n.locale.identifier
                utterance.voice = (model.systemVoiceID.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: model.systemVoiceID)) ?? AVSpeechSynthesisVoice(language: language)
                systemUtterance = utterance; messageID = message.id; loading = false; request = UUID()
                systemSpeaker.speak(utterance)
            } catch { model.show(error); stop() }
            return
        }
        let id = UUID(); request = id; messageID = message.id; loading = true
        let digest = SHA256.hash(data: Data(message.text.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let voice = model.readoutVoice
        let parts = [model.owner, String(model.identityGeneration), voice.rawValue, message.replyVersionID.uuidString, hash]
        let key = parts.joined(separator: "|") as NSString
        work = Task { @MainActor [weak self, weak model] in
            guard let self, let model else { return }
            do {
                if let saved = self.cache.object(forKey: key) {
                    let data = saved as Data
                    for start in stride(from: 0, to: data.count, by: 16384) {
                        try Task.checkCancellation()
                        try self.queue(data.subdata(in: start..<min(start + 16384, data.count)), request: id)
                        await Task.yield()
                    }
                } else {
                    self.receivedAudio = Data()
                    try await model.streamSpeechAudio(for: message, voice: voice) { [weak self] data in
                        guard let self, self.request == id else { throw CancellationError() }
                        if let count = self.receivedAudio?.count {
                            if count + data.count <= 8 * 1024 * 1024 { self.receivedAudio?.append(data) }
                            else { self.receivedAudio = nil }
                        }
                        try self.queue(data, request: id)
                    }
                    if let audio = self.receivedAudio, self.request == id {
                        self.cache.setObject(audio as NSData, forKey: key, cost: audio.count)
                    }
                    self.receivedAudio = nil
                }
                guard self.request == id else { return }
                self.inputFinished = true
                self.finishIfDrained()
            } catch {
                guard self.request == id else { return }
                self.stop()
                model.show(error)
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard utterance === systemUtterance else { return }; stop()
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard utterance === systemUtterance else { return }; stop()
    }

    private func queue(_ data: Data, request id: UUID) throws {
        guard request == id, data.count > 0, data.count % 2 == 0 else { throw CancellationError() }
        if engine == nil {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try audio.setActive(true); ownsAudioSession = true
            let engine = AVAudioEngine(), player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!)
            engine.prepare(); try engine.start(); player.play()
            self.engine = engine; self.player = player
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
        let frames = data.count / 2
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0], let player else { throw ChatError.invalidResponse(L10n.text("无法播放合成语音。")) }
        buffer.frameLength = AVAudioFrameCount(frames)
        data.withUnsafeBytes { bytes in
            for index in 0..<frames {
                let sample = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                samples[index] = Float(sample) / 32768
            }
        }
        queuedBuffers += 1; loading = false
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.queuedBuffers = max(0, self.queuedBuffers - 1)
                self.finishIfDrained()
            }
        }
    }

    private func finishIfDrained() { if inputFinished && queuedBuffers == 0 { stop() } }

    func stop() {
        request = nil; work?.cancel(); work = nil
        systemUtterance = nil; systemSpeaker.stopSpeaking(at: .immediate)
        player?.stop(); engine?.stop(); player = nil; engine = nil
        queuedBuffers = 0; inputFinished = false; receivedAudio = nil
        messageID = nil; loading = false
        if ownsAudioSession { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        ownsAudioSession = false
    }

    func invalidate() { stop(); cache.removeAllObjects() }
}

struct ChatReadoutButton: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var controller: ChatReadoutController
    let message: ChatMessage
    var body: some View {
        Button { controller.toggle(message, model: model) } label: {
            Group {
                if controller.messageID == message.id && controller.loading { ProgressView().controlSize(.mini) }
                else { Image(systemName: controller.messageID == message.id ? "stop.circle" : "speaker.wave.2") }
            }
            .font(.system(size: 15)).foregroundStyle(CoveyColor.stone)
            .frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isVoiceBusy || model.isGenerating)
        .accessibilityLabel(controller.messageID == message.id ? L10n.text("停止朗读") : L10n.text("朗读回答"))
        .accessibilityIdentifier(controller.messageID == message.id ? (controller.loading ? "reply-audio-loading" : "reply-audio-playing") : "reply-audio-idle")
    }
}
