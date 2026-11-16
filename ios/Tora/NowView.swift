import SwiftUI

struct NowView: View {
    @EnvironmentObject private var model: AppModel
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 20

    var body: some View {
        VStack(spacing: 20) {
            ToraMark(size: 36)
                .foregroundStyle(ToraColor.brand)
                .frame(width: 44, height: 44)
            VStack(spacing: 10) {
                Text(L10n.text("相逢于此，畅叙所思"))
                    .accessibilityIdentifier("chat-welcome-title")
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(ToraColor.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if model.selectedModel == nil {
                    Text(model.isRefreshingModels ? L10n.text("正在读取可用模型…") : L10n.text("选择下方模型，即可开始聊天"))
                        .font(.footnote)
                        .foregroundStyle(ToraColor.stone)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ChatInputModeSwitch()
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }
}
