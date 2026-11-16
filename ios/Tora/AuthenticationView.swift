import SwiftUI
import UIKit

struct AuthenticationView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appWindowLayout) private var windowLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var stage: Stage = .entry
    @State private var method: Method = .password
    @State private var hasAgreedToTerms = false
    @State private var passwordVisible = false
    @State private var showHelp = false
    @State private var account = ""
    @State private var password = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?
    @State private var cooldownUntil = Date.distantPast
    @State private var resetChallenge: ResetChallenge?
    @State private var operation: Task<Void, Never>?
    @State private var operationID: UUID?
    @StateObject private var appleAuthorization = AppleAccountAuthorization()
    @FocusState private var focusedField: Field?

    private enum Stage { case entry, form }
    private enum Method: String { case password, code, signup, reset }
    private enum Field { case account, password, code }

    private struct FormContext: Equatable {
        let method: Method
        let account: String
        let serviceURL: String
        let owner: String
    }

    private struct ResetChallenge: Identifiable {
        let id = UUID()
        let context: FormContext
    }

    private var title: String {
        switch method {
        case .password: L10n.text("密码登录")
        case .code: L10n.text("邮箱验证码登录")
        case .signup: L10n.text("创建 Tora 账号")
        case .reset: L10n.text("重置密码")
        }
    }

    private var accountLabel: String { method == .password ? L10n.text("邮箱或用户名") : L10n.text("邮箱") }
    private var needsPassword: Bool { method == .password || method == .signup || method == .reset }
    private var needsCode: Bool { method == .code || method == .signup || method == .reset }
    private var cleanAccount: String { account.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailValid: Bool {
        cleanAccount.range(of: "^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$", options: .regularExpression) != nil && cleanAccount.count <= 254
    }
    private var passwordValid: Bool { (8...128).contains(password.count) }
    private var codeValid: Bool { code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) } }
    private var canSubmit: Bool {
        if busy || appleAuthorization.working || model.isSigningOut || !hasAgreedToTerms { return false }
        if method == .password { return !cleanAccount.isEmpty && !password.isEmpty && password.count <= 128 }
        return emailValid && codeSent && codeValid && (method == .code || passwordValid)
    }
    private var canCloseAuthentication: Bool {
        model.isAuthenticated && !model.isSigningOut && model.sheet == .login
    }
    private var formContext: FormContext {
        FormContext(method: method, account: cleanAccount, serviceURL: model.serviceURL, owner: model.owner)
    }
    private var pageTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12))
    }

    private var adaptiveRow: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                topBar
                ZStack {
                    if stage == .entry {
                        entryContent
                            .transition(pageTransition)
                    } else {
                        formContent
                            .id(method)
                            .transition(pageTransition)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(
                maxWidth: CGFloat(windowLayout.authenticationWidth),
                maxHeight: CGFloat(windowLayout.authenticationHeight(available: Double(geometry.size.height)))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: windowLayout.expandedHandset ? .trailing : [])
        .background(ToraColor.paper.ignoresSafeArea())
        .foregroundStyle(ToraColor.ink)
        .tint(ToraColor.accentText)
        .toolbar(.hidden, for: .navigationBar)
        .disabled(appleAuthorization.working)
        .onDisappear { appleAuthorization.cancel() }
        .onChange(of: account) { _, _ in
            code = ""
            codeSent = false
            resetChallenge = nil
            error = nil
            notice = nil
        }
        .onChange(of: model.serviceURL) { _, _ in returnToEntry() }
        .sheet(isPresented: $showHelp) {
            NavigationStack {
                AppHelpView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.text("关闭")) {
                                ToraHaptics.tap()
                                showHelp = false
                            }
                            .frame(minWidth: 44, minHeight: 44)
                            .keyboardShortcut(.cancelAction)
                        }
                    }
            }
            .adaptivePanel()
        }
        .sheet(item: $resetChallenge) { challenge in
            NavigationStack {
                VerificationChallengeView(purpose: .login) { token in
                    continueAfterVerification(token, challenge: challenge)
                }
                .navigationTitle(L10n.text("安全验证"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.text("取消")) {
                            ToraHaptics.tap()
                            resetChallenge = nil
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .adaptivePanel(idealWidth: 560, idealHeight: 440, compactDetents: [.medium, .large])
        }
        .onDisappear {
            cancel()
            clearSensitiveFields()
        }
        .accessibilityAction(.escape) {
            guard showHelp || resetChallenge != nil || stage == .form || canCloseAuthentication else { return }
            ToraHaptics.tap()
            if showHelp {
                showHelp = false
            } else if resetChallenge != nil {
                resetChallenge = nil
            } else if stage == .form {
                returnToEntry()
            } else if canCloseAuthentication {
                closeAuthentication()
            }
        }
    }

    private var topBar: some View {
        HStack {
            if stage == .form {
                Button {
                    ToraHaptics.tap()
                    returnToEntry()
                } label: {
                    Image(systemName: "chevron.backward")
                }
                .buttonStyle(ChromeButtonStyle())
                .accessibilityLabel(L10n.text("返回登录方式"))
                .keyboardShortcut(.cancelAction)
            }
            Spacer()
            Button(L10n.text("帮助")) {
                ToraHaptics.tap()
                showHelp = true
            }
            .font(.subheadline)
            .foregroundStyle(stage == .entry ? ToraColor.stone : ToraColor.ink)
            .frame(minWidth: 44, minHeight: 44)
            .buttonStyle(AuthenticationTextButtonStyle())
            if canCloseAuthentication {
                Button {
                    ToraHaptics.tap()
                    closeAuthentication()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(ChromeButtonStyle())
                .accessibilityLabel(L10n.text("关闭登录"))
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
    }

    private var entryContent: some View {
        GeometryReader { geometry in
            let compactHeight = geometry.size.height < 520
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: compactHeight ? 16 : 44)
                    VStack(spacing: compactHeight ? 8 : 14) {
                        ToraMark(size: compactHeight ? 36 : 50)
                        Text("Tora")
                            .font(.system(compactHeight ? .title2 : .largeTitle, design: .rounded).weight(.semibold))
                    }
                    .foregroundStyle(ToraColor.brand)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tora")
                    Spacer(minLength: compactHeight ? 24 : 96)

                    if model.account != nil && !model.isAuthenticated {
                        cachedIdentityStatus
                            .padding(.bottom, 20)
                    } else if !model.isAuthenticated {
                        Text(L10n.text("登录后开始聊天"))
                            .font(.subheadline)
                            .foregroundStyle(ToraColor.stone)
                            .padding(.bottom, 20)
                    }

                    VStack(spacing: 10) {
                        AppleAccountButton(authorization: appleAuthorization, model: model, enabled: !busy && !model.isSigningOut, authorize: requireAgreement)
                            .frame(height: 48)
                        Button(L10n.text("邮箱验证码登录")) {
                            ToraHaptics.selection()
                            enterForm(.code)
                        }
                        .buttonStyle(MonochromeButtonStyle())
                        Button(L10n.text("密码登录")) {
                            ToraHaptics.selection()
                            enterForm(.password)
                        }
                        .buttonStyle(MistButtonStyle())
                    }
                    .disabled(busy || appleAuthorization.working || model.isSigningOut)

                    Button(L10n.text("注册账号")) {
                        ToraHaptics.selection()
                        enterForm(.signup)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(busy || model.isSigningOut)
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.stone)
                    .buttonStyle(AuthenticationTextButtonStyle())
                    .padding(.top, 8)

                    statusMessages
                        .padding(.top, 8)
                    agreementRow
                        .padding(.top, 12)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var cachedIdentityStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let profile = model.account, !model.isAuthenticated {
                Text(profile.banned == true ? L10n.text("当前账号已被停用") : L10n.text("登录尚未确认"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(profile.banned == true ? ToraColor.danger : ToraColor.ink)
                Text(profile.email)
                    .font(.footnote)
                    .foregroundStyle(ToraColor.stone)
                    .fixedSize(horizontal: false, vertical: true)
                Text(profile.banned == true
                     ? L10n.text("此账号已被服务停用，不能进入聊天或配置模型。请退出当前身份后换号，或查看帮助。")
                     : L10n.text("暂时无法确认此账号，可能是网络不可用或登录已失效。请检查网络后重试，确认前不能进入聊天或配置模型。"))
                    .font(.footnote)
                    .foregroundStyle(ToraColor.stone)
                    .fixedSize(horizontal: false, vertical: true)
                if busy { ProgressView(L10n.text("正在处理当前身份…")).font(.footnote) }
                if !model.sessionVerified {
                    Button(L10n.text("重试恢复登录")) {
                        ToraHaptics.tap()
                        retryAccount()
                    }
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .disabled(busy || model.isRefreshingModels || model.isSigningOut)
                }
                Button(L10n.text("退出当前身份并换号"), role: .destructive) {
                    ToraHaptics.tap()
                    signOutCurrentIdentity()
                }
                .foregroundStyle(ToraColor.danger)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .disabled(busy || model.isSigningOut)
            }
        }
        .font(.subheadline)
        .buttonStyle(AuthenticationTextButtonStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var agreementRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                agreementToggle
                agreementLinks
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) {
                agreementToggle
                agreementLinks
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var agreementToggle: some View {
        Button {
            ToraHaptics.selection()
            hasAgreedToTerms.toggle()
            error = nil
        } label: {
            HStack(spacing: 7) {
                Image(systemName: hasAgreedToTerms ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(hasAgreedToTerms ? ToraColor.ink : ToraColor.stone)
                Text(L10n.text("已阅读并同意"))
                    .font(.caption)
                    .foregroundStyle(ToraColor.stone)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(AuthenticationTextButtonStyle())
        .accessibilityLabel(L10n.text("已阅读并同意用户协议与隐私政策"))
        .accessibilityValue(hasAgreedToTerms ? L10n.text("已勾选") : L10n.text("未勾选"))
        .accessibilityAddTraits(hasAgreedToTerms ? .isSelected : [])
    }

    private var agreementLinks: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(spacing: 2))
        return layout {
            Button(L10n.text("用户协议")) {
                ToraHaptics.tap()
                openURL(URL(string: "https://cogniticteam.com/terms/")!)
            }
            .frame(minWidth: 44, minHeight: 44)
            if !dynamicTypeSize.isAccessibilitySize {
                Text(L10n.text("与"))
                    .foregroundStyle(ToraColor.stone)
                    .accessibilityHidden(true)
            }
            Button(L10n.text("隐私政策")) {
                ToraHaptics.tap()
                openURL(URL(string: "https://cogniticteam.com/privacy/")!)
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(AuthenticationTextButtonStyle())
        .font(.caption)
        .foregroundStyle(ToraColor.accentText)
    }

    private var formContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 16)

                VStack(spacing: 12) {
                    accountField
                    if needsPassword { passwordField }
                    if needsCode { codeField }
                }
                .disabled(busy || model.isSigningOut)

                if method == .password {
                    Button(L10n.text("忘记密码")) {
                        ToraHaptics.selection()
                        switchMethod(.reset)
                    }
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.accentText)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .disabled(busy || model.isSigningOut)
                }
                if needsCode && codeSent {
                    Text(L10n.text("验证码请求已提交。请查看邮箱及垃圾邮件文件夹。"))
                        .font(.footnote)
                        .foregroundStyle(ToraColor.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                statusMessages
                if method == .signup || method == .reset {
                    Button(L10n.text("返回密码登录")) {
                        ToraHaptics.selection()
                        switchMethod(.password)
                    }
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.accentText)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .disabled(busy || model.isSigningOut)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AuthenticationTextButtonStyle())
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                ToraHaptics.tap()
                submit()
            } label: {
                HStack(spacing: 10) {
                    if busy { ProgressView().tint(ToraColor.accentForeground) }
                    Text(busy ? L10n.text("正在处理…") : method == .signup ? L10n.text("注册并登录") : method == .reset ? L10n.text("重置密码") : L10n.text("登录"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(InkButtonStyle())
            .disabled(!canSubmit)
            .padding(.horizontal, 28)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .background(ToraColor.paper)
        }
    }

    private var accountField: some View {
        fieldCapsule {
            TextField(L10n.text("请输入\(accountLabel)"), text: $account)
                .accessibilityLabel(accountLabel)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.emailAddress)
                .submitLabel(.next)
                .focused($focusedField, equals: .account)
                .frame(minHeight: 44)
                .onSubmit {
                    if needsPassword { focusedField = .password }
                    else if needsCode { focusedField = .code }
                }
        }
    }

    private var passwordField: some View {
        fieldCapsule {
            HStack(spacing: 4) {
                Group {
                    if passwordVisible {
                        TextField(method == .password ? L10n.text("请输入密码") : L10n.text("新密码（8 至 128 位）"), text: $password)
                    } else {
                        SecureField(method == .password ? L10n.text("请输入密码") : L10n.text("新密码（8 至 128 位）"), text: $password)
                    }
                }
                .accessibilityLabel(method == .password ? L10n.text("密码") : L10n.text("新密码"))
                .textContentType(method == .password ? .password : .newPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(needsCode ? .next : .go)
                .focused($focusedField, equals: .password)
                .frame(minHeight: 44)
                .onSubmit {
                    if needsCode { focusedField = .code }
                    else if canSubmit {
                        ToraHaptics.tap()
                        submit()
                    }
                }
                Button {
                    ToraHaptics.selection()
                    passwordVisible.toggle()
                    focusedField = .password
                } label: {
                    Image(systemName: passwordVisible ? "eye.slash" : "eye")
                        .foregroundStyle(ToraColor.stone)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(AuthenticationTextButtonStyle())
                .accessibilityLabel(passwordVisible ? L10n.text("隐藏密码") : L10n.text("显示密码"))
            }
        }
    }

    private var codeField: some View {
        fieldCapsule {
            adaptiveRow {
                TextField(L10n.text("六位邮箱验证码"), text: $code)
                    .accessibilityLabel(L10n.text("邮箱验证码"))
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .code)
                    .frame(minHeight: 44)
                    .onChange(of: code) { _, value in
                        code = AuthInputPolicy.verificationCode(value)
                    }
                    .onSubmit {
                        if canSubmit {
                            ToraHaptics.tap()
                            submit()
                        }
                    }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(ceil(cooldownUntil.timeIntervalSince(context.date))))
                    Button(remaining > 0 ? L10n.text("\(remaining) 秒") : codeSent ? L10n.text("重新发送") : L10n.text("获取验证码")) {
                        ToraHaptics.tap()
                        requestCode()
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ToraColor.accentText)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!emailValid || remaining > 0 || busy || model.isSigningOut || (method == .signup && !passwordValid))
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var statusMessages: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(L10n.text("操作失败，\(error)"))
            }
            if let notice {
                Text(notice)
                    .font(.subheadline)
                    .foregroundStyle(ToraColor.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.body)
            .padding(.horizontal, 16)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .background(ToraColor.card, in: Capsule())
    }

    private func requireAgreement() -> Bool {
        guard hasAgreedToTerms else {
            let message = L10n.text("请先阅读并勾选用户协议与隐私政策。")
            error = message
            UIAccessibility.post(notification: .announcement, argument: message)
            return false
        }
        return true
    }

    private func enterForm(_ selected: Method) {
        guard !busy, !model.isSigningOut, requireAgreement() else { return }
        clearSensitiveFields()
        withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
            method = selected
            stage = .form
        }
    }

    private func switchMethod(_ selected: Method) {
        clearFormCredentials()
        withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
            method = selected
        }
    }

    private func returnToEntry() {
        cancel()
        clearSensitiveFields()
        withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
            stage = .entry
        }
    }

    private func closeAuthentication() {
        guard canCloseAuthentication else { return }
        returnToEntry()
        model.sheet = nil
    }

    private func clearSensitiveFields() {
        account = ""
        clearFormCredentials()
    }

    private func clearFormCredentials() {
        focusedField = nil
        password = ""
        code = ""
        codeSent = false
        passwordVisible = false
        resetChallenge = nil
        error = nil
        notice = nil
    }

    private func checkContext(_ context: FormContext) throws {
        try Task.checkCancellation()
        guard stage == .form, hasAgreedToTerms, context == formContext else { throw CancellationError() }
    }

    private func submit() {
        guard stage == .form, requireAgreement(), canSubmit else { return }
        let context = formContext
        let submittedPassword = password
        let submittedCode = code
        perform {
            try checkContext(context)
            let service = try model.authenticationService()
            let session: AuthSession
            switch context.method {
            case .password:
                session = try await service.signIn(account: context.account, password: submittedPassword)
            case .code:
                session = try await service.emailLogin(email: context.account, code: submittedCode)
            case .signup:
                session = try await service.signUp(email: context.account, code: submittedCode, password: submittedPassword)
            case .reset:
                try await service.resetPassword(email: context.account, code: submittedCode, password: submittedPassword)
                try checkContext(context)
                switchMethod(.password)
                notice = L10n.text("密码已重置，请使用新密码登录。")
                UIAccessibility.post(notification: .announcement, argument: notice)
                return
            }
            try checkContext(context)
            try await model.acceptSession(session, from: service.baseURL)
            try Task.checkCancellation()
            if model.account?.banned == true {
                clearSensitiveFields()
                withAnimation(ToraMotion.page(reduceMotion: reduceMotion)) {
                    stage = .entry
                }
            }
        }
    }

    private func requestCode() {
        guard stage == .form, needsCode, !busy, !model.isSigningOut, emailValid,
              method != .signup || passwordValid, cooldownUntil <= Date(), requireAgreement() else { return }
        focusedField = nil
        let context = formContext
        if method == .reset {
            resetChallenge = ResetChallenge(context: context)
        } else {
            let emailPurpose: EmailPurpose = method == .signup ? .signup : .login
            perform {
                try checkContext(context)
                let service = try model.authenticationService()
                try await service.sendCode(email: context.account, purpose: emailPurpose)
                try checkContext(context)
                didSendCode()
            }
        }
    }

    private func continueAfterVerification(_ token: String, challenge: ResetChallenge) {
        guard resetChallenge?.id == challenge.id else { return }
        resetChallenge = nil
        guard stage == .form, method == .reset, challenge.context == formContext,
              !busy, !model.isSigningOut, cooldownUntil <= Date(), requireAgreement() else { return }
        guard !token.isEmpty, token.count <= 2048, token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            presentError(L10n.text("安全验证尚未完成，请重新获取验证码。"))
            return
        }
        perform {
            try checkContext(challenge.context)
            let service = try model.authenticationService()
            try await service.sendCode(email: challenge.context.account, purpose: .reset, verification: token)
            try checkContext(challenge.context)
            didSendCode()
        }
    }

    private func didSendCode() {
        cooldownUntil = Date().addingTimeInterval(60)
        code = ""
        codeSent = true
        UIAccessibility.post(notification: .announcement, argument: L10n.text("验证码请求已提交，请查看邮箱及垃圾邮件文件夹。"))
    }

    private func retryAccount() {
        guard let identityID = model.account?.id, !model.sessionVerified,
              !model.isRefreshingModels, !model.isSigningOut else { return }
        let serviceURL = model.serviceURL
        perform(requiresForm: false) {
            await model.refreshAccount()
            try Task.checkCancellation()
            guard model.serviceURL == serviceURL,
                  model.account == nil || model.account?.id == identityID else { throw CancellationError() }
            if model.isAuthenticated {
                if canCloseAuthentication { closeAuthentication() }
            } else if model.account?.banned == true {
                presentError(L10n.text("当前账号已被停用。请退出当前身份后换号，或查看帮助。"))
            } else if model.account == nil {
                presentError(L10n.text("登录已失效，请重新登录。"))
            } else {
                presentError(L10n.text("仍无法确认登录。请检查网络后重试，或退出当前身份后重新登录。"))
            }
        }
    }

    private func signOutCurrentIdentity() {
        guard let identityID = model.account?.id, !model.isSigningOut else { return }
        let serviceURL = model.serviceURL
        perform(requiresForm: false) {
            await model.signOut()
            try Task.checkCancellation()
            guard model.serviceURL == serviceURL else { throw CancellationError() }
            if let remaining = model.account {
                guard remaining.id == identityID else { throw CancellationError() }
                presentError(L10n.text("退出尚未完成，请解锁设备后重试。当前身份仍不能进入聊天。"))
                return
            }
            clearSensitiveFields()
            notice = L10n.text("本机已退出当前身份，请重新登录后继续使用。")
            UIAccessibility.post(notification: .announcement, argument: notice)
        }
    }

    private func perform(requiresForm: Bool = true, _ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, !model.isSigningOut else { return }
        if requiresForm {
            guard stage == .form, requireAgreement() else { return }
        }
        let id = UUID()
        operationID = id
        busy = true
        focusedField = nil
        error = nil
        notice = nil
        operation = Task { @MainActor in
            defer {
                if operationID == id {
                    busy = false
                    operation = nil
                    operationID = nil
                }
            }
            do {
                try Task.checkCancellation()
                try await action()
                try Task.checkCancellation()
            } catch {
                guard operationID == id, !Task.isCancelled, !(error is CancellationError),
                      (error as? URLError)?.code != .cancelled else { return }
                presentError(authenticationMessage(for: error))
            }
        }
    }

    private func presentError(_ message: String) {
        error = message
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func authenticationMessage(for failure: Error) -> String {
        AuthService.errorMessage(for: failure, passwordReset: method == .reset)
    }

    private func cancel() {
        operation?.cancel()
        operation = nil
        operationID = nil
        busy = false
    }
}

private struct AuthenticationTextButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }
}
