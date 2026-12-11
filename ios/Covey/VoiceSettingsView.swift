import SwiftUI
import Speech
import AVFoundation
import UIKit

struct VoiceSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var assets = NativeSpeechAssets.shared
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Form {
            Section(L10n.text("语音识别")) {
                if assets.supported {
                    if typeSize.isAccessibilitySize { inputPicker.pickerStyle(.menu) }
                    else { inputPicker.pickerStyle(.segmented) }
                } else {
                    LabeledContent(L10n.text("识别服务"), value: "DeepSeek")
                }
                if model.speechInputProvider == .onDevice {
                    Picker(L10n.text("识别语言"), selection: $model.speechLocale) {
                        ForEach(assets.locales, id: \.identifier) { locale in
                            Text(L10n.locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                        }
                    }
                    .disabled(assets.preparing)
                    if assets.preparing { ProgressView(L10n.text("正在准备本地语音资源…")) }
                    else if !model.localSpeechReady {
                        Button(L10n.text("准备语音资源")) { Task { await prepare() } }
                    } else { Label(L10n.text("可离线识别"), systemImage: "checkmark.circle") }
                }
            }
            Section(L10n.text("朗读")) {
                Picker(L10n.text("朗读服务"), selection: $model.speechOutputProvider) {
                    ForEach(SpeechOutputProvider.allCases) { item in Text(item.title).tag(item) }
                }
                if model.speechOutputProvider == .deepSeek {
                    Picker(L10n.text("朗读音色"), selection: $model.readoutVoice) { ForEach(SpeechVoice.allCases) { Text($0.displayName).tag($0) } }
                } else {
                    Picker(L10n.text("朗读音色"), selection: $model.systemVoiceID) {
                        Text(L10n.text("默认音色")).tag("")
                        ForEach(AVSpeechSynthesisVoice.speechVoices(), id: \.identifier) { voice in
                            Text(voice.name + " · " + voice.language + " · " + (voice.gender == .female ? L10n.text("女声") : voice.gender == .male ? L10n.text("男声") : L10n.text("默认音色"))).tag(voice.identifier)
                        }
                    }
                }
            }
        }
        .navigationTitle(L10n.text("语音设置"))
        .task {
            await assets.loadLocales()
            if !assets.locales.contains(where: { $0.identifier == model.speechLocale }), let match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: model.speechLocale)) { model.speechLocale = match.identifier }
        }
        .onChange(of: model.speechInputProvider) { _, value in if value == .onDevice { Task { await prepare() } } }
        .onChange(of: model.speechLocale) { _, _ in model.localSpeechReady = false; if model.speechInputProvider == .onDevice { Task { await prepare() } } }
    }
    private var inputPicker: some View {
        Picker(L10n.text("识别服务"), selection: $model.speechInputProvider) {
            Text("DeepSeek").tag(SpeechInputProvider.deepSeek)
            Text(L10n.text("本地识别")).tag(SpeechInputProvider.onDevice)
        }
    }

    private func prepare() async {
        await assets.prepare(locale: model.speechLocale)
        model.localSpeechReady = assets.readyLocale == model.speechLocale
        if assets.error != nil { model.showError() }
    }
}
