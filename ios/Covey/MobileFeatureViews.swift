import SwiftUI

struct MobileAgentsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var editing: MobileAgent?
    @State private var creating = false
    var body: some View {
        SettingsPage {
            SettingsGroup {
                Button { Task { await model.useAgent(nil) } } label: { SettingsRow(icon: "sparkle", title: "Covey", value: L10n.text("内置")) }
            }
            ForEach(model.agents) { agent in
                SettingsGroup {
                    Button { CoveyHaptics.tap(); Task { await model.useAgent(agent) } } label: {
                        SettingsRow(icon: "person.crop.square", title: agent.name, value: agent.description.isEmpty ? nil : agent.description)
                    }
                    SettingsDivider()
                    HStack {
                        Button(L10n.text("编辑")) { editing = agent }
                        Spacer()
                        Button(L10n.text("删除"), role: .destructive) { Task { do { try await model.deleteMobileAgent(agent.id) } catch { model.show(error) } } }
                    }.font(.callout).padding(16)
                }
            }
        }
        .navigationTitle(L10n.text("智能体"))
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { creating = true } label: { Image(systemName: "plus") }.accessibilityLabel(L10n.text("创建智能体")) } }
        .fullScreenCover(isPresented: $creating) {
            NavigationStack { MobileAgentEditor(agent: nil) }.workspaceSidebar()
        }
        .fullScreenCover(item: $editing) { agent in
            NavigationStack { MobileAgentEditor(agent: agent) }.workspaceSidebar()
        }
        .task { await model.refreshMobileFeatures() }
    }
}

private struct MobileAgentEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let agent: MobileAgent?
    @State private var name: String
    @State private var description: String
    @State private var prompt: String
    @State private var selectedModel: String
    @State private var adult = false
    @State private var saving = false
    init(agent: MobileAgent?) {
        self.agent = agent
        _name = State(initialValue: agent?.name ?? ""); _description = State(initialValue: agent?.description ?? "")
        _prompt = State(initialValue: agent?.prompt ?? ""); _selectedModel = State(initialValue: agent?.model_id ?? "")
    }
    var body: some View {
        Form {
            TextField(L10n.text("名称"), text: $name)
            TextField(L10n.text("简介"), text: $description)
            Section(L10n.text("角色设定")) { TextEditor(text: $prompt).frame(minHeight: 180) }
            Picker(L10n.text("默认模型"), selection: $selectedModel) {
                Text(L10n.text("当前模型")).tag("")
                ForEach(model.models.filter { $0.allowed }) { item in Text(item.name).tag(item.id) }
            }
            Toggle(L10n.text("本人确认已满十八岁"), isOn: $adult)
        }
        .navigationTitle(L10n.text("创建智能体"))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button(L10n.text("取消")) { dismiss() }.disabled(saving) }
            ToolbarItem(placement: .topBarTrailing) {
                Button(L10n.text("保存")) {
                    saving = true
                    Task { @MainActor in
                        defer { saving = false }
                        do {
                            try await model.saveMobileAgent(MobileAgent(id: agent?.id ?? UUID().uuidString, name: name, description: description, prompt: prompt, model_id: selectedModel.isEmpty ? model.selectedChatModel?.id : selectedModel, adult_confirmed: nil), adultConfirmed: adult)
                            dismiss()
                        } catch is CancellationError {
                        } catch { model.show(error) }
                    }
                }.disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty || prompt.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .interactiveDismissDisabled(saving)
        .coveyAIConsentAlert()
    }
}
struct DeleteAccountView: View {
    @EnvironmentObject private var model: AppModel
    @State private var capability: AccountDeletionCapability?
    @StateObject private var authorization = AppleAccountAuthorization()
    @State private var code = ""
    @State private var confirmed = false
    @State private var busy = false
    @State private var codeSent = false
    @State private var deletionTask: Task<Void, Never>?

    private var canConfirm: Bool {
        guard let capability else { return false }
        return !busy && confirmed && (!capability.requiresEmailCode || code.count == 6)
    }

    var body: some View {
        Form {
            Section {
                Text(L10n.text("注销账号将删除账号、模型配置、绑定和服务器记录，此操作无法撤销。"))
                if let email = model.account?.email, !email.isEmpty {
                    Text(email).foregroundStyle(CoveyColor.stone)
                }
            }
            if let capability {
                Section {
                    if capability.requiresEmailCode {
                        TextField(L10n.text("邮箱验证码"), text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .onChange(of: code) { _, value in code = AuthInputPolicy.verificationCode(value) }
                        Button(codeSent ? L10n.text("重新发送验证码") : L10n.text("发送验证码"), action: sendCode)
                    } else if !capability.appleRequired {
                        Link(L10n.text("QQ 互联 SDK 隐私保护声明"), destination: QQAccountSignIn.privacyURL)
                    }
                    Toggle(L10n.text("我确认永久注销此账号"), isOn: $confirmed)
                }
                .disabled(busy || authorization.working)

                Section {
                    if capability.appleRequired {
                        if capability.revocationAvailable {
                            AppleAccountButton(authorization: authorization, model: model, linking: true,
                                               enabled: canConfirm, deletionCode: code)
                                .frame(height: 48)
                        }
                    } else {
                        Button(capability.requiresEmailCode ? L10n.text("永久注销账号") : L10n.text("通过 QQ 确认注销"),
                               role: .destructive) { deleteAccount(confirmWithQQ: !capability.requiresEmailCode) }
                            .disabled(!canConfirm)
                    }
                }
            }
        }
        .navigationTitle(L10n.text("注销账号"))
        .interactiveDismissDisabled(busy || authorization.working)
        .task {
            do {
                let current = try await model.accountSecurityService().deletionCapability()
                capability = current
                if current.appleRequired && !current.revocationAvailable { model.showError() }
            } catch { model.show(error) }
        }
        .onDisappear {
            authorization.cancel()
            deletionTask?.cancel()
        }
    }

    private func sendCode() {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.sendDeletionCode()
                codeSent = true
            } catch { model.show(error) }
        }
    }

    private func deleteAccount(confirmWithQQ: Bool) {
        let identity = model.identityGeneration
        let submittedCode = code
        busy = true
        deletionTask = Task {
            defer { busy = false }
            do {
                let qqAccessToken = confirmWithQQ ? try await QQAccountSignIn.shared.accessToken() : nil
                try Task.checkCancellation()
                guard identity == model.identityGeneration else { throw CancellationError() }
                try await model.deleteOwnAccount(code: submittedCode, qqAccessToken: qqAccessToken)
            } catch { if identity == model.identityGeneration { model.show(error) } }
        }
    }
}
