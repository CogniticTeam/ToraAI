import SwiftUI
import UIKit
import AppIntents

struct AppleIntelligenceSettingsView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        List {
            if model.canUseAccount && model.appleCapabilities.localModel {
                Section(L10n.text("本机处理")) {
                    Label(L10n.text("聊天、智能标题、摘要与待办"), systemImage: "apple.intelligence")
                    Text(L10n.text("首次回答完成后自动为未改名的会话生成标题；输入区的 Apple 智能菜单可整理内容和润色草稿。"))
                        .font(.footnote).foregroundStyle(ToraColor.stone)
                }
                Section(L10n.text("Siri 与快捷指令")) {
                    SiriTipView(intent: NewToraConversationIntent())
                    ShortcutsLink()
                    Text(L10n.text("支持新建对话、打开当前身份的会话、接收选中文字为草稿。发送前仍由你确认；退出或设备不支持时，指令不会读取会话或调用模型。"))
                        .font(.footnote).foregroundStyle(ToraColor.stone)
                }
            }
            if model.canUseAccount && model.supportsWritingTools {
                Section(L10n.text("写作工具")) { Text(L10n.text("选中输入框中的文字，可以使用系统写作工具纠错、改写或调整语气。")) }
            }
            if model.canUseAccount && model.supportsImageGeneration {
                Section(L10n.text("生成配图")) { Text(L10n.text("输入区 Apple 智能菜单中的“生成配图”会打开 Image Playground，生成的图片保存在当前身份的本机聊天中。")) }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(L10n.text("Apple 智能"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AppleAssistanceResultView: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ScrollView {
            if let result = model.appleResult, result.owner == model.owner, model.canUseAccount, model.appleCapabilities.localModel {
                VStack(alignment: .leading, spacing: 20) {
                    Text(result.text)
                        .font(.body)
                        .foregroundStyle(ToraColor.ink)
                        .textSelection(.enabled)
                        .writingToolsBehavior(model.supportsWritingTools ? .complete : .disabled)
                    HStack(spacing: 16) {
                        Button(L10n.text("复制结果"), systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = result.text
                            ToraHaptics.success()
                        }
                        if result.task == .rewrite {
                            Button(L10n.text("替换草稿")) { ToraHaptics.tap(); model.applyAppleRewrite() }
                                .disabled(result.originalDraft != model.draft)
                        }
                    }
                    .frame(minHeight: 44)
                    Text(L10n.text("由 Apple 本机模型生成。请核对内容后使用。"))
                        .font(.footnote)
                        .foregroundStyle(ToraColor.stone)
                    if result.task == .rewrite && result.originalDraft != model.draft {
                        Text(L10n.text("草稿已经改变，可以复制此结果；不会覆盖新的输入。"))
                            .font(.footnote)
                            .foregroundStyle(ToraColor.stone)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            }
        }
        .navigationTitle(model.appleResult?.task.title ?? L10n.text("Apple 智能"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GeneratedChatImageView: View {
    @EnvironmentObject private var model: AppModel
    var id: UUID
    @State private var image: UIImage?
    @State private var failed = false
    @State private var showsViewer = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 480, maxHeight: 420, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel(L10n.text("生成的图片"))
                    .onTapGesture { ToraHaptics.tap(); showsViewer = true }
                    .accessibilityAction { showsViewer = true }
            } else if failed {
                Label(L10n.text("无法读取此设备保存的配图"), systemImage: "photo.badge.exclamationmark")
                    .font(.footnote)
                    .foregroundStyle(ToraColor.stone)
            } else { ProgressView().frame(minHeight: 100) }
        }
        .task(id: model.owner + id.uuidString) {
            image = nil
            failed = false
            let owner = model.owner
            do {
                let bytes = try await model.generatedImageData(id)
                try Task.checkCancellation()
                guard owner == model.owner, model.canUseAccount else { return }
                guard let value = UIImage(data: bytes) else { failed = true; return }
                image = value
            } catch { if owner == model.owner, !Task.isCancelled { failed = true } }
        }
        .onChange(of: model.owner) { _, _ in image = nil }
        .fullScreenCover(isPresented: $showsViewer) {
            ChatImageViewer(initial: .generated(id))
        }
    }
}
