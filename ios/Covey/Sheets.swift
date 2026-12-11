import SwiftUI

struct SheetHost: View {
    @EnvironmentObject private var model: AppModel
    @State private var panelBusy = false
    @State private var confirmationOwnsTrailing = false
    var sheet: AppSheet

    var body: some View {
        NavigationStack {
            destination
                .coveyPanel()
                .toolbar {
                    if (sheet == .settings || sheet == .subscription) && sheet.showsRootClose(confirmationOwnsTrailing: confirmationOwnsTrailing) {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(L10n.text("关闭"), systemImage: "xmark", action: close)
                                .labelStyle(.iconOnly)
                                .disabled(panelBusy || model.isStopping || model.isSigningOut)
                                .accessibilityIdentifier("panel-close")
                        }
                    } else if sheet.showsRootClose(confirmationOwnsTrailing: confirmationOwnsTrailing) {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: close) {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(ChromeButtonStyle())
                            .disabled(panelBusy || model.isStopping || model.isSigningOut)
                            .accessibilityLabel(L10n.text("关闭"))
                            .accessibilityIdentifier("panel-close")
                        }
                        .sharedBackgroundVisibility(.hidden)
                    }
                }
        }
        .coveyFeedback()
        .workspaceSidebar(enabled: !panelBusy && !confirmationOwnsTrailing, sheet: sheet)
        .onPreferenceChange(CoveyPanelBusyKey.self) { panelBusy = $0 }
        .onPreferenceChange(CoveyPanelConfirmationKey.self) { confirmationOwnsTrailing = $0 }
        .interactiveDismissDisabled(panelBusy || model.isStopping || model.isSigningOut)
        .background(CoveyColor.paper.ignoresSafeArea())
    }

    private func close() {
        CoveyHaptics.tap()
        model.sheet = nil
    }

    @ViewBuilder
    private var destination: some View {
        switch sheet {
        case .history: SessionsView()
        case .models: ModelSelectionView()
        case .settings: SettingsView()
        case .subscription: SubscriptionQuotaView(opensOffers: true)
        case .login: AuthenticationView()
        case .verification: TrialVerificationView()
        case .appleResult: AppleAssistanceResultView()
        case .agents: MobileAgentsView()
        }
    }
}

private struct ModelSelectionView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choosingID: String?
    @State private var choiceRequest: UUID?
    @State private var choosingTask: Task<Void, Never>?
    @State private var refreshTask: Task<Void, Never>?
    @State private var pageOwner: String?
    @State private var isVisible = false
    @State private var showsChatGPTManagement = false

    private var availableModels: [ChatModel] { model.models }

    var body: some View {
        List {

            thinkingControls
            if let notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(CoveyColor.stone)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))
            }
            if availableModels.isEmpty {
                if model.isRefreshingModels {
                    ProgressView(L10n.text("正在读取模型…"))
                        .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.text("暂无可用模型"))
                            .font(.subheadline.weight(.medium))
                        Text(L10n.text("刷新账号目录，或在模型管理中添加自定义模型。"))
                            .font(.footnote)
                            .foregroundStyle(CoveyColor.stone)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 20)
                }
            } else {
                ForEach(availableModels) { option in modelRow(option) }
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("model-selection-list")
        .environment(\.defaultMinListRowHeight, 52)
        .listRowSeparatorTint(CoveyColor.line.opacity(0.45))
        .scrollContentBackground(.hidden)
        .contentMargins(.vertical, 8, for: .scrollContent)
        .frame(maxWidth: CoveyLayout.contentWidth)
        .frame(maxWidth: .infinity)
        .navigationTitle(L10n.text("全部模型"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Button(L10n.text("刷新全部模型"), systemImage: "arrow.clockwise", action: refreshAccount)
                        .disabled(accountActionUnavailable || model.isRefreshingModels)
                    Button(L10n.text("管理模型"), systemImage: "slider.horizontal.3") {
                        CoveyHaptics.tap()
                        model.sheet = .settings
                    }
                    .disabled(!canManageModels)
                    if model.hasManageableChatGPTAccount {
                        Button(L10n.text("管理 ChatGPT 账户"), systemImage: "person.crop.circle.badge.checkmark") {
                            CoveyHaptics.tap()
                            showsChatGPTManagement = true
                        }
                        .disabled(!canManageModels)
                    }
                    if model.needsVerification {
                        Button(L10n.text("完成账号验证"), systemImage: "checkmark.shield") {
                            CoveyHaptics.tap()
                            model.sheet = .verification
                        }
                        .disabled(accountActionUnavailable)
                    }
                    if !canUseAccount {
                        Button(L10n.text("重新登录 Covey"), systemImage: "person.crop.circle") {
                            CoveyHaptics.tap()
                            model.sheet = .login
                        }
                        .disabled(accountActionUnavailable)
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(CoveyColor.ink)
                        .frame(width: 44, height: 44)
                }
                .simultaneousGesture(TapGesture().onEnded { CoveyHaptics.tap() })
                .accessibilityLabel(L10n.text("模型操作"))
            }
        }
        .navigationDestination(isPresented: $showsChatGPTManagement) {
            ChatGPTAccountSettingsView()
        }
        .preference(key: CoveyPanelBusyKey.self, value: choosingID != nil)
        .interactiveDismissDisabled(choosingID != nil)
        .animation(CoveyMotion.page(reduceMotion: reduceMotion), value: choosingID)
        .onAppear {
            isVisible = true
            if pageOwner == nil { pageOwner = model.owner }
        }
        .onDisappear {
            isVisible = false
            cancelTasks()
        }
        .onChange(of: model.owner) { _, _ in cancelTasks() }
        .onChange(of: model.canUseAccount) { _, allowed in if !allowed { cancelTasks() } }
        .onChange(of: model.chatGPTStatus?.needsReauth == true || (model.conversation != nil && model.selectedModel == nil), initial: true) { _, unavailable in
            if unavailable, canUseAccount { model.showError() }
        }
        .task(id: model.owner) {
            guard canUseAccount else { return }
            await model.refreshChatGPTStatus()
        }
    }

    private var notice: String? {
        if model.isGenerating { return L10n.text("请先停止当前回答，再切换模型。") }
        if !canUseAccount { return L10n.text("请先登录 Covey 并确认账号连接。") }
        if model.needsVerification { return L10n.text("使用官方模型前需完成账号验证，可从模型操作菜单继续。") }
        return nil
    }

    @ViewBuilder
    private var thinkingControls: some View {
        if let selected = model.selectedModel, !selected.efforts.isEmpty {
            Group {
                if selected.supportsThinkingToggle || selected.efforts.contains("none") {
                    ModelSelectionRow {
                        Image(systemName: "brain.head.profile").font(.system(size: 22))
                    } content: {
                        Text(L10n.text("思考模式")).font(.body)
                    } accessory: {
                        Toggle("", isOn: Binding(get: {
                            selected.supportsThinkingToggle ? model.thinkingEnabled : model.reasoningEffort != "none"
                        }, set: { value in
                            CoveyHaptics.selection()
                            Task { if canUseAccount { await model.setThinkingEnabled(value) } }
                        }))
                        .labelsHidden()
                        .tint(colorScheme == .dark ? Color.green : CoveyColor.ink)
                        .accessibilityLabel(L10n.text("思考模式"))
                    }
                    .modelPickerListRow()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("model-picker-thinking-mode")
                }
                if selected.supportsThinkingToggle ? model.thinkingEnabled : model.reasoningEffort != "none" {
                    ModelSelectionRow {
                        Image(systemName: "atom").font(.system(size: 22))
                    } content: {
                        Text(L10n.text("思考强度")).font(.body)
                    } accessory: {
                        SettingsMenuPicker(selection: Binding(get: {
                            model.reasoningEffort ?? selected.efforts.first(where: { $0 != "none" }) ?? ""
                        }, set: { effort in
                            CoveyHaptics.selection()
                            Task { if canUseAccount { await model.chooseEffort(effort) } }
                        }), accessibilityName: L10n.text("思考强度，\(model.reasoningEffort.map(effortTitle) ?? L10n.text("未选择"))")) {
                            ForEach(selected.efforts.filter { $0 != "none" }, id: \.self) { effort in
                                Text(effortTitle(effort)).tag(effort)
                            }
                        }
                    }
                    .modelPickerListRow()
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("model-picker-thinking-strength")
                }
            }
            .disabled(!canUseAccount || model.isGenerating || model.isVoiceBusy || choosingID != nil)
        }
    }

    private func effortTitle(_ effort: String) -> String {
        ["none": L10n.runtime("thinking.off"), "minimal": L10n.text("最少"), "low": L10n.text("低"), "medium": L10n.text("中"), "high": L10n.text("高"), "xhigh": L10n.text("很高"), "max": L10n.text("最高")][effort] ?? effort
    }

    private var canUseAccount: Bool {
        model.canUseAccount && (pageOwner == nil || pageOwner == model.owner)
    }

    private var accountActionUnavailable: Bool {
        model.isGenerating || model.isStopping || model.isBootstrapping || model.isSigningOut || choosingID != nil
    }

    private var canManageModels: Bool {
        canUseAccount && !model.isStopping && !model.isBootstrapping && !model.isSigningOut && choosingID == nil
    }

    private func canChoose(_ option: ChatModel) -> Bool {
        guard canUseAccount, option.allowed, !accountActionUnavailable else { return false }
        if option.source == .official { return !model.needsVerification }
        if option.source == .chatGPT { return model.chatGPTStatus?.connected == true && model.chatGPTStatus?.needsReauth != true }
        if option.source == .appleLocal { return model.appleCapabilities.localModel }
        if option.source == .appleCloud { return model.appleCapabilities.cloudModel }
        return true
    }

    private func modelRow(_ option: ChatModel) -> some View {
        Button { choose(option) } label: {
            ModelSelectionRow {
                ModelBrandIcon(model: option, size: 24)
                    .foregroundStyle(CoveyColor.ink)
            } content: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(option.name)
                            .font(.body)
                            .foregroundStyle(CoveyColor.ink)
                            .lineLimit(2)
                        Text(option.source.selectionLabel)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(CoveyColor.stone)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(CoveyColor.mist.opacity(0.65), in: Capsule())
                            .fixedSize()
                    }
                    if !option.allowed || (option.source == .official && model.needsVerification) {
                        Text(option.source == .custom ? L10n.text("已停用") : model.needsVerification && option.source == .official ? L10n.text("需完成账号验证") : L10n.text("当前账号不可用"))
                            .font(.footnote)
                            .foregroundStyle(CoveyColor.stone)
                    }
                }
            } accessory: {
                if choosingID == option.id {
                    ProgressView()
                } else if model.selectedModel?.id == option.id {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(CoveyColor.ink)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .modelPickerListRow()
        .disabled(!canChoose(option))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.selectedModel?.id == option.id ? .isSelected : [])
        .accessibilityValue(model.selectedModel?.id == option.id ? L10n.text("已选择") : canChoose(option) ? "" : L10n.text("不可用"))
    }

    private func choose(_ option: ChatModel) {
        guard isVisible, canChoose(option), let owner = pageOwner, owner == model.owner else { return }
        let request = UUID()
        choiceRequest = request
        choosingID = option.id
        CoveyHaptics.selection()
        choosingTask = Task { @MainActor in
            defer {
                if choiceRequest == request { choiceRequest = nil; choosingID = nil; choosingTask = nil }
            }
            guard !Task.isCancelled, isVisible, canUseAccount, owner == model.owner, choiceRequest == request else { return }
            await model.chooseModel(option)
        }
    }

    private func refreshAccount() {
        guard !accountActionUnavailable, !model.isRefreshingModels else { return }
        CoveyHaptics.tap()
        let owner = model.owner
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            guard !Task.isCancelled, isVisible, owner == model.owner else { return }
            await model.refreshAccount()
        }
    }

    private func cancelTasks() {
        choiceRequest = nil
        choosingTask?.cancel()
        choosingTask = nil
        choosingID = nil
        refreshTask?.cancel()
        refreshTask = nil
    }
}

private struct ModelSelectionRow<Icon: View, Content: View, Accessory: View>: View {
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var content: () -> Content
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            icon()
                .foregroundStyle(CoveyColor.ink)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            content().frame(maxWidth: .infinity, alignment: .leading)
            accessory()
        }
        .foregroundStyle(CoveyColor.ink)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

private extension View {
    func modelPickerListRow() -> some View {
        listRowBackground(CoveyColor.sheet)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
    }
}
