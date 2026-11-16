import SwiftUI

struct ChatInputModeSwitch: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Picker(L10n.text("输入模式"), selection: Binding(get: {
            model.isImageWorkspace ? ChatWorkspace.images : .chat
        }, set: { mode in
            ToraHaptics.selection(); Task { await model.setInputMode(mode) }
        })) {
            Text(L10n.text("对话")).tag(ChatWorkspace.chat)
            Text(L10n.text("生图")).tag(ChatWorkspace.images)
        }
        .pickerStyle(.segmented).frame(maxWidth: 230)
        .disabled(model.isCheckingImageQuota || model.isVoiceBusy || model.isImportingAttachments)
        .accessibilityIdentifier("chat-input-mode")
    }
}

struct ImageQuotaLabel: View {
    @EnvironmentObject private var model: AppModel
    var showIcon = false
    var body: some View {
        HStack(spacing: 12) {
            if showIcon { Image(systemName: "photo").font(.system(size: 20)).frame(width: 24) }
            Text(L10n.text("可用生图额度"))
            Spacer(minLength: 8)
            Text(model.imageQuota?.displayAmount ?? "—").monospacedDigit()
                .foregroundStyle(ToraColor.settingsSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("image-generation-quota")
        .task {
            while !Task.isCancelled {
                await model.refreshImageQuota()
                let delay = max(1, model.imageQuota?.secondsUntilReset ?? 60)
                do { try await Task.sleep(for: .seconds(min(86400, delay))) } catch { return }
            }
        }
        .task(id: model.generationID) {
            guard model.isImageWorkspace, let generation = model.generationID else { return }
            while !Task.isCancelled, model.generationID == generation {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await model.refreshImageQuota()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshImageQuota() }
        }
    }
}

struct ImageGenerationWaitingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glowing = false
    var body: some View {
        RoundedRectangle(cornerRadius: 22)
            .fill(ToraColor.card)
            .overlay {
                VStack(spacing: 16) {
                    Image(systemName: "photo.badge.sparkles").font(.system(size: 32, weight: .light))
                        .opacity(glowing ? 1 : 0.35)
                    ProgressView().tint(ToraColor.ink)
                }.foregroundStyle(ToraColor.stone)
            }
            .frame(maxWidth: 420).frame(height: 210)
            .accessibilityLabel(L10n.text("正在生成图片…"))
            .accessibilityIdentifier("image-generation-waiting")
            .onAppear {
                guard !reduceMotion else { glowing = true; return }
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { glowing = true }
            }
    }
}
