import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isClearingHistory = false

    var body: some View {
        SettingsPage {
            SettingsGroup(L10n.text("账户")) {
                NavigationLink {
                    AccountSettingsView(isClearingHistory: $isClearingHistory)
                } label: {
                    SettingsRow(icon: "person.crop.circle", title: L10n.text("账号管理"),
                                value: model.account?.displayName ?? L10n.text("未登录"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
                SettingsDivider()
                NavigationLink {
                    DataSettingsView(isClearingHistory: $isClearingHistory)
                } label: {
                    SettingsRow(icon: "externaldrive", title: L10n.text("数据管理"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
            }

            SettingsGroup(L10n.text("应用"), footer: model.isGenerating ? L10n.text("回答生成中，可查看模型设置；停止后可修改配置。") : nil) {
                SettingsPickerRow(icon: "circle.lefthalf.filled", title: L10n.text("外观"), selection: $model.appearance, selectionDescription: model.appearance.title) {
                    ForEach(AppAppearance.allCases, id: \.self) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                SettingsDivider()
                NavigationLink {
                    AppLanguageSettingsView()
                } label: {
                    SettingsRow(icon: "globe", title: L10n.text("语言"), value: model.language.nativeName)
                }
                .accessibilityIdentifier("app-language-settings")
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
                SettingsDivider()
                NavigationLink {
                    CustomModelsSettingsView(isClearingHistory: $isClearingHistory)
                } label: {
                    SettingsRow(icon: "cpu", title: L10n.text("模型管理"), value: L10n.text("\(model.customModels.count) 个自定义"))
                }
                .disabled(!model.canUseAccount || model.isStopping || model.isBootstrapping || model.isSigningOut || isClearingHistory)
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
            }

            SettingsGroup {
                ImageQuotaLabel(showIcon: true)
                    .padding(.horizontal, 16).frame(minHeight: 54)
            }

            SettingsGroup(L10n.text("语音")) {
                SettingsPickerRow(icon: "speaker.wave.2", title: L10n.text("朗读音色"), selection: $model.readoutVoice, selectionDescription: model.readoutVoice.title) {
                    ForEach(SpeechVoice.allCases) { voice in Text(voice.title).tag(voice) }
                }
            }

            SettingsGroup(L10n.text("关于")) {
                SettingsRow(icon: "info.circle", title: L10n.text("当前版本"), value: appVersion, showsChevron: false)
                SettingsDivider()
                Link(destination: SettingsLinks.terms) {
                    SettingsRow(icon: "doc.text", title: L10n.text("服务协议"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
                SettingsDivider()
                Link(destination: SettingsLinks.privacy) {
                    SettingsRow(icon: "hand.raised", title: L10n.text("隐私政策"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
            }

            SettingsGroup {
                NavigationLink {
                    AppHelpView()
                } label: {
                    SettingsRow(icon: "questionmark.circle", title: L10n.text("帮助与反馈"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
            }

            if model.account != nil {
                SettingsGroup {
                    SettingsSignOutRow(isUnavailable: mutationsUnavailable)
                }
            }
        }
        .navigationTitle(L10n.text("设置"))
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isClearingHistory || model.isSigningOut)
        .onChange(of: model.appearance) { _, _ in ToraHaptics.selection() }
        .onChange(of: model.readoutVoice) { _, _ in ToraHaptics.selection() }
    }

    private var mutationsUnavailable: Bool {
        model.isGenerating || model.isStopping || model.isBootstrapping || model.isSigningOut || isClearingHistory
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let version, let build { return "\(version) (\(build))" }
        return version ?? build ?? L10n.text("未提供")
    }
}

private struct AppLanguageSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(AppLanguage.allCases) { language in
                    Button {
                        ToraHaptics.selection()
                        model.language = language
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Text(language.nativeName)
                                .foregroundStyle(ToraColor.ink)
                            Spacer(minLength: 12)
                            if model.language == language {
                                Image(systemName: "checkmark").foregroundStyle(ToraColor.ink)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("app-language-" + language.rawValue)
                    .accessibilityAddTraits(model.language == language ? .isSelected : [])
                }
            } footer: {
                Text(L10n.text("更改界面语言不会翻译你的聊天内容。"))
            }
        }
        .settingsList()
        .navigationTitle(L10n.text("语言"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsPickerRow<Selection: Hashable, Choices: View>: View {
    let icon: String
    let title: String
    @Binding var selection: Selection
    let accessibilityName: String?
    let selectionDescription: String?
    private let choices: Choices

    init(icon: String, title: String, selection: Binding<Selection>, accessibilityName: String? = nil, selectionDescription: String? = nil, @ViewBuilder choices: () -> Choices) {
        self.icon = icon
        self.title = title
        self._selection = selection
        self.accessibilityName = accessibilityName
        self.selectionDescription = selectionDescription
        self.choices = choices()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(title).font(.body)
            Spacer(minLength: 12)
            SettingsMenuPicker(selection: $selection, accessibilityName: accessibilityName ?? title, selectionDescription: selectionDescription) { choices }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 54)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-picker-row-" + title)
    }
}

struct SettingsMenuPicker<Selection: Hashable, Choices: View>: View {
    @Binding var selection: Selection
    let accessibilityName: String
    var selectionDescription: String? = nil
    @ViewBuilder var choices: () -> Choices

    var body: some View {
        Group {
            if let selectionDescription { control.accessibilityValue(selectionDescription) }
            else { control }
        }
    }

    private var control: some View {
        Picker("", selection: $selection) { choices() }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(ToraColor.stone)
            .accessibilityLabel(accessibilityName)
            .frame(minWidth: 44, minHeight: 44)
    }
}

private struct AccountSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var isClearingHistory: Bool
    @State private var refreshTask: Task<Void, Never>?
    @StateObject private var appleAuthorization = AppleAccountAuthorization()

    var body: some View {
        SettingsPage {
            if let account = model.account {
                SettingsGroup(L10n.text("个人资料")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(account.displayName)
                            .font(.body.weight(.medium))
                        Text(account.email)
                            .font(.subheadline)
                            .foregroundStyle(ToraColor.stone)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .padding(18)
                }

                SettingsGroup("Apple") {
                    SettingsRow(icon: "apple.logo", title: "Apple", value: model.appleAccountLink?.linked == true ? L10n.text("已连接") : L10n.text("未连接"), showsChevron: false)
                    if model.appleAccountLink?.linked != true {
                        AppleAccountButton(authorization: appleAuthorization, model: model, linking: true, enabled: !mutationsUnavailable)
                            .frame(height: 48).padding(14)
                    }
                }
                .task { await model.refreshAppleAccountLink() }

                SettingsGroup(L10n.text("账号连接"), footer: model.isGenerating ? L10n.text("请先停止当前回答，再更改账号设置。") : nil) {
                    if account.banned == true {
                        SettingsNotice(account.banReason ?? L10n.text("此账号目前不可用。"), isWarning: true)
                        SettingsDivider()
                    } else if !model.sessionVerified && !model.isRefreshingModels {
                        SettingsNotice(L10n.text("尚未确认账号连接。请刷新账号；若登录已过期，请重新登录。"))
                        SettingsDivider()
                        Button { ToraHaptics.tap(); model.sheet = .login } label: {
                            SettingsRow(icon: "person.crop.circle.badge.checkmark", title: L10n.text("重新登录"))
                        }
                        .disabled(mutationsUnavailable)
                        SettingsDivider()
                    }
                    Button {
                        ToraHaptics.tap()
                        let owner = model.owner
                        refreshTask?.cancel()
                        refreshTask = Task { @MainActor in
                            guard !Task.isCancelled, owner == model.owner else { return }
                            await model.refreshAccount()
                        }
                    } label: {
                        SettingsRow(icon: "arrow.clockwise", title: model.isRefreshingModels ? L10n.text("正在刷新…") : L10n.text("刷新账号与官方模型"),
                                    showsChevron: false, isLoading: model.isRefreshingModels)
                    }
                    .disabled(mutationsUnavailable || model.isRefreshingModels)
                    if model.needsVerification {
                        SettingsDivider()
                        Button { ToraHaptics.tap(); model.sheet = .verification } label: {
                            SettingsRow(icon: "checkmark.shield", title: L10n.text("完成账号验证"))
                        }
                        .disabled(mutationsUnavailable)
                    }
                }

                SettingsGroup {
                    SettingsSignOutRow(isUnavailable: mutationsUnavailable)
                }
            } else {
                SettingsGroup(L10n.text("账户")) {
                    SettingsNotice(L10n.text("请先登录 Tora 并确认账号连接，再使用官方、自定义或 ChatGPT 账户模型。"))
                    SettingsDivider()
                    Button { ToraHaptics.tap(); model.sheet = .login } label: {
                        SettingsRow(icon: "person.crop.circle", title: L10n.text("登录 Tora"))
                    }
                    .disabled(mutationsUnavailable)
                }
            }
        }
        .navigationTitle(L10n.text("账号管理"))
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isClearingHistory || model.isSigningOut)
        .onDisappear { refreshTask?.cancel(); refreshTask = nil; appleAuthorization.cancel() }
        .onChange(of: model.owner) { _, _ in refreshTask?.cancel(); refreshTask = nil }
    }

    private var mutationsUnavailable: Bool {
        model.isGenerating || model.isStopping || model.isBootstrapping || model.isSigningOut || isClearingHistory
    }
}

private struct DataSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var isClearingHistory: Bool
    @State private var confirmsClear = false
    @State private var clearOwner: String?
    @State private var isRetryingStorage = false

    var body: some View {
        SettingsPage {
            SettingsGroup(L10n.text("当前身份")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.account?.email ?? L10n.text("未登录身份"))
                        .font(.body)
                    Text(model.serviceURL)
                        .font(.subheadline)
                        .foregroundStyle(ToraColor.stone)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            SettingsGroup(L10n.text("本机聊天记录")) {
                if model.storageError != nil {
                    Button {
                        ToraHaptics.tap()
                        isRetryingStorage = true
                        Task {
                            await model.retryStorage()
                            isRetryingStorage = false
                        }
                    } label: {
                        SettingsRow(icon: "externaldrive.badge.exclamationmark", title: isRetryingStorage ? L10n.text("正在重试保存…") : L10n.text("重试保存"),
                                    showsChevron: false, isLoading: isRetryingStorage)
                    }
                    .disabled(isRetryingStorage || model.isGenerating || isClearingHistory || model.isSigningOut)
                    SettingsDivider()
                }
                Button(role: .destructive) {
                    clearOwner = model.owner
                    confirmsClear = true
                    ToraHaptics.warning()
                } label: {
                    SettingsRow(icon: "trash", title: isClearingHistory ? L10n.text("正在清除…") : L10n.text("清除此设备的聊天记录"),
                                showsChevron: false, isDestructive: true, isLoading: isClearingHistory)
                }
                .disabled(isClearingHistory || model.isSigningOut || model.isBootstrapping)
            }
        }
        .navigationTitle(L10n.text("数据管理"))
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isClearingHistory || model.isSigningOut)
        .preference(key: ToraPanelBusyKey.self, value: isClearingHistory)
        .onChange(of: model.owner) { _, _ in
            confirmsClear = false
            clearOwner = nil
        }
        .confirmationDialog(L10n.text("清除聊天记录？"), isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(L10n.text("清除聊天记录"), role: .destructive) {
                guard let owner = clearOwner, owner == model.owner else { return }
                ToraHaptics.tap()
                isClearingHistory = true
                Task {
                    guard owner == model.owner else { isClearingHistory = false; return }
                    await model.clearHistory()
                    isClearingHistory = false
                }
            }
            Button(L10n.text("取消"), role: .cancel) { ToraHaptics.tap() }
        } message: {
            Text(L10n.text("将永久清除当前身份在此服务下的本机聊天记录，无法撤销。\(model.isGenerating ? L10n.text("正在生成的回答也会停止。") : "")"))
        }
    }
}

private struct CustomModelsSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var isClearingHistory: Bool
    @State private var removing: CustomModel?
    @State private var removalOwner: String?
    @State private var pageOwner: String?
    @State private var destination: ModelSettingsDestination?

    private enum ModelSettingsDestination: Hashable {
        case editor(String), providers, chatGPT
    }

    var body: some View {
        List {
            if !canManage {
                SettingsAuthenticationSection()
            } else {
                if model.isGenerating {
                    Section {
                        Text(L10n.text("请先停止当前回答，再添加、编辑或启用模型。仍可查看 ChatGPT 账户并显式断开连接。"))
                            .font(.subheadline)
                            .foregroundStyle(ToraColor.stone)
                    }
                    .listRowBackground(ToraColor.settingsCard)
                }
                Section {
                    if model.customModels.isEmpty {
                        Text(L10n.text("选择服务商，读取模型目录后多选添加，也可以手填准确的模型 ID。"))
                            .font(.subheadline)
                            .foregroundStyle(ToraColor.stone)
                            .padding(.vertical, 6)
                    }
                    ForEach(model.customModels) { custom in
                        SettingsNavigationButton {
                            ToraHaptics.tap(); destination = .editor(custom.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(custom.name)
                                    .font(.body)
                                    .foregroundStyle(ToraColor.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(customDescription(custom))
                                    .font(.footnote)
                                    .foregroundStyle(ToraColor.stone)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                        }
                        .disabled(mutationsUnavailable)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(L10n.text("移除"), role: .destructive) {
                                removalOwner = model.owner
                                removing = custom
                                ToraHaptics.warning()
                            }
                            .disabled(mutationsUnavailable)
                        }
                    }
                    SettingsNavigationButton {
                        ToraHaptics.tap(); destination = .providers
                    } label: {
                        Label(L10n.text("添加模型"), systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("model-management-add")
                    .disabled(mutationsUnavailable)
                } header: {
                    Text(L10n.text("自定义模型")).font(.footnote)
                }
                .listRowBackground(ToraColor.settingsCard)

                Section {
                    SettingsNavigationButton {
                        ToraHaptics.tap(); destination = .chatGPT
                    } label: {
                        HStack(spacing: 12) {
                            Label(L10n.text("ChatGPT 账户额度"), systemImage: "person.crop.circle.badge.checkmark")
                            Spacer(minLength: 8)
                            Text(chatGPTSummary)
                                .font(.footnote)
                                .foregroundStyle(ToraColor.stone)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("model-management-chatgpt")
                    .disabled(model.isStopping || model.isSigningOut || model.isBootstrapping || isClearingHistory)
                }
                .listRowBackground(ToraColor.settingsCard)
            }
        }
        .settingsList()
        .navigationTitle(L10n.text("模型管理"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $destination) { target in
            switch target {
            case .editor(let id):
                if let custom = model.customModels.first(where: { $0.id == id }) {
                    CustomModelEditor(provider: ModelProvider.find(custom.providerID), original: custom)
                }
            case .providers: ModelProviderPicker()
            case .chatGPT: ChatGPTAccountSettingsView()
            }
        }
        .onAppear { if pageOwner == nil { pageOwner = model.owner } }
        .onChange(of: model.owner) { _, _ in clearRemoval() }
        .onChange(of: model.canUseAccount) { _, canUse in if !canUse { clearRemoval() } }
        .confirmationDialog(L10n.text("移除自定义模型？"), isPresented: removalPresented,
                            titleVisibility: .visible, presenting: removing) { custom in
            Button(L10n.text("移除模型"), role: .destructive) {
                guard removalOwner == model.owner, canManage, !mutationsUnavailable else { return }
                do {
                    try model.removeCustomModel(custom)
                    ToraHaptics.success()
                } catch { model.show(error) }
                clearRemoval()
            }
            Button(L10n.text("取消"), role: .cancel) { ToraHaptics.tap(); clearRemoval() }
        } message: { custom in
            Text(L10n.text("将移除「\(custom.name)」。未被其他模型使用的密钥会一并移除，聊天记录保留；使用它的对话需要重新选择模型。"))
        }
    }

    private var canManage: Bool {
        model.canUseAccount && (pageOwner == nil || pageOwner == model.owner)
    }

    private var mutationsUnavailable: Bool {
        !canManage || model.isGenerating || model.isStopping || model.isBootstrapping || model.isSigningOut || isClearingHistory
    }

    private var chatGPTSummary: String {
        guard let status = model.chatGPTStatus else { return L10n.text("查看连接") }
        if status.needsReauth { return L10n.text("需重新授权") }
        return status.connected ? L10n.text("\(status.selectedModelIDs.count) 个已启用") : L10n.text("未连接")
    }

    private func customDescription(_ custom: CustomModel) -> String {
        let provider = ModelProvider.find(custom.providerID)
        let source = provider.id == "custom" ? (URL(string: custom.baseURL)?.host ?? custom.baseURL) : provider.title
        return source + (custom.enabled == false ? L10n.text(" · 已停用") : "")
    }

    private func clearRemoval() {
        removing = nil
        removalOwner = nil
    }

    private var removalPresented: Binding<Bool> {
        Binding { removing != nil } set: { if !$0 { removing = nil } }
    }
}

private struct ModelProviderPicker: View {
    @EnvironmentObject private var model: AppModel
    @State private var pageOwner: String?
    @State private var providerID: String?
    @State private var showsChatGPT = false

    var body: some View {
        List {
            if !canManage {
                SettingsAuthenticationSection()
            } else {
                Section {
                    ForEach(ModelProvider.all) { provider in
                        SettingsNavigationButton {
                            ToraHaptics.tap(); providerID = provider.id
                        } label: {
                            HStack(spacing: 12) {
                                Text(provider.title)
                                    .font(.body)
                                Spacer(minLength: 8)
                                if provider.id == "ollama" {
                                    Text(L10n.text("手机可达 HTTPS"))
                                        .font(.footnote)
                                        .foregroundStyle(ToraColor.stone)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("model-provider-" + provider.id)
                        .disabled(model.isGenerating || model.isStopping || model.isBootstrapping)
                    }
                } header: {
                    Text(L10n.text("API 服务商"))
                } footer: {
                    Text(L10n.text("服务商地址与桌面端一致。自建网关请选择“自定义”；Ollama 需填写手机能够访问的 HTTPS 地址。"))
                }
                .listRowBackground(ToraColor.settingsCard)
                Section {
                    SettingsNavigationButton {
                        ToraHaptics.tap(); showsChatGPT = true
                    } label: {
                        Label(L10n.text("ChatGPT 账户额度"), systemImage: "person.crop.circle.badge.checkmark")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .disabled(model.isStopping || model.isBootstrapping)
                }
                .listRowBackground(ToraColor.settingsCard)
            }
        }
        .settingsList()
        .navigationTitle(L10n.text("选择服务商"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $providerID) { id in
            CustomModelEditor(provider: ModelProvider.find(id))
        }
        .navigationDestination(isPresented: $showsChatGPT) { ChatGPTAccountSettingsView() }
        .onAppear { if pageOwner == nil { pageOwner = model.owner } }
    }

    private var canManage: Bool {
        model.canUseAccount && (pageOwner == nil || pageOwner == model.owner)
    }
}

private struct SettingsAuthenticationSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var refreshTask: Task<Void, Never>?

    var body: some View {
        Section {
            Text(model.canUseAccount ? L10n.text("当前身份或模型记录已改变。请返回并重新打开模型管理，不会把旧页面的配置写入当前身份。") : model.account?.banned == true ? (model.account?.banReason ?? L10n.text("此账号目前不可用。")) : L10n.text("请先登录 Tora 并确认账号连接，再管理模型。"))
                .font(.subheadline)
                .foregroundStyle(ToraColor.stone)
            Button(model.account == nil ? L10n.text("登录 Tora") : L10n.text("重新登录 Tora")) {
                ToraHaptics.tap()
                model.sheet = .login
            }
            .frame(minWidth: 44, minHeight: 44)
            .disabled(model.canUseAccount || model.isGenerating || model.isStopping || model.isSigningOut || model.isBootstrapping)
            if model.account != nil && model.account?.banned != true && !model.canUseAccount {
                Button {
                    ToraHaptics.tap()
                    let owner = model.owner
                    refreshTask?.cancel()
                    refreshTask = Task { @MainActor in
                        guard !Task.isCancelled, owner == model.owner else { return }
                        await model.refreshAccount()
                    }
                } label: {
                    HStack(spacing: 8) {
                        if model.isRefreshingModels { ProgressView() }
                        Text(L10n.text("刷新账号连接"))
                    }
                    .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(model.isRefreshingModels || model.isGenerating || model.isStopping || model.isSigningOut || model.isBootstrapping)
            }
        }
        .listRowBackground(ToraColor.settingsCard)
        .onDisappear { refreshTask?.cancel(); refreshTask = nil }
        .onChange(of: model.owner) { _, _ in refreshTask?.cancel(); refreshTask = nil }
    }
}

private struct SettingsSignOutRow: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmsSignOut = false
    @State private var signOutOwner: String?
    var isUnavailable: Bool

    var body: some View {
        Button(role: .destructive) {
            signOutOwner = model.owner
            confirmsSignOut = true
            ToraHaptics.warning()
        } label: {
            SettingsRow(icon: "rectangle.portrait.and.arrow.right", title: model.isSigningOut ? L10n.text("正在退出…") : L10n.text("退出登录"),
                        showsChevron: false, isDestructive: true, isLoading: model.isSigningOut)
        }
        .disabled(isUnavailable)
        .onChange(of: model.owner) { _, _ in
            confirmsSignOut = false
            signOutOwner = nil
        }
        .onDisappear {
            confirmsSignOut = false
            signOutOwner = nil
        }
        .confirmationDialog(L10n.text("退出登录？"), isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button(L10n.text("退出登录"), role: .destructive) {
                guard !isUnavailable, let owner = signOutOwner, owner == model.owner else { return }
                ToraHaptics.tap()
                Task { @MainActor in
                    guard owner == model.owner, !model.isSigningOut, !model.isBootstrapping, !model.isGenerating, !model.isStopping else { return }
                    await model.signOut()
                }
            }
            Button(L10n.text("取消"), role: .cancel) { ToraHaptics.tap(); signOutOwner = nil }
        } message: {
            Text(L10n.text("此设备上当前账号的聊天记录会保留。重新登录同一账号后可以再次查看；退出后需先登录才能继续聊天。"))
        }
    }
}

struct AppHelpView: View {
    var body: some View {
        SettingsPage {
            SettingsGroup(L10n.text("独立聊天")) {
                SettingsNotice(L10n.text("新建聊天会建立独立对话，可从历史记录继续之前的聊天。切换模型后，下一次发送会将当前对话交给新选择的模型。"))
            }
            SettingsGroup(L10n.text("三种模型来源")) {
                SettingsNotice(L10n.text("请先登录 Tora 并确认账号连接，再使用官方、自定义或 ChatGPT 账户模型。"))
            }
            SettingsGroup(L10n.text("配置自己的模型")) {
                SettingsNotice(L10n.text("在“设置 → 模型管理 → 添加模型”中选择服务商。预设服务商地址不可编辑；自建网关请选择“自定义”，填写兼容 Chat Completions 的 HTTPS 基础地址及所需前缀（如 /v1），不要附加 /chat/completions。Ollama 也必须使用手机可访问的 HTTPS 地址，127.0.0.1 不会连接电脑。"))
                SettingsDivider()
                SettingsNotice(L10n.text("按服务商要求填写 API Key，读取真实目录后可多选添加，也可以手填准确的模型 ID。勾选目录时优先保存勾选项，不会同时保存手填内容。GET /models 不发送聊天消息，也不代表已验证聊天能力。"))
            }
            SettingsGroup(L10n.text("网络与账号验证")) {
                SettingsNotice(L10n.text("连接失败时，先检查网络与 HTTPS 地址。官方模型不可用时，可在“账号管理”刷新账号与官方模型；登录过期时重新登录，需要验证时选择“完成账号验证”。账号受限时请查看页面显示的原因。"))
                SettingsDivider()
                SettingsNotice(L10n.text("自定义模型报错时，核对基础地址、模型 ID 与密钥。若提示记录未保存，请检查设备存储空间，并在“设置 → 数据管理”中重试保存；不要将退出登录或清除记录作为修复保存问题的步骤。"))
            }
            SettingsGroup(L10n.text("手动反馈"), footer: L10n.text("由你在 GitHub 自行填写并提交。打开链接不会自动发送聊天记录、密钥或诊断信息；请勿在公开问题中填写密码、API Key 或其他敏感信息。")) {
                Link(destination: SettingsLinks.feedback) {
                    SettingsRow(icon: "bubble.left.and.bubble.right", title: L10n.text("前往 GitHub Issues"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
            }
            SettingsGroup(L10n.text("协议与隐私")) {
                Link(destination: SettingsLinks.terms) {
                    SettingsRow(icon: "doc.text", title: L10n.text("服务协议"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
                SettingsDivider()
                Link(destination: SettingsLinks.privacy) {
                    SettingsRow(icon: "hand.raised", title: L10n.text("隐私政策"))
                }
                .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
            }
        }
        .navigationTitle(L10n.text("帮助与反馈"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private enum SettingsLinks {
    static let terms = URL(string: "https://cogniticteam.com/terms/")!
    static let privacy = URL(string: "https://cogniticteam.com/privacy/")!
    static let feedback = URL(string: "https://github.com/ToraAgent/Tora/issues")!
}

/// Own the complete row, including the chevron and padding, as a single native button.
private struct SettingsNavigationButton<Label: View>: View {
    var action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                label().frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ToraColor.settingsSecondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(ToraColor.ink)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
    }
}

private struct SettingsPage<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: ToraLayout.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .tint(ToraColor.ink)
        .settingsPanel()
    }
}

private struct SettingsGroup<Content: View>: View {
    private let title: String?
    private let footer: String?
    private let content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(ToraColor.settingsSecondary)
                    .padding(.horizontal, 16)
            }
            VStack(spacing: 0) {
                content
            }
            .background(ToraColor.settingsCard, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(ToraColor.settingsSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
            }
        }
    }
}

private struct SettingsRow: View {
    @Environment(\.isEnabled) private var isEnabled
    var icon: String
    var title: String
    var value: String? = nil
    var showsChevron = true
    var isDestructive = false
    var isLoading = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.body)
                    .foregroundStyle(ToraColor.settingsSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if isLoading {
                ProgressView()
            } else if showsChevron {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ToraColor.settingsSecondary)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(isDestructive ? Color.red : ToraColor.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .combine)
    }
}

private struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(ToraColor.settingsSeparator)
            .frame(height: 0.5)
            .padding(.leading, 50)
            .padding(.trailing, 14)
            .accessibilityHidden(true)
    }
}

private struct SettingsNotice: View {
    var text: String
    var isWarning = false

    init(_ text: String, isWarning: Bool = false) {
        self.text = text
        self.isWarning = isWarning
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(isWarning ? ToraColor.danger : ToraColor.stone)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
    }
}

private struct CustomModelEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let provider: ModelProvider
    let original: CustomModel?
    @State private var value: CustomModel
    @State private var apiKey = ""
    @State private var catalogIDs: [String] = []
    @State private var catalogInputTypes: [String: [String]] = [:]
    @State private var inputPreset: MediaInputPreset
    @State private var selectedIDs = Set<String>()
    @State private var catalogQuery = ""
    @State private var errorMessage: String?
    @State private var readingTask: Task<Void, Never>?
    @State private var readingID: UUID?
    @State private var confirmsRemoval = false
    @State private var removalOwner: String?
    @State private var editorOwner: String?
    @State private var isVisible = false
    @State private var isSaving = false
    @State private var showsSaveError = false
    @State private var saveErrorMessage = ""
    @FocusState private var focusedField: Field?

    private enum Field { case address, key, filter, name, modelID }

    init(provider: ModelProvider, original: CustomModel? = nil) {
        self.provider = provider
        self.original = original
        var initial = original ?? CustomModel(name: "", model: "", baseURL: provider.baseURL)
        initial.providerID = provider.id
        _value = State(initialValue: initial)
        _inputPreset = State(initialValue: .matching(initial.inputTypes))
    }

    var body: some View {
        Form {
            if !canEdit {
                SettingsAuthenticationSection()
            } else {
                if model.isGenerating {
                    Section {
                        Text(L10n.text("请先停止当前回答，再修改模型配置。"))
                            .font(.subheadline)
                            .foregroundStyle(ToraColor.stone)
                    }
                    .listRowBackground(ToraColor.settingsCard)
                }
                providerSection
                inputCapabilitySection
                credentialSection
                catalogSection
                manualSection
                if let errorMessage {
                    Section { SettingsInlineError(message: errorMessage) }
                        .listRowBackground(ToraColor.settingsCard)
                }
                if let original {
                    Section {
                        Button(L10n.text("移除此模型"), role: .destructive) {
                            removalOwner = model.owner
                            confirmsRemoval = true
                            ToraHaptics.warning()
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(fieldsDisabled)
                    }
                    .listRowBackground(ToraColor.settingsCard)
                    .confirmationDialog(L10n.text("移除「\(original.name)」？"), isPresented: $confirmsRemoval, titleVisibility: .visible) {
                        Button(L10n.text("移除模型"), role: .destructive) { remove(original) }
                        Button(L10n.text("取消"), role: .cancel) { ToraHaptics.tap(); removalOwner = nil }
                    } message: {
                        Text(L10n.text("模型配置会从此设备移除，未被其他模型使用的密钥会一并移除。聊天记录保留，使用它的对话需要重新选择模型。"))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .settingsList()
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("custom-model-editor-form")
        .navigationTitle(original == nil ? provider.title : L10n.text("编辑模型"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(action: save) {
                    HStack(spacing: 6) {
                        if isSaving { ProgressView().controlSize(.mini) }
                        Text(isSaving ? L10n.text("正在保存…") : original == nil ? L10n.text("添加") : L10n.text("保存"))
                    }
                }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!canSave)
            }
        }
        .preference(key: ToraPanelConfirmationKey.self, value: true)
        .preference(key: ToraPanelBusyKey.self, value: readingID != nil || isSaving)
        .interactiveDismissDisabled(readingID != nil || isSaving)
        .alert(L10n.text("无法保存模型"), isPresented: $showsSaveError) {
            Button(L10n.text("好"), role: .cancel) { ToraHaptics.tap() }
        } message: {
            Text(saveErrorMessage)
        }
        .animation(ToraMotion.page(reduceMotion: reduceMotion), value: catalogIDs)
        .onAppear {
            isVisible = true
            if editorOwner == nil { editorOwner = model.owner }
        }
        .onChange(of: value) { previous, updated in
            errorMessage = nil
            if previous.baseURL != updated.baseURL { invalidateCatalog() }
            if updated.name.count > 80 { value.name = String(updated.name.prefix(80)) }
            if updated.model.count > 200 { value.model = String(updated.model.prefix(200)) }
        }
        .onChange(of: apiKey) { _, _ in invalidateCatalog() }
        .onChange(of: model.owner) { _, _ in invalidateIdentity() }
        .onChange(of: model.canUseAccount) { _, allowed in if !allowed { invalidateIdentity() } }
        .onDisappear {
            isVisible = false
            cancelReading()
            isSaving = false
            showsSaveError = false
            apiKey = ""
            confirmsRemoval = false
            removalOwner = nil
        }
    }

    private var providerSection: some View {
        Section {
            LabeledContent(L10n.text("服务商"), value: provider.title)
                .frame(minHeight: 44)
            if provider.allowsCustomAddress {
                TextField(L10n.text("手机可访问的 HTTPS 基础地址"), text: $value.baseURL, axis: .vertical)
                    .focused($focusedField, equals: .address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .lineLimit(1...3)
                    .settingsTextInput()
                    .accessibilityLabel(L10n.text("HTTPS 服务基础地址"))
            } else {
                Text(value.baseURL)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(ToraColor.stone)
                    .textSelection(.enabled)
                    .frame(minHeight: 44, alignment: .leading)
            }
        } header: {
            Text(L10n.text("服务地址"))
        } footer: {
            Text(provider.id == "ollama"
                 ? L10n.text("填写手机能够访问的 HTTPS 基础地址及 /v1 前缀。127.0.0.1 只指向手机，不会连接电脑上的 Ollama；此处不代建代理或证书。")
                 : provider.allowsCustomAddress
                 ? L10n.text("填写兼容 Chat Completions 的 HTTPS 基础地址及所需前缀（如 /v1），不要附加 /chat/completions。")
                 : L10n.text("使用此服务商的预设地址，不可编辑。若使用自建网关，请返回并选择“自定义”。"))
        }
        .disabled(fieldsDisabled)
        .listRowBackground(ToraColor.settingsCard)
    }

    private var credentialSection: some View {
        Section {
            SecureField(hasReusableCredential ? L10n.text("留空复用已保存的密钥") : provider.requiresKey ? L10n.text("输入 API Key") : L10n.text("API Key（可选）"), text: $apiKey)
                .focused($focusedField, equals: .key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
                .privacySensitive()
                .settingsTextInput()
                .accessibilityLabel(L10n.text("API Key，不会回显已保存的密钥"))
            if hasReusableCredential {
                Label(L10n.text("已保存同源密钥，为安全起见不回显。"), systemImage: "lock")
                    .font(.footnote)
                    .foregroundStyle(ToraColor.stone)
                    .frame(minHeight: 44, alignment: .leading)
            }
            if let keyURL = provider.keyURL {
                Link(L10n.text("前往服务商获取 API Key"), destination: keyURL)
                    .frame(minWidth: 44, minHeight: 44)
                    .simultaneousGesture(TapGesture().onEnded { ToraHaptics.tap() })
            }
        } header: {
            Text("API Key")
        } footer: {
            if !provider.requiresKey {
                Text(L10n.text("此服务商不强制要求 API Key；若网关需要认证，可在此填写。留空仅复用当前身份已保存的同源密钥，密钥不会回显。"))
            }
        }
        .disabled(fieldsDisabled)
        .listRowBackground(ToraColor.settingsCard)
    }

    private var inputCapabilitySection: some View {
        Section {
            Picker(L10n.text("输入能力"), selection: $inputPreset) {
                ForEach(MediaInputPreset.allCases, id: \.self) { preset in Text(preset.title).tag(preset) }
            }
            .onChange(of: inputPreset) { _, preset in ToraHaptics.selection(); value.inputTypes = preset.types }
        } header: { Text(L10n.text("附件支持")) }
        .disabled(fieldsDisabled)
        .listRowBackground(ToraColor.settingsCard)
    }

    private var catalogSection: some View {
        Section {
            Button(action: readModels) {
                HStack(spacing: 8) {
                    if readingID != nil { ProgressView() }
                    Text(readingID == nil ? L10n.text("读取模型目录") : L10n.text("正在读取模型目录…"))
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(fieldsDisabled)
            if readingID != nil {
                Button(L10n.text("取消读取")) {
                    ToraHaptics.tap()
                    cancelReading()
                }
                .frame(minWidth: 44, minHeight: 44)
            }
            if !catalogIDs.isEmpty {
                if original == nil {
                    HStack {
                        Text(L10n.text("已选 \(selectedIDs.count) 个"))
                            .font(.footnote)
                            .foregroundStyle(ToraColor.stone)
                        Spacer(minLength: 8)
                        Button(selectedIDs.count == catalogIDs.count ? L10n.text("取消全选") : L10n.text("全选")) {
                            ToraHaptics.selection()
                            withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
                                selectedIDs = selectedIDs.count == catalogIDs.count ? [] : Set(catalogIDs)
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(fieldsDisabled || catalogIDs.count > 200)
                        if !selectedIDs.isEmpty {
                            Button(L10n.text("清除勾选")) {
                                ToraHaptics.selection()
                                withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) { selectedIDs = [] }
                            }
                            .frame(minWidth: 44, minHeight: 44)
                            .disabled(fieldsDisabled)
                        }
                    }
                }
                TextField(L10n.text("筛选目录中的模型 ID"), text: $catalogQuery)
                    .focused($focusedField, equals: .filter)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .settingsTextInput()
                    .accessibilityLabel(L10n.text("筛选模型目录"))
                    .disabled(fieldsDisabled)
                ForEach(filteredCatalog, id: \.self) { id in
                    Button { chooseCatalogID(id) } label: {
                        SettingsModelCheckRow(title: id, isSelected: original == nil ? selectedIDs.contains(id) : value.model == id,
                                              badge: alreadyAdded(id) ? L10n.text("已添加") : nil)
                    }
                    .buttonStyle(.plain)
                    .disabled(fieldsDisabled)
                }
                if filteredCatalog.isEmpty {
                    Text(L10n.text("目录中没有匹配的模型 ID。可以更改筛选条件，或在下方手填。"))
                        .font(.footnote)
                        .foregroundStyle(ToraColor.stone)
                }
            }
        } header: {
            Text(original == nil ? L10n.text("从目录多选") : L10n.text("从目录选择模型 ID"))
        }
        .listRowBackground(ToraColor.settingsCard)
    }

    private var manualSection: some View {
        Section {
            if original != nil {
                TextField(L10n.text("显示名称"), text: $value.name)
                    .focused($focusedField, equals: .name)
                    .settingsTextInput()
                    .accessibilityLabel(L10n.text("显示名称，最多 80 个字符"))
            }
            TextField(L10n.text("服务提供的准确模型 ID"), text: $value.model)
                .focused($focusedField, equals: .modelID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .settingsTextInput()
                .accessibilityLabel(L10n.text("手填模型 ID"))
            if original != nil {
                Toggle(L10n.text("在模型选择中启用"), isOn: Binding {
                    value.enabled != false
                } set: { enabled in
                    ToraHaptics.selection()
                    value.enabled = enabled
                })
                .frame(minHeight: 44)
            }
        } header: {
            Text(original == nil ? L10n.text("或手填模型 ID") : L10n.text("模型信息"))
        } footer: {
            if original == nil {
                Text(selectedIDs.isEmpty
                     ? L10n.text("未勾选目录时，添加此处手填的一个模型。不会填入示例模型。")
                     : L10n.text("将优先添加目录中勾选的 \(selectedIDs.count) 个模型，手填内容不会一起保存。若要使用手填 ID，请先清除所有勾选。"))
            }
        }
        .disabled(fieldsDisabled)
        .listRowBackground(ToraColor.settingsCard)
    }

    private var canEdit: Bool {
        model.canUseAccount && (editorOwner == nil || editorOwner == model.owner)
            && (original == nil || model.customModels.contains { $0.id == original?.id })
    }

    private var fieldsDisabled: Bool {
        !canEdit || model.isGenerating || model.isStopping || model.isBootstrapping || model.isSigningOut || readingID != nil || isSaving
    }

    private var canSave: Bool {
        !fieldsDisabled && (original == nil || !value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && (!selectedIDs.isEmpty || !value.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var hasReusableCredential: Bool {
        guard canEdit, let base = try? HTTPClient.httpsURL(value.baseURL) else { return false }
        if let original, let previous = try? HTTPClient.httpsURL(original.baseURL), HTTPClient.sameOrigin(previous, base) {
            return model.hasCredential(for: original)
        }
        guard original == nil, let saved = model.customModels.first(where: {
            $0.providerID == provider.id && $0.baseURL == base.absoluteString
        }) else { return false }
        return model.hasCredential(for: saved)
    }

    private var filteredCatalog: [String] {
        let query = catalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? catalogIDs : catalogIDs.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private func alreadyAdded(_ id: String) -> Bool {
        guard let base = try? HTTPClient.httpsURL(value.baseURL) else { return false }
        return model.customModels.contains { $0.providerID == provider.id && $0.baseURL == base.absoluteString && $0.model == id }
    }

    private func validateConnection() throws {
        guard !value.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ChatError.invalidResponse(L10n.text("请填写手机能够访问的 HTTPS 服务基础地址。"))
        }
        _ = try HTTPClient.httpsURL(value.baseURL)
        guard !provider.requiresKey || !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasReusableCredential else {
            throw ChatError.invalidResponse(L10n.text("请填写此服务商的 API Key，再读取目录或添加模型。"))
        }
    }

    private func chooseCatalogID(_ id: String) {
        guard !fieldsDisabled else { return }
        if original == nil && !selectedIDs.contains(id) && selectedIDs.count >= 200 {
            errorMessage = L10n.text("每次最多添加 200 个模型，请先保存当前勾选。")
            ToraHaptics.warning()
            return
        }
        ToraHaptics.selection()
        withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
            if original != nil { value.model = id }
            else if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
        }
    }

    private func save() {
        guard canSave, isVisible, editorOwner == model.owner else { return }
        focusedField = nil
        isSaving = true
        do {
            try validateConnection()
            if original != nil {
                var saved = value
                if inputPreset == .automatic { saved.inputTypes = catalogInputTypes[value.model] ?? value.inputTypes }
                try model.saveCustomModel(saved, apiKey: apiKey)
            } else {
                let ids = selectedIDs.isEmpty ? [value.model] : catalogIDs.filter { selectedIDs.contains($0) }
                var types: [String: [String]] = [:]
                for id in ids { types[id] = inputPreset.types ?? catalogInputTypes[id] }
                try model.saveProviderModels(providerID: provider.id, baseURL: value.baseURL, modelIDs: ids, apiKey: apiKey, inputTypes: types)
            }
            apiKey = ""
            ToraHaptics.success()
            dismiss()
        } catch {
            isSaving = false
            saveErrorMessage = settingsErrorMessage(error, fallback: L10n.text("无法保存模型，请检查输入及本机凭据后重试。"))
            errorMessage = saveErrorMessage
            showsSaveError = true
            ToraHaptics.warning()
        }
    }

    private func remove(_ original: CustomModel) {
        guard isVisible, canEdit, !fieldsDisabled, removalOwner == model.owner, editorOwner == model.owner else { return }
        do {
            try model.removeCustomModel(original)
            apiKey = ""
            ToraHaptics.success()
            dismiss()
        } catch {
            errorMessage = settingsErrorMessage(error, fallback: L10n.text("无法移除模型，请稍后重试。"))
        }
        removalOwner = nil
    }

    private func readModels() {
        guard !fieldsDisabled, isVisible, let owner = editorOwner, owner == model.owner else { return }
        do { try validateConnection() }
        catch {
            errorMessage = settingsErrorMessage(error, fallback: L10n.text("请检查服务地址与 API Key。"))
            ToraHaptics.warning()
            return
        }
        ToraHaptics.tap()
        let snapshot = value
        let key = apiKey
        let request = UUID()
        readingID = request
        errorMessage = nil
        readingTask = Task { @MainActor in
            defer {
                if readingID == request { readingID = nil; readingTask = nil }
            }
            do {
                let entries = try await model.fetchModelCatalog(snapshot, apiKey: key)
                try Task.checkCancellation()
                guard isCurrentRead(request, owner: owner), value == snapshot, apiKey == key else { return }
                catalogIDs = entries.map(\.id)
                catalogInputTypes = [:]
                for item in entries { if let types = item.declaredTypes { catalogInputTypes[item.id] = types } }
                selectedIDs.formIntersection(Set(catalogIDs))
                ToraHaptics.success()
            } catch {
                guard isCurrentRead(request, owner: owner), !(error is CancellationError) else { return }
                errorMessage = settingsErrorMessage(error, fallback: L10n.text("读取模型目录失败，请检查网络后重试，或手填准确的模型 ID。"))
            }
        }
    }

    private func isCurrentRead(_ request: UUID, owner: String) -> Bool {
        !Task.isCancelled && isVisible && canEdit && owner == model.owner && editorOwner == owner && readingID == request
    }

    private func cancelReading() {
        readingID = nil
        readingTask?.cancel()
        readingTask = nil
    }

    private func invalidateCatalog() {
        cancelReading()
        catalogIDs = []
        catalogInputTypes = [:]
        selectedIDs = []
        catalogQuery = ""
        errorMessage = nil
    }

    private func invalidateIdentity() {
        invalidateCatalog()
        apiKey = ""
        confirmsRemoval = false
        removalOwner = nil
    }
}

struct ChatGPTAccountSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pageOwner: String?
    @State private var isVisible = false
    @State private var operation: Operation?
    @State private var operationID: UUID?
    @State private var workTask: Task<Void, Never>?
    @State private var loginFlow: ChatGPTDeviceFlow?
    @State private var copiedCode = false
    @State private var catalog: [ChatGPTCatalogModel] = []
    @State private var selectedIDs = Set<String>()
    @State private var catalogQuery = ""
    @State private var errorMessage: String?
    @State private var confirmsDisconnect = false
    @State private var disconnectOwner: String?

    private enum Operation: Equatable {
        case refreshing, startingLogin, waitingForAuthorization, loadingCatalog, saving, disconnecting
    }

    var body: some View {
        List {
            if !canManage {
                SettingsAuthenticationSection()
            } else {
                connectionSection
                if let flow = loginFlow {
                    authorizationSection(flow)
                }
                if model.chatGPTStatus?.connected == true && model.chatGPTStatus?.needsReauth != true {
                    catalogSection
                }
                if let errorMessage {
                    Section { SettingsInlineError(message: errorMessage) }
                        .listRowBackground(ToraColor.settingsCard)
                }
                if model.chatGPTStatus?.connected == true || model.chatGPTStatus?.needsReauth == true {
                    Section {
                        Button(L10n.text("断开 ChatGPT 连接"), role: .destructive) {
                            disconnectOwner = model.owner
                            confirmsDisconnect = true
                            ToraHaptics.warning()
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(operation != nil || connectionUnavailable)
                    }
                    .listRowBackground(ToraColor.settingsCard)
                }
            }
        }
        .settingsList()
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(L10n.text("ChatGPT 账户额度"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L10n.text("保存"), action: saveSelection)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!canSaveSelection)
            }
        }
        .preference(key: ToraPanelConfirmationKey.self, value: true)
        .preference(key: ToraPanelBusyKey.self, value: operation != nil)
        .interactiveDismissDisabled(operation != nil)
        .animation(ToraMotion.page(reduceMotion: reduceMotion), value: loginFlow?.id)
        .animation(ToraMotion.page(reduceMotion: reduceMotion), value: catalog.map(\.id))
        .onAppear {
            isVisible = true
            if pageOwner == nil { pageOwner = model.owner }
            refreshConnection(userInitiated: false)
        }
        .onDisappear {
            isVisible = false
            cancelWork()
            clearDisconnect()
        }
        .onChange(of: model.owner) { _, _ in invalidateIdentity() }
        .onChange(of: model.canUseAccount) { _, allowed in
            if !allowed { invalidateIdentity() }
            else if isVisible && pageOwner == model.owner { refreshConnection(userInitiated: false) }
        }
        .onChange(of: model.isGenerating) { _, generating in
            if generating && (operation == .startingLogin || operation == .waitingForAuthorization) {
                cancelWork()
                errorMessage = L10n.text("回答已开始，设备授权已取消。请先停止回答后重新连接。")
            }
        }
        .confirmationDialog(L10n.text("断开 ChatGPT 连接？"), isPresented: $confirmsDisconnect, titleVisibility: .visible) {
            Button(L10n.text("断开连接"), role: .destructive, action: disconnect)
            Button(L10n.text("取消"), role: .cancel) { ToraHaptics.tap(); clearDisconnect() }
        } message: {
            Text(L10n.text("将移除此设备上当前身份的 ChatGPT 授权。若正在使用 ChatGPT 生成回答，该回答会停止，已收到的内容会保留。之后需重新授权才能继续使用。"))
        }
    }

    private var connectionSection: some View {
        Section {
            HStack {
                Text(L10n.text("连接状态"))
                Spacer(minLength: 8)
                Text(connectionTitle)
                    .foregroundStyle(model.chatGPTStatus?.needsReauth == true ? ToraColor.danger : ToraColor.stone)
            }
            .frame(minHeight: 44)
            if let status = model.chatGPTStatus, !status.email.isEmpty {
                Text(status.email)
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.stone)
                    .privacySensitive()
                    .textSelection(.enabled)
                    .frame(minHeight: 44, alignment: .leading)
            }
            if model.chatGPTStatus?.needsReauth == true {
                Text(L10n.text("ChatGPT 授权已失效，需要在 OpenAI 页面重新授权。"))
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.stone)
            }
            if model.isGenerating {
                Text(L10n.text("回答生成中，停止后可连接或修改启用模型；你仍可显式断开连接。"))
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.stone)
            }
            if operation == .startingLogin || operation == .refreshing || operation == .disconnecting || operation == .saving {
                ProgressView(operationTitle)
                    .frame(minHeight: 44)
            }
            if loginFlow == nil && (model.chatGPTStatus?.connected != true || model.chatGPTStatus?.needsReauth == true) {
                Button(model.chatGPTStatus?.needsReauth == true ? L10n.text("重新授权 ChatGPT") : L10n.text("连接 ChatGPT 账户"), action: beginLogin)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(operation != nil || mutationUnavailable)
            }
            Button { refreshConnection(userInitiated: true) } label: {
                Label(L10n.text("刷新连接与目录"), systemImage: "arrow.clockwise")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(operation != nil || connectionUnavailable)
            if operation != nil && operation != .waitingForAuthorization && operation != .saving && operation != .disconnecting {
                Button(L10n.text("取消当前操作")) {
                    ToraHaptics.tap()
                    cancelWork()
                }
                .frame(minWidth: 44, minHeight: 44)
            }
        } header: {
            Text(L10n.text("ChatGPT 订阅"))
        }
        .listRowBackground(ToraColor.settingsCard)
    }

    private func authorizationSection(_ flow: ChatGPTDeviceFlow) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.text("在 OpenAI 页面输入此一次性授权码"))
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.stone)
                Text(flow.userCode)
                    .font(.system(.title2, design: .monospaced, weight: .semibold))
                    .textSelection(.enabled)
                    .privacySensitive()
                    .accessibilityLabel(L10n.text("一次性授权码，\(flow.userCode)"))
                Text(L10n.text("有效至 \(flow.expiresAt.formatted(.dateTime.hour().minute().locale(L10n.locale)))"))
                    .font(.footnote)
                    .foregroundStyle(ToraColor.stone)
            }
            .padding(.vertical, 6)
            Button(action: copyCode) {
                Label(copiedCode ? L10n.text("已复制授权码") : L10n.text("复制授权码"), systemImage: copiedCode ? "checkmark" : "doc.on.doc")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(flow.expiresAt <= Date() || connectionUnavailable)
            Button { openAuthorization(flow) } label: {
                Label(L10n.text("在浏览器中打开 OpenAI"), systemImage: "safari")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .disabled(flow.expiresAt <= Date() || connectionUnavailable)
            HStack(spacing: 8) {
                ProgressView()
                Text(L10n.text("等待你在 OpenAI 页面完成授权…"))
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.stone)
            }
            .frame(minHeight: 44)
            Button(L10n.text("取消设备授权"), role: .cancel) {
                ToraHaptics.tap()
                cancelWork()
            }
            .frame(minWidth: 44, minHeight: 44)
        } header: {
            Text(L10n.text("设备授权"))
        } footer: {
            Text(L10n.text("仅打开服务返回的验证页面，不会把令牌或授权码拼进网址。页面会按服务要求的间隔检查结果；取消、离开此页或授权码过期后停止检查。"))
        }
        .listRowBackground(ToraColor.settingsCard)
    }

    private var catalogSection: some View {
        Section {
            if operation == .loadingCatalog {
                ProgressView(L10n.text("正在读取账户模型目录…"))
                    .frame(minHeight: 44)
            }
            if catalog.isEmpty && operation != .loadingCatalog {
                Text(L10n.text("尚未读取到可选模型。请刷新真实账户目录；不会使用示例模型或自动替换模型。"))
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.stone)
            }
            if !catalog.isEmpty {
                HStack {
                    Text(L10n.text("已勾选 \(selectedIDs.count) 个"))
                        .font(.footnote)
                        .foregroundStyle(ToraColor.stone)
                    Spacer(minLength: 8)
                    Button(selectedIDs.count == catalog.count ? L10n.text("取消全选") : L10n.text("全选")) {
                        ToraHaptics.selection()
                        withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
                            selectedIDs = selectedIDs.count == catalog.count ? [] : Set(catalog.map(\.id))
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(operation != nil || mutationUnavailable || catalog.count > 200)
                    if !selectedIDs.isEmpty {
                        Button(L10n.text("清除勾选")) {
                            ToraHaptics.selection()
                            withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) { selectedIDs = [] }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(operation != nil || mutationUnavailable)
                    }
                }
                TextField(L10n.text("筛选账户模型"), text: $catalogQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .settingsTextInput()
                    .accessibilityLabel(L10n.text("筛选 ChatGPT 模型目录"))
                ForEach(filteredCatalog) { item in
                    Button { toggleModel(item.id) } label: {
                        SettingsModelCheckRow(title: item.name, detail: item.name == item.id ? nil : item.id,
                                              isSelected: selectedIDs.contains(item.id))
                    }
                    .buttonStyle(.plain)
                    .disabled(operation != nil || mutationUnavailable)
                }
                if filteredCatalog.isEmpty {
                    Text(L10n.text("账户目录中没有匹配的模型。请更改筛选条件。"))
                        .font(.footnote)
                        .foregroundStyle(ToraColor.stone)
                }
            }
            Button(L10n.text("重新读取账户目录"), action: fetchCatalog)
                .frame(minWidth: 44, minHeight: 44)
                .disabled(operation != nil || connectionUnavailable)
        } header: {
            Text(L10n.text("选择启用的模型"))
        }
        .listRowBackground(ToraColor.settingsCard)
    }

    private var canManage: Bool {
        model.canUseAccount && (pageOwner == nil || pageOwner == model.owner)
    }

    private var connectionUnavailable: Bool {
        !canManage || model.isBootstrapping || model.isStopping || model.isSigningOut
    }

    private var mutationUnavailable: Bool { connectionUnavailable || model.isGenerating }

    private var connectionTitle: String {
        guard let status = model.chatGPTStatus else { return L10n.text("尚未读取") }
        if status.needsReauth { return L10n.text("需要重新授权") }
        return status.connected ? L10n.text("已连接") : L10n.text("未连接")
    }

    private var operationTitle: String {
        switch operation {
        case .refreshing: L10n.text("正在读取连接状态…")
        case .startingLogin: L10n.text("正在获取一次性授权码…")
        case .saving: L10n.text("正在保存启用模型…")
        case .disconnecting: L10n.text("正在断开连接…")
        default: L10n.text("正在处理…")
        }
    }

    private var filteredCatalog: [ChatGPTCatalogModel] {
        let query = catalogQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? catalog : catalog.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query) }
    }

    private var canSaveSelection: Bool {
        guard !mutationUnavailable, operation == nil, model.chatGPTStatus?.connected == true,
              model.chatGPTStatus?.needsReauth != true, !catalog.isEmpty else { return false }
        return selectedIDs != Set(model.chatGPTStatus?.selectedModelIDs ?? [])
    }

    private func refreshConnection(userInitiated: Bool) {
        guard !connectionUnavailable, operation == nil else { return }
        if userInitiated { ToraHaptics.tap() }
        run(.refreshing) { owner, request in
            await model.refreshChatGPTStatus()
            try checkCurrent(request, owner: owner)
            catalog = model.chatGPTStatus?.models ?? []
            selectedIDs = Set(model.chatGPTStatus?.selectedModelIDs ?? []).intersection(Set(catalog.map(\.id)))
            guard model.chatGPTStatus?.connected == true, model.chatGPTStatus?.needsReauth != true else { return }
            operation = .loadingCatalog
            let items = try await model.fetchChatGPTModels()
            try checkCurrent(request, owner: owner)
            adoptCatalog(items)
        }
    }

    private func beginLogin() {
        guard !mutationUnavailable, operation == nil else { return }
        ToraHaptics.tap()
        copiedCode = false
        catalog = []
        selectedIDs = []
        catalogQuery = ""
        run(.startingLogin) { owner, request in
            let flow = try await model.beginChatGPTLogin()
            do { try checkCurrent(request, owner: owner) }
            catch {
                if owner == model.owner { await model.cancelChatGPTLogin(flow) }
                throw error
            }
            loginFlow = flow
            operation = .waitingForAuthorization
            var interval = max(1, flow.interval)
            while true {
                try checkCurrent(request, owner: owner)
                let remaining = flow.expiresAt.timeIntervalSinceNow
                guard remaining > 0 else { throw ChatGPTAccountError.expired }
                try await Task.sleep(for: .seconds(min(interval, remaining)))
                try checkCurrent(request, owner: owner)
                guard Date() < flow.expiresAt else { throw ChatGPTAccountError.expired }
                let result = try await model.pollChatGPTLogin(flow)
                try checkCurrent(request, owner: owner)
                switch result {
                case .pending(let nextInterval):
                    interval = max(1, nextInterval)
                case .connected:
                    loginFlow = nil
                    copiedCode = false
                    operation = .loadingCatalog
                    let items = try await model.fetchChatGPTModels()
                    try checkCurrent(request, owner: owner)
                    adoptCatalog(items)
                    ToraHaptics.success()
                    return
                }
            }
        }
    }

    private func fetchCatalog() {
        guard !connectionUnavailable, operation == nil, model.chatGPTStatus?.connected == true else { return }
        ToraHaptics.tap()
        run(.loadingCatalog) { owner, request in
            let items = try await model.fetchChatGPTModels()
            try checkCurrent(request, owner: owner)
            adoptCatalog(items)
        }
    }

    private func adoptCatalog(_ items: [ChatGPTCatalogModel]) {
        catalog = items
        selectedIDs = Set(model.chatGPTStatus?.selectedModelIDs ?? []).intersection(Set(items.map(\.id)))
    }

    private func toggleModel(_ id: String) {
        guard !mutationUnavailable, operation == nil else { return }
        if !selectedIDs.contains(id) && selectedIDs.count >= 200 {
            errorMessage = L10n.text("每次最多启用 200 个模型，请先取消部分勾选。")
            ToraHaptics.warning()
            return
        }
        ToraHaptics.selection()
        withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
            if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
        }
    }

    private func saveSelection() {
        guard canSaveSelection else { return }
        let ids = catalog.map(\.id).filter { selectedIDs.contains($0) }
        ToraHaptics.tap()
        run(.saving) { owner, request in
            try await model.selectChatGPTModels(ids)
            try checkCurrent(request, owner: owner)
            selectedIDs = Set(model.chatGPTStatus?.selectedModelIDs ?? [])
            ToraHaptics.success()
        }
    }

    private func disconnect() {
        guard disconnectOwner == model.owner, !connectionUnavailable, operation == nil else { return }
        clearDisconnect()
        run(.disconnecting) { owner, request in
            try await model.disconnectChatGPT()
            try checkCurrent(request, owner: owner)
            catalog = []
            selectedIDs = []
            catalogQuery = ""
            ToraHaptics.success()
        }
    }

    private func copyCode() {
        guard isVisible, canManage, pageOwner == model.owner, let flow = loginFlow, Date() < flow.expiresAt else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: flow.userCode]], options: [.localOnly: true, .expirationDate: flow.expiresAt])
        copiedCode = true
        ToraHaptics.success()
    }

    private func openAuthorization(_ flow: ChatGPTDeviceFlow) {
        guard isVisible, canManage, pageOwner == model.owner, loginFlow?.id == flow.id, Date() < flow.expiresAt else { return }
        let owner = model.owner
        ToraHaptics.tap()
        openURL(flow.verificationURL) { accepted in
            guard !accepted, isVisible, canManage, owner == model.owner, pageOwner == owner, loginFlow?.id == flow.id else { return }
            errorMessage = L10n.text("无法打开系统浏览器。请检查系统限制后重试，或取消并重新获取授权码。")
        }
    }

    private func run(_ next: Operation, action: @escaping @MainActor (String, UUID) async throws -> Void) {
        guard isVisible, !connectionUnavailable, operation == nil, let owner = pageOwner, owner == model.owner else { return }
        let request = UUID()
        operationID = request
        operation = next
        errorMessage = nil
        workTask = Task { @MainActor in
            defer {
                if operationID == request { operationID = nil; operation = nil; workTask = nil }
            }
            do {
                try checkCurrent(request, owner: owner)
                try await action(owner, request)
            } catch {
                guard isCurrent(request, owner: owner) else { return }
                if let flow = loginFlow {
                    loginFlow = nil
                    copiedCode = false
                    await model.cancelChatGPTLogin(flow)
                }
                guard isCurrent(request, owner: owner), !(error is CancellationError) else { return }
                await model.refreshChatGPTStatus()
                guard isCurrent(request, owner: owner) else { return }
                if model.chatGPTStatus?.needsReauth == true { catalog = []; selectedIDs = [] }
                errorMessage = settingsErrorMessage(error, fallback: L10n.text("ChatGPT 操作未完成，请检查网络后重试。"))
            }
        }
    }

    private func isCurrent(_ request: UUID, owner: String) -> Bool {
        !Task.isCancelled && isVisible && canManage && pageOwner == owner && model.owner == owner && operationID == request
    }

    private func checkCurrent(_ request: UUID, owner: String) throws {
        try Task.checkCancellation()
        guard isCurrent(request, owner: owner) else { throw CancellationError() }
    }

    private func cancelWork() {
        let flow = loginFlow
        let owner = pageOwner
        operationID = nil
        workTask?.cancel()
        workTask = nil
        operation = nil
        loginFlow = nil
        copiedCode = false
        if let flow, let owner, owner == model.owner {
            Task { @MainActor in
                guard owner == model.owner else { return }
                await model.cancelChatGPTLogin(flow)
            }
        }
    }

    private func clearDisconnect() {
        confirmsDisconnect = false
        disconnectOwner = nil
    }

    private func invalidateIdentity() {
        cancelWork()
        clearDisconnect()
        catalog = []
        selectedIDs = []
        catalogQuery = ""
        errorMessage = nil
    }
}

private struct SettingsModelCheckRow: View {
    var title: String
    var detail: String? = nil
    var isSelected: Bool
    var badge: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 20))
                .foregroundStyle(isSelected ? ToraColor.accentText : ToraColor.stone)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ToraColor.stone)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if let badge {
                Text(badge)
                    .font(.caption)
                    .foregroundStyle(ToraColor.stone)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isSelected ? L10n.text("已勾选") : L10n.text("未勾选"))
    }
}

private struct SettingsInlineError: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(ToraColor.danger)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}

private func settingsErrorMessage(_ error: Error, fallback: String) -> String {
    if let error = error as? ChatError { return error.errorDescription ?? fallback }
    if let error = error as? ChatGPTAccountError { return error.errorDescription ?? fallback }
    return fallback
}

private extension View {
    func settingsPanel() -> some View {
        background(ToraColor.settingsBackground)
            .foregroundStyle(ToraColor.ink)
            .toolbarBackground(ToraColor.settingsBackground, for: .navigationBar)
    }

    func settingsList() -> some View {
        font(.body)
            .listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 54)
            .listRowSpacing(0)
            .listSectionSpacing(24)
            .listRowSeparatorTint(ToraColor.settingsSeparator)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: ToraLayout.contentWidth)
            .frame(maxWidth: .infinity)
            .settingsPanel()
    }

    func settingsTextInput() -> some View {
        font(.body)
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(ToraColor.mist, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
