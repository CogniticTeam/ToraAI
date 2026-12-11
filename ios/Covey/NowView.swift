import SwiftUI

struct NowView: View {
    @EnvironmentObject private var model: AppModel
    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 20

    var body: some View {
        VStack(spacing: 20) {
            CoveyMark(size: 36)
                .foregroundStyle(CoveyColor.brand)
                .frame(width: 44, height: 44)
            VStack(spacing: 10) {
                Text(model.activeAgent?.name ?? L10n.text("相逢于此，畅叙所思"))
                    .accessibilityIdentifier("chat-welcome-title")
                    .font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(CoveyColor.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if model.canUseAccount, model.selectedModel == nil, !model.isRefreshingModels {
                    Button(model.isSpecialEdition ? L10n.text("重试连接") : L10n.text("选择模型")) {
                        if model.isSpecialEdition { Task { await model.refreshAccount() } }
                        else { model.sheet = .settings }
                    }
                    .font(.footnote).buttonStyle(.bordered)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }
}
