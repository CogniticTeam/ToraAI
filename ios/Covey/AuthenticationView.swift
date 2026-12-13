import PhotosUI
import SwiftUI
import UIKit

struct AuthenticationView: View {
    var closedDuo = false
    var hidesDuoChrome = false
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appWindowLayout) private var windowLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsSignInFlow = false
    @State private var stage: Stage = .entry
    @State private var method: Method = .password
    @State private var hasAgreedToTerms = false
    @State private var hasAgreedToQQPrivacy = false
    @State private var agreementIncludesQQ = false
    @State private var showAgreement = false
    @State private var agreementAction: (() -> Void)?
    @State private var afterFlowDismissal: (() -> Void)?
    @State private var recent: RecentPasswordAccount?
    @State private var quickAccount: RecentPasswordAccount?
    @State private var passwordVisible = false
    @State private var showHelp = false
    @State private var account = ""
    @State private var username = ""
    @State private var signupAvatar: String?
    @State private var avatarItem: PhotosPickerItem?
    @State private var avatarLoading = false
    @State private var password = ""
    @State private var code = ""
    @State private var formCodeSent = false
    @State private var busy = false
    @State private var notice: String?
    @State private var formCodeCooldown = Date.distantPast
    @State private var loginCodeDelivery: LoginCodeDelivery?
    @State private var formHistory: [Method] = []
    @State private var resetChallenge: ResetChallenge?
    @State private var registration: PendingRegistration?
    @State private var operation: Task<Void, Never>?
    @State private var operationID: UUID?
    @StateObject private var appleAuthorization = AppleAccountAuthorization()
    @StateObject private var gitHubAuthorization = GitHubAccountSignIn()
    @FocusState private var focusedField: Field?

    private enum Stage { case entry, methods, form }
    private enum Method: String { case password, code, signup, federatedSignup, reset }
    private enum Field { case account, username, password, visiblePassword, code }

    private struct FormContext: Equatable {
        let method: Method
        let account: String
        let serviceURL: String
        let owner: String
    }

    private struct LoginCodeDelivery {
        let context: FormContext
        let sentAt: Date?
        let resendAt: Date
    }

    private struct ResetChallenge: Identifiable {
        let id = UUID()
        let context: FormContext
    }

    private struct PendingRegistration {
        let proof: FederatedRegistration
        let identity: Int
    }

    private var title: String {
        switch method {
        case .password: L10n.text("密码登录")
        case .code: currentLoginCode != nil ? L10n.text("请查收验证码") : L10n.text("邮箱验证码登录")
        case .signup, .federatedSignup: L10n.text("创建 Covey 账号")
        case .reset: L10n.text("重置密码")
        }
    }

    private var accountLabel: String {
        if stage == .methods || method == .password { return L10n.text("邮箱或用户名") }
        if method == .federatedSignup, registration?.proof.allowsEmailVerification == true {
            return L10n.text("联系邮箱（选填）")
        }
        return L10n.text("邮箱")
    }
    private var needsPassword: Bool { method == .password || method == .signup || method == .reset }
    private var offersFederatedEmail: Bool {
        guard method == .federatedSignup, let proof = registration?.proof else { return false }
        return proof.requiresEmailVerification || proof.allowsEmailVerification
    }
    private var needsFederatedEmail: Bool {
        offersFederatedEmail && (registration?.proof.requiresEmailVerification == true || !cleanAccount.isEmpty)
    }
    private var needsCode: Bool { method == .code || method == .signup || method == .reset || needsFederatedEmail }
    private var isRegistering: Bool { method == .signup || method == .federatedSignup }
    private var cleanAccount: String { account.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailValid: Bool {
        cleanAccount.range(of: "^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$", options: .regularExpression) != nil && cleanAccount.count <= 254
    }
    private var passwordValid: Bool { (8...128).contains(password.count) }
    private var codeValid: Bool { code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) } }
    private var usernameValid: Bool { AuthInputPolicy.username(username) != nil }
    private var avatarValid: Bool { signupAvatar != nil }
    private var passwordFocus: Field { passwordVisible ? .visiblePassword : .password }
    private var currentLoginCode: LoginCodeDelivery? {
        guard let loginCodeDelivery, loginCodeDelivery.context == formContext else { return nil }
        let expiresAt = loginCodeDelivery.sentAt?.addingTimeInterval(600) ?? .distantPast
        return max(expiresAt, loginCodeDelivery.resendAt) > Date() ? loginCodeDelivery : nil
    }
    private var codeSent: Bool { method == .code ? currentLoginCode?.sentAt != nil : formCodeSent }
    private var cooldownUntil: Date {
        if method == .code { return currentLoginCode?.resendAt ?? .distantPast }
        return formCodeCooldown
    }
    private var canSubmit: Bool {
        if busy || appleAuthorization.working || model.isSigningOut { return false }
        if method == .password { return !cleanAccount.isEmpty && !password.isEmpty && password.count <= 128 }
        if method == .code { return emailValid && codeValid }
        if method == .federatedSignup {
            return registration != nil && usernameValid && avatarValid && (!needsFederatedEmail || (emailValid && codeSent && codeValid))
        }
        return emailValid && codeSent && codeValid && passwordValid && (method != .signup || (usernameValid && avatarValid))
    }
    private var canCloseAuthentication: Bool {
        model.isAuthenticated && !model.isSigningOut && model.sheet == .login
    }
    private var formContext: FormContext {
        FormContext(method: method, account: cleanAccount, serviceURL: model.activeServiceURL, owner: model.owner)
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
        entryContent
            .accessibilityHidden(stage != .entry)
            .overlay(alignment: .topTrailing) {
                if canCloseAuthentication {
                    closeButton(action: closeAuthentication)
                        .keyboardShortcut(.cancelAction)
                        .padding(.trailing, 16)
                        .padding(.top, 16)
                }
            }
            .background(CoveyColor.paper.ignoresSafeArea())
            .foregroundStyle(CoveyColor.ink)
            .tint(CoveyColor.accentText)
            .toolbar(.hidden, for: .navigationBar)
            .disabled(appleAuthorization.working)
            .fullScreenCover(isPresented: $showsSignInFlow, onDismiss: finishFlowDismissal) {
                signInFlow
            }
            .task(id: model.serviceURL) { recent = model.recentPasswordAccount() }
            .onChange(of: account) { _, _ in
                code = ""
                formCodeSent = false
                resetChallenge = nil
                notice = nil
            }
            .onChange(of: model.serviceURL) { _, _ in returnToEntry() }
            .onDisappear {
                guard !showsSignInFlow else { return }
                cancel()
                appleAuthorization.cancel()
                clearSensitiveFields()
            }
            .accessibilityAction(.escape) {
                if canCloseAuthentication { closeAuthentication() }
            }
    }

    private var signInFlow: some View {
        Group {
            if closedDuo {
                NavigationStack {
                    signInPages
                        .ignoresSafeArea(.container, edges: showsSignInChrome ? .top : [])
                        .background(CoveyColor.paper.ignoresSafeArea())
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar(showsSignInChrome ? .visible : .hidden, for: .navigationBar)
                        .toolbar {
                            if showsSignInChrome {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(L10n.text("关闭登录"), systemImage: "xmark", action: dismissSignIn)
                                        .labelStyle(.iconOnly)
                                        .accessibilityIdentifier("sign-in-close")
                                        .keyboardShortcut(stage == .methods ? .cancelAction : nil)
                                }
                            }
                        }
                }
            } else {
                signInPages.safeAreaInset(edge: .top, spacing: 0) {
                    if showsSignInChrome {
                        signInToolbar
                    }
                }
            }
        }
        .background(CoveyColor.paper.ignoresSafeArea())
        .foregroundStyle(CoveyColor.ink)
        .tint(CoveyColor.accentText)
        .preferredColorScheme(colorScheme)
        .statusBarHidden(hidesDuoChrome)
        .persistentSystemOverlays(hidesDuoChrome ? .hidden : .automatic)
        .fullScreenCover(isPresented: $showHelp) {
            NavigationStack {
                AppHelpView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L10n.text("关闭"), systemImage: "xmark") {
                                CoveyHaptics.tap()
                                showHelp = false
                            }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("close-authentication-help")
                            .frame(minWidth: 44, minHeight: 44)
                            .keyboardShortcut(.cancelAction)
                        }
                    }
            }
            .background(CoveyColor.paper.ignoresSafeArea())
        }
        .fullScreenCover(item: $resetChallenge) { challenge in
            NavigationStack {
                VerificationChallengeView(purpose: .login) { token in
                    continueAfterVerification(token, challenge: challenge)
                }
                .navigationTitle(L10n.text("安全验证"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.text("取消")) {
                            CoveyHaptics.tap()
                            resetChallenge = nil
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .keyboardShortcut(.cancelAction)
                    }
                }
            }
            .background(CoveyColor.paper.ignoresSafeArea())
        }
        .accessibilityAction(.escape) {
            CoveyHaptics.tap()
            if showAgreement {
                declineAgreement()
            } else if showHelp {
                showHelp = false
            } else if resetChallenge != nil {
                resetChallenge = nil
            } else {
                back()
            }
        }
    }

    private var showsSignInChrome: Bool { !showAgreement && stage != .entry }

    private var signInPages: some View {
        ZStack(alignment: .top) {
            if showAgreement {
                agreementPage.transition(pageTransition)
            } else if stage == .methods {
                methodsContent.transition(pageTransition)
            } else if stage == .form {
                VStack(spacing: 0) {
                    // Keep the native close button in the same slot on the folded display.
                    if closedDuo { signInToolbar }
                    if method == .password || method == .code {
                        loginFormContent.id(method)
                            .frame(maxWidth: min(600, CGFloat(windowLayout.authenticationWidth)))
                    } else {
                        formContent.id(method)
                            .frame(maxWidth: CGFloat(windowLayout.authenticationWidth))
                    }
                }
                .transition(pageTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var signInToolbar: some View {
        HStack(spacing: 12) {
            if stage == .form {
                signInCircleButton("chevron.backward", label: L10n.text("返回登录方式"),
                                   diameter: closedDuo ? 38 : 48, action: goBack)
                    .keyboardShortcut(.cancelAction)
            }
            Spacer()
            if stage == .form { helpButton }
            if !closedDuo {
                closeButton(action: dismissSignIn)
                    .keyboardShortcut(stage == .methods ? .cancelAction : nil)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .background(CoveyColor.paper)
    }

    private var helpButton: some View {
        Button(L10n.text("帮助")) {
            CoveyHaptics.tap()
            showHelp = true
        }
        .font(.subheadline)
        .buttonStyle(AuthenticationTextButtonStyle())
    }

    private func goBack() {
        CoveyHaptics.tap()
        back()
    }

    private func dismissSignIn() {
        CoveyHaptics.tap()
        if stage == .form && canCloseAuthentication { closeAuthentication() }
        else { returnToEntry() }
    }

    private var entryContent: some View {
        GeometryReader { geometry in
            let buttonHeight: CGFloat = 56
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 26) {
                        CoveyMark(size: 48)
                        Text("Covey")
                            .font(.system(size: 30, weight: .semibold))
                            .frame(minHeight: 36)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Covey")

                    Spacer(minLength: 32)
                    if let recent, !model.isAuthenticated {
                        recentAccountButton(recent)
                        alternativeDivider.frame(height: 40)
                    }

                    providerButton(.apple, minimumHeight: buttonHeight, authorize: signInWithApple)
                    Button(L10n.text("登录或注册")) {
                        CoveyHaptics.tap()
                        stage = .methods
                        showsSignInFlow = true
                    }
                    .buttonStyle(LoginPillStyle(outlined: true, height: buttonHeight))
                    .accessibilityIdentifier("login-or-register")
                    .padding(.top, 12)
                    statusNotice
                    Text(legalNotice)
                        .font(.system(size: 13))
                        .tint(CoveyColor.authSecondary)
                        .foregroundStyle(CoveyColor.authSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 24)
                        .padding(.top, 12)
                }
                .frame(maxWidth: 600)
                .padding(.horizontal, 20)
                .padding(.top, min(100, geometry.size.height * 0.133))
                .padding(.bottom, min(44, geometry.size.height * 0.066))
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                .disabled(busy || model.isSigningOut)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("auth-welcome-surface")
    }

    private var legalNotice: AttributedString {
        let terms = L10n.text("条款")
        let privacy = L10n.text("隐私政策")
        var copy = AttributedString(L10n.text("Covey 是 AI。使用 Covey 即表示你同意我们的\(terms)和\(privacy)。"))
        for (title, url) in [(terms, SettingsLinks.terms), (privacy, SettingsLinks.privacy)] {
            if let range = copy.range(of: title) {
                copy[range].link = url
                copy[range].underlineStyle = Text.LineStyle(pattern: .dot)
            }
        }
        return copy
    }

    private var alternativeDivider: some View {
        HStack(spacing: 12) {
            Rectangle().fill(CoveyColor.line).frame(height: 1)
            Text(L10n.text("或")).font(.system(size: 13)).fixedSize()
            Rectangle().fill(CoveyColor.line).frame(height: 1)
        }
        .accessibilityHidden(true)
    }

    private func recentAccountButton(_ summary: RecentPasswordAccount) -> some View {
        Button {
            CoveyHaptics.tap()
            clearSensitiveFields()
            // Saved only after a successful password login or registration on this device.
            hasAgreedToTerms = true
            account = summary.email
            quickAccount = summary
            method = .password
            stage = .form
            showsSignInFlow = true
        } label: {
            HStack(spacing: 12) {
                Text(summary.displayName.prefix(1).uppercased())
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color(red: 0.50, green: 0.54, blue: 1), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.displayName).font(.system(size: 16, weight: .semibold))
                    Text(summary.email).font(.system(size: 14)).foregroundStyle(CoveyColor.authSecondary)
                }
                .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(CoveyColor.stone)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.trailing, 8)
            .frame(minHeight: 66)
            .foregroundStyle(.primary)
            .overlay { RoundedRectangle(cornerRadius: 25).strokeBorder(CoveyColor.line, lineWidth: 1) }
            .contentShape(RoundedRectangle(cornerRadius: 25))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("recent-password-account")
    }

    private var methodsContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                CoveyMark(size: 36)
                    .foregroundStyle(.primary)
                    .padding(.top, closedDuo ? 68 : 6)
                Text(L10n.text("登录或注册"))
                    .font(.title2.weight(.semibold))
                    .padding(.top, 12)
                    .accessibilityAddTraits(.isHeader)
                accountField.padding(.top, 22)
                Button {
                    if cleanAccount.isEmpty { focusedField = .account }
                    else { continueWithAccount() }
                } label: {
                    HStack(spacing: 8) {
                        if busy { ProgressView().tint(CoveyColor.authPrimaryText) }
                        Text(L10n.text("继续"))
                    }
                }
                .buttonStyle(LoginPillStyle(outlined: false, height: 54))
                .disabled(busy || appleAuthorization.working || model.isSigningOut)
                .accessibilityIdentifier("continue-with-account")
                .padding(.top, 16)
                alternativeDivider.frame(height: 42)
                signInMethods
                statusNotice
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: CGFloat(windowLayout.authenticationWidth), maxHeight: .infinity)
    }

    private func closeButton(action: @escaping () -> Void) -> some View {
        signInCircleButton("xmark", label: L10n.text("关闭登录"), action: action)
            .accessibilityIdentifier("sign-in-close")
    }

    private func signInCircleButton(_ symbol: String, label: String, diameter: CGFloat = 48,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter * (23.0 / 48.0), weight: .medium))
                .frame(width: diameter, height: diameter)
                .glassEffect(.regular.interactive(), in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var signInMethods: some View {
        VStack(spacing: 12) {
            Button(action: signInWithPasskey) {
                Label(L10n.text("使用通行密钥登录"), systemImage: "person.badge.key")
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(CoveyColor.ink)
            .background(CoveyColor.signInProviderSurface, in: Capsule())
            .overlay { Capsule().strokeBorder(CoveyColor.line, lineWidth: 1).allowsHitTesting(false) }
            .contentShape(Capsule())
            .accessibilityIdentifier("login-passkey")
            providerButton(.google, authorize: signInWithGoogle)
            providerButton(.apple, authorize: signInWithApple)
            providerButton(.github, authorize: signInWithGitHub)
            providerButton(.qq) { _ in signInWithQQ() }
        }
        .disabled(busy || appleAuthorization.working || model.isSigningOut)
    }

    private func providerButton(_ provider: LoginProviderButton.Provider, minimumHeight: CGFloat = 48,
                                authorize: @escaping (UIWindow) -> Void) -> some View {
        LoginProviderButton(provider: provider, minimumHeight: minimumHeight, authorize: authorize)
            .frame(maxWidth: .infinity)
            .background(provider == .apple ? .white : CoveyColor.signInProviderSurface, in: Capsule())
            .clipShape(Capsule())
            .overlay {
                Capsule().strokeBorder(CoveyColor.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
    }

    private var agreementPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                CoveyMark(size: 24)
                    .foregroundStyle(CoveyColor.settingsPlanInk)
                    .frame(width: 52, height: 52)
                    .background(CoveyColor.settingsPlanSurface, in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("协议与隐私"))
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(L10n.text("请阅读用户协议与隐私政策。"))
                        .font(.body)
                        .foregroundStyle(CoveyColor.stone)
                }
                SettingsGroup(outlined: true) {
                    Link(destination: SettingsLinks.terms) {
                        SettingsRow(icon: "doc.text", title: L10n.text("用户协议"))
                    }
                    .accessibilityIdentifier("agreement-terms")
                    SettingsDivider()
                    Link(destination: SettingsLinks.privacy) {
                        SettingsRow(icon: "lock.shield", title: L10n.text("隐私政策"))
                    }
                    .accessibilityIdentifier("agreement-privacy")
                    if agreementIncludesQQ {
                        SettingsDivider()
                        Link(destination: QQAccountSignIn.privacyURL) {
                            SettingsRow(icon: "person.badge.shield.checkmark", title: L10n.text("QQ 互联 SDK 隐私保护声明"))
                        }
                        .accessibilityIdentifier("agreement-qq-privacy")
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .frame(maxWidth: 540, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                Button(L10n.text("同意并继续"), action: acceptAgreement).buttonStyle(InkButtonStyle())
                Button(L10n.text("取消"), role: .cancel, action: declineAgreement).buttonStyle(MistButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: 540)
            .frame(maxWidth: .infinity)
            .background(CoveyColor.paper)
        }
        .accessibilityIdentifier("authentication-agreement")
    }

    private var loginFormContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    CoveyMark(size: 26)
                        .foregroundStyle(CoveyColor.controlInk)
                        .frame(width: 44, height: 44)
                    Text(title)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                }

                if method == .code {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(codeSent ? L10n.text("验证码已发送至 \(cleanAccount)。") : cleanAccount)
                        if !codeSent, currentLoginCode != nil {
                            Text(L10n.text("如已收到验证码，可直接使用。"))
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(CoveyColor.authSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    fieldCapsule { codeInput }
                        .disabled(busy || model.isSigningOut)
                        .background(KeyboardDismissExclusion())
                    submitButton.background(KeyboardDismissExclusion())
                    codeDeliveryButton
                        .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 10) {
                        if let quickAccount {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(quickAccount.displayName).font(.body.weight(.medium))
                                Text(quickAccount.email)
                                    .font(.subheadline)
                                    .foregroundStyle(CoveyColor.authSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(accountLabel)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(CoveyColor.authSecondary)
                                    .accessibilityHidden(true)
                                accountField
                            }
                        }
                        passwordField
                    }
                    .disabled(busy || model.isSigningOut)
                    .background(KeyboardDismissExclusion())

                    submitButton.background(KeyboardDismissExclusion())
                    Button(L10n.text("忘记密码")) {
                        CoveyHaptics.selection()
                        chooseMethod(.reset)
                    }
                    .font(.subheadline.weight(.medium))
                    .disabled(busy || model.isSigningOut)
                    .frame(maxWidth: .infinity)
                }

                if method == .code || (emailValid && quickAccount == nil) {
                    VStack(spacing: 12) {
                        alternativeDivider
                        if method == .code {
                            Button(L10n.text("密码登录")) {
                                CoveyHaptics.selection()
                                chooseMethod(.password)
                            }
                            .accessibilityIdentifier("use-password-login")
                        } else {
                            Button(L10n.text("邮箱验证码登录"), action: useEmailCode)
                                .accessibilityIdentifier("use-email-code")
                        }
                    }
                    .buttonStyle(MistButtonStyle())
                    .disabled(busy || model.isSigningOut)
                    .background(KeyboardDismissExclusion())
                }
                statusNotice
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AuthenticationTextButtonStyle())
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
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
                    if method == .federatedSignup { avatarField; usernameField }
                    if method != .federatedSignup || offersFederatedEmail {
                        accountField
                    }
                    if method == .signup { avatarField; usernameField }
                    if needsPassword { passwordField }
                    if needsCode { codeField }
                }
                .disabled(busy || model.isSigningOut)

                if needsCode && codeSent {
                    Text(L10n.text("验证码请求已提交。请查看邮箱及垃圾邮件文件夹。"))
                        .font(.footnote)
                        .foregroundStyle(CoveyColor.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                statusNotice
                if method == .signup || method == .reset {
                    Button(L10n.text("返回密码登录")) {
                        CoveyHaptics.selection()
                        chooseMethod(.password)
                    }
                    .font(.subheadline)
                    .foregroundStyle(CoveyColor.accentText)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .disabled(busy || model.isSigningOut)
                }
                if windowLayout.compactHeight {
                    submitButton
                        .padding(.top, 8)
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
            if !windowLayout.compactHeight {
                submitButton
                    .padding(.horizontal, 28)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(CoveyColor.paper)
            }
        }
    }

    private var submitButton: some View {
        Button {
            CoveyHaptics.tap()
            submit()
        } label: {
            HStack(spacing: 10) {
                if busy { ProgressView().tint(CoveyColor.accentForeground) }
                Text(busy ? L10n.text("正在处理…") : submitTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(InkButtonStyle())
        .accessibilityIdentifier("submit-authentication")
        .disabled(!canSubmit)
    }

    private var submitTitle: String {
        switch method {
        case .password, .code: L10n.text("继续")
        case .signup, .federatedSignup: L10n.text("注册并登录")
        case .reset: L10n.text("重置密码")
        }
    }

    private var accountField: some View {
        let placeholder = switch (stage, method) {
        case (.methods, _): accountLabel
        case (_, .federatedSignup): accountLabel
        default: L10n.text("请输入\(accountLabel)")
        }
        return fieldCapsule {
            TextField(placeholder, text: $account, prompt: Text(placeholder).foregroundStyle(CoveyColor.inputHint))
                .accessibilityLabel(accountLabel)
                .textContentType(method == .federatedSignup ? .emailAddress : .username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.emailAddress)
                .submitLabel(method == .federatedSignup && !codeSent ? .done : .next)
                .focused($focusedField, equals: .account)
                .frame(minHeight: 44)
                .onSubmit {
                    if stage == .methods { continueWithAccount() }
                    else if method == .federatedSignup { focusedField = codeSent ? .code : nil }
                    else if isRegistering { focusedField = .username }
                    else if needsPassword { focusedField = passwordFocus }
                    else if needsCode { focusedField = .code }
                }
        }
    }

    /// Sign-up profile photo: required, sent as a 128 px JPEG with the registration.
    private var avatarField: some View {
        HStack(spacing: 14) {
            PhotosPicker(selection: $avatarItem, matching: .images) {
                ZStack {
                    Circle().strokeBorder(CoveyColor.stone.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: signupAvatar == nil ? [4, 3] : []))
                    if let image = avatarPreview {
                        Image(uiImage: image).resizable().scaledToFill().clipShape(Circle())
                    } else if avatarLoading {
                        ProgressView()
                    } else {
                        Image(systemName: "camera").foregroundStyle(CoveyColor.stone)
                    }
                }
                .frame(width: 56, height: 56)
                .contentShape(Circle())
            }
            .accessibilityLabel(L10n.text(signupAvatar == nil ? "选择头像" : "更换头像"))
            .accessibilityIdentifier("registration-avatar")
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("头像")).font(.subheadline.weight(.medium))
                Text(L10n.text(signupAvatar == nil ? "注册需要上传一张头像。" : "点按头像可更换。"))
                    .font(.footnote)
                    .foregroundStyle(CoveyColor.stone)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .onChange(of: avatarItem) { _, item in
            guard let item else { return }
            avatarLoading = true
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                let encoded = data.flatMap(AvatarEncoder.dataURL(from:))
                await MainActor.run {
                    avatarLoading = false
                    if let encoded { signupAvatar = encoded; notice = nil }
                    else { notice = L10n.text("头像格式不支持或图片过大，请换一张图片。") }
                }
            }
        }
    }

    private var avatarPreview: UIImage? {
        guard let signupAvatar, let comma = signupAvatar.firstIndex(of: ","),
              let data = Data(base64Encoded: String(signupAvatar[signupAvatar.index(after: comma)...])) else { return nil }
        return UIImage(data: data)
    }

    private var usernameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldCapsule {
                TextField(L10n.text("用户名"), text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(needsCode || needsPassword ? .next : .go)
                    .focused($focusedField, equals: .username)
                    .accessibilityIdentifier("registration-username")
                    .frame(minHeight: 44)
                    .onSubmit {
                        if method == .signup { focusedField = passwordFocus }
                        else if canSubmit { submit() }
                        else if needsFederatedEmail { focusedField = codeSent ? .code : .account }
                    }
            }
            Text(L10n.text("用户名需为 2–32 位字母、数字、下划线或连字符。"))
                .font(.footnote)
                .foregroundStyle(CoveyColor.stone)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private var passwordField: some View {
        let label = method == .password ? L10n.text("密码") : L10n.text("新密码")
        let placeholder = method == .password ? L10n.text("请输入密码") : L10n.text("新密码（8 至 128 位）")
        let prompt = method == .password ? Text(placeholder).foregroundStyle(CoveyColor.authSecondary) : nil
        return fieldCapsule {
            HStack(spacing: 4) {
                ZStack {
                    SecureField(placeholder, text: $password, prompt: prompt)
                        .focused($focusedField, equals: .password)
                        .opacity(passwordVisible ? 0 : 1)
                        .allowsHitTesting(!passwordVisible)
                        .accessibilityHidden(passwordVisible)
                        .accessibilityLabel(label)
                    TextField(placeholder, text: $password, prompt: prompt)
                        .focused($focusedField, equals: .visiblePassword)
                        .opacity(passwordVisible ? 1 : 0)
                        .allowsHitTesting(passwordVisible)
                        .accessibilityHidden(!passwordVisible)
                        .accessibilityLabel(label)
                }
                .textContentType(method == .password ? .password : .newPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(needsCode ? .next : .go)
                .frame(minHeight: 44)
                .onSubmit {
                    if needsCode { focusedField = .code }
                    else if canSubmit {
                        CoveyHaptics.tap()
                        submit()
                    }
                }
                Button {
                    CoveyHaptics.selection()
                    let wasEditing = focusedField == passwordFocus
                    passwordVisible.toggle()
                    if wasEditing { focusedField = passwordFocus }
                } label: {
                    Image(systemName: passwordVisible ? "eye.slash" : "eye")
                        .foregroundStyle(CoveyColor.stone)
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
                codeInput
                codeDeliveryButton.fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var codeInput: some View {
        let placeholder = L10n.text("六位邮箱验证码")
        let prompt = method == .code ? Text(placeholder).foregroundStyle(CoveyColor.authSecondary) : nil
        return TextField(placeholder, text: $code, prompt: prompt)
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
                    CoveyHaptics.tap()
                    submit()
                }
            }
    }

    private var codeDeliveryButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let remaining = max(0, Int(ceil(cooldownUntil.timeIntervalSince(timeline.date))))
            Button {
                CoveyHaptics.tap()
                requestCode()
            } label: {
                if method == .code, remaining > 0 {
                    HStack(spacing: 8) {
                        Text(L10n.text("重新发送"))
                        Text(L10n.text("\(remaining) 秒")).monospacedDigit()
                    }
                } else {
                    Text(remaining > 0 ? L10n.text("\(remaining) 秒") : codeSent ? L10n.text("重新发送") : L10n.text("获取验证码"))
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(CoveyColor.accentText)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier(method == .code ? "resend-login-code" : "send-account-code")
            .disabled(!emailValid || remaining > 0 || busy || model.isSigningOut || (method == .signup && (!passwordValid || !usernameValid)))
        }
    }

    @ViewBuilder
    private var statusNotice: some View {
        if let notice {
            Text(notice)
                .font(.subheadline)
                .foregroundStyle(CoveyColor.faint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fieldCapsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.system(size: 16))
            .padding(.horizontal, 13)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(CoveyColor.paper, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(CoveyColor.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    private func authorizeAfterTerms(includingQQ: Bool = false, _ action: @escaping () -> Void) {
        guard !busy, !appleAuthorization.working, !model.isSigningOut else { return }
        agreementIncludesQQ = includingQQ && !hasAgreedToQQPrivacy
        if hasAgreedToTerms && !agreementIncludesQQ {
            action()
        } else {
            focusedField = nil
            agreementAction = action
            if showsSignInFlow {
                withAnimation(CoveyMotion.page(reduceMotion: reduceMotion)) { showAgreement = true }
            } else {
                showAgreement = true
                showsSignInFlow = true
            }
        }
    }

    private func acceptAgreement() {
        guard let action = agreementAction else { return }
        CoveyHaptics.tap()
        hasAgreedToTerms = true
        if agreementIncludesQQ { hasAgreedToQQPrivacy = true }
        agreementAction = nil
        if stage == .entry {
            afterFlowDismissal = action
            showsSignInFlow = false
        } else {
            withAnimation(CoveyMotion.page(reduceMotion: reduceMotion)) { showAgreement = false }
            action()
        }
    }

    private func declineAgreement() {
        agreementAction = nil
        agreementIncludesQQ = false
        if stage == .entry {
            showsSignInFlow = false
        } else {
            withAnimation(CoveyMotion.page(reduceMotion: reduceMotion)) { showAgreement = false }
        }
    }

    private func continueWithAccount() {
        guard stage == .methods, !cleanAccount.isEmpty else { return }
        let submitted = cleanAccount
        let identity = model.identityGeneration
        authorizeAfterTerms {
            perform(requiresForm: false) {
                let service = try model.authenticationService()
                let exists = try await service.accountExists(submitted)
                try Task.checkCancellation()
                guard stage == .methods, submitted == cleanAccount, identity == model.identityGeneration else { throw CancellationError() }
                if !exists, !emailValid {
                    model.showError()
                    return
                }
                clearFormCredentials()
                withAnimation(CoveyMotion.page(reduceMotion: reduceMotion)) {
                    if exists {
                        method = emailValid ? .code : .password
                    } else {
                        method = .signup
                    }
                    stage = .form
                }
                if method == .code, currentLoginCode == nil {
                    try await sendFormCode(using: service, context: formContext)
                }
            }
        }
    }

    private func useEmailCode() {
        guard method == .password, emailValid, !busy else { return }
        CoveyHaptics.selection()
        chooseMethod(.code)
        if currentLoginCode == nil { requestCode() }
    }

    private func beginFederatedSignup(_ proof: FederatedRegistration) {
        guard stage != .form, hasAgreedToTerms, !model.isSigningOut else { return }
        clearSensitiveFields()
        registration = PendingRegistration(proof: proof, identity: model.identityGeneration)
        withAnimation(CoveyMotion.page(reduceMotion: reduceMotion)) {
            method = .federatedSignup
            stage = .form
        }
        showsSignInFlow = true
    }

    private func signInWithGoogle(_ window: UIWindow) {
        guard stage != .form else { return }
        CoveyHaptics.tap()
        let identity = model.identityGeneration
        authorizeAfterTerms {
            perform(requiresForm: false) {
                let service = try model.authenticationService()
                let challenge = try await service.googleChallenge()
                try Task.checkCancellation()
                guard identity == model.identityGeneration else { throw CancellationError() }
                let token = try await GoogleAccountSignIn.identityToken(in: window, nonce: challenge.nonceHash)
                guard identity == model.identityGeneration else { throw CancellationError() }
                let result = try await service.googleSignIn(identityToken: token, challengeID: challenge.id)
                try await acceptProviderSignIn(result, service: service, identity: identity)
            }
        }
    }

    private func signInWithApple(_ window: UIWindow) {
        authorizeAfterTerms {
            appleAuthorization.start(model: model, linking: false, window: window,
                                     onRegistration: beginFederatedSignup)
        }
    }

    private func signInWithPasskey() {
        guard stage == .methods else { return }
        CoveyHaptics.tap()
        let identity = model.identityGeneration
        authorizeAfterTerms {
            perform(requiresForm: false) {
                guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .flatMap(\.windows).first(where: \.isKeyWindow) else { throw PasskeySignIn.Failure.unavailable }
                let service = try model.authenticationService()
                let session: AuthSession
                do {
                    session = try await service.passkeySignIn(anchor: window, language: L10n.language.resolved().rawValue)
                } catch PasskeySignIn.Failure.canceled {
                    throw CancellationError()
                }
                try Task.checkCancellation()
                guard identity == model.identityGeneration else { throw CancellationError() }
                try await model.acceptSession(session, from: service.baseURL, rememberPasswordAccount: false)
                if model.account?.banned == true { returnToEntry() }
            }
        }
    }

    private func signInWithGitHub(_ window: UIWindow) {
        guard stage != .form else { return }
        CoveyHaptics.tap()
        let identity = model.identityGeneration
        authorizeAfterTerms {
            perform(requiresForm: false) {
                let service = try model.authenticationService()
                let flow = try await service.beginGitHubSignIn()
                try Task.checkCancellation()
                guard identity == model.identityGeneration else { throw CancellationError() }
                let callback = try await gitHubAuthorization.authorize(flow.authorization_url, in: window)
                try Task.checkCancellation()
                guard identity == model.identityGeneration else { throw CancellationError() }
                let result = try await service.completeGitHubSignIn(flow, callback: callback)
                try await acceptProviderSignIn(result, service: service, identity: identity)
            }
        }
    }

    private func signInWithQQ() {
        guard stage == .methods else { return }
        CoveyHaptics.tap()
        let identity = model.identityGeneration
        authorizeAfterTerms(includingQQ: true) {
            perform(requiresForm: false) {
                let service = try model.authenticationService()
                let token = try await QQAccountSignIn.shared.accessToken()
                try Task.checkCancellation()
                guard identity == model.identityGeneration else { throw CancellationError() }
                let result = try await service.qqSignIn(accessToken: token)
                try await acceptProviderSignIn(result, service: service, identity: identity)
            }
        }
    }

    private func acceptProviderSignIn(_ result: FederatedAuthResult, service: AuthService, identity: Int) async throws {
        if let proof = try await model.acceptFederatedAuthorization(result, from: service.baseURL, expectedIdentity: identity) {
            beginFederatedSignup(proof)
            CoveyHaptics.success()
        }
    }

    private func chooseMethod(_ selected: Method) {
        guard selected != method else { return }
        if formHistory.last == selected {
            formHistory.removeLast()
        } else {
            formHistory.append(method)
        }
        switchMethod(selected)
    }

    private func switchMethod(_ selected: Method) {
        clearFormCredentials()
        withAnimation(CoveyMotion.page(reduceMotion: reduceMotion)) {
            method = selected
        }
    }

    private func returnToEntry() {
        cancel()
        appleAuthorization.cancel()
        focusedField = nil
        afterFlowDismissal = nil
        agreementAction = nil
        if showsSignInFlow { showsSignInFlow = false }
        else { finishFlowDismissal() }
    }

    private func finishFlowDismissal() {
        let action = afterFlowDismissal
        afterFlowDismissal = nil
        agreementAction = nil
        showAgreement = false
        agreementIncludesQQ = false
        showHelp = false
        stage = .entry
        clearSensitiveFields()
        action?()
    }

    private func back() {
        guard stage == .form, quickAccount == nil else { returnToEntry(); return }
        cancel()
        if let previous = formHistory.popLast() {
            switchMethod(previous)
            return
        }
        clearFormCredentials()
        withAnimation(CoveyMotion.page(reduceMotion: reduceMotion)) { stage = .methods }
    }

    private func closeAuthentication() {
        guard canCloseAuthentication else { return }
        returnToEntry()
        model.sheet = nil
    }

    private func clearSensitiveFields() {
        account = ""
        formHistory.removeAll()
        clearFormCredentials()
    }

    private func clearFormCredentials() {
        focusedField = nil
        quickAccount = nil
        username = ""
        signupAvatar = nil
        avatarItem = nil
        password = ""
        code = ""
        formCodeSent = false
        passwordVisible = false
        resetChallenge = nil
        registration = nil
        notice = nil
    }

    private func checkContext(_ context: FormContext) throws {
        try Task.checkCancellation()
        guard stage == .form, hasAgreedToTerms, context == formContext else { throw CancellationError() }
    }

    private func submit() {
        guard stage == .form, canSubmit else { return }
        authorizeAfterTerms { submitApproved() }
    }

    private func submitApproved() {
        let context = formContext
        let submittedUsername = AuthInputPolicy.username(username)
        let submittedAvatar = signupAvatar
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
                guard let submittedUsername, let submittedAvatar else { throw CancellationError() }
                session = try await service.signUp(email: context.account, username: submittedUsername, avatar: submittedAvatar,
                                                   code: submittedCode, password: submittedPassword)
            case .federatedSignup:
                guard let submittedUsername, let submittedAvatar, let registration, registration.identity == model.identityGeneration else {
                    throw CancellationError()
                }
                session = try await service.completeRegistration(registration.proof, username: submittedUsername, avatar: submittedAvatar,
                                                                  email: context.account, code: submittedCode)
            case .reset:
                try await service.resetPassword(email: context.account, code: submittedCode, password: submittedPassword)
                try checkContext(context)
                chooseMethod(.password)
                notice = L10n.text("密码已重置，请使用新密码登录。")
                UIAccessibility.post(notification: .announcement, argument: notice)
                return
            }
            try checkContext(context)
            try await model.acceptSession(session, from: service.baseURL,
                                          rememberPasswordAccount: context.method == .password || context.method == .signup)
            try Task.checkCancellation()
            if model.account?.banned == true {
                returnToEntry()
            }
        }
    }

    private func requestCode() {
        guard stage == .form, needsCode, !busy, !model.isSigningOut, emailValid,
              method != .signup || (passwordValid && usernameValid), cooldownUntil <= Date() else { return }
        authorizeAfterTerms { requestApprovedCode() }
    }

    private func requestApprovedCode() {
        focusedField = nil
        let context = formContext
        if method == .reset {
            resetChallenge = ResetChallenge(context: context)
        } else {
            perform {
                let service = try model.authenticationService()
                try await sendFormCode(using: service, context: context)
            }
        }
    }

    private func sendFormCode(using service: AuthService, context: FormContext) async throws {
        try checkContext(context)
        if context.method == .federatedSignup {
            guard let registration, registration.identity == model.identityGeneration else { throw CancellationError() }
            try await service.sendQQRegistrationCode(registration.proof, email: context.account)
        } else {
            do {
                try await service.sendCode(email: context.account, purpose: context.method == .signup ? .signup : .login)
            } catch ChatError.http(429, "email_cooldown", _) where context.method == .code {
                try checkContext(context)
                loginCodeDelivery = LoginCodeDelivery(context: context, sentAt: currentLoginCode?.sentAt,
                                                      resendAt: Date().addingTimeInterval(60))
                return
            }
        }
        try checkContext(context)
        didSendCode()
    }

    private func continueAfterVerification(_ token: String, challenge: ResetChallenge) {
        guard resetChallenge?.id == challenge.id else { return }
        resetChallenge = nil
        guard stage == .form, method == .reset, challenge.context == formContext,
              !busy, !model.isSigningOut, cooldownUntil <= Date(), hasAgreedToTerms else { return }
        guard !token.isEmpty, token.count <= 2048, token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            model.showError()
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
        let sentAt = Date()
        if method == .code {
            loginCodeDelivery = LoginCodeDelivery(context: formContext, sentAt: sentAt, resendAt: sentAt.addingTimeInterval(60))
        } else {
            formCodeCooldown = sentAt.addingTimeInterval(60)
            formCodeSent = true
        }
        code = ""
        UIAccessibility.post(notification: .announcement, argument: L10n.text("验证码请求已提交，请查看邮箱及垃圾邮件文件夹。"))
    }

    private func perform(requiresForm: Bool = true, _ action: @escaping @MainActor () async throws -> Void) {
        guard !busy, !appleAuthorization.working, !model.isSigningOut else { return }
        if requiresForm {
            guard stage == .form, hasAgreedToTerms else { return }
        }
        let id = UUID()
        operationID = id
        busy = true
        focusedField = nil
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
                if method == .federatedSignup, case ChatError.http(_, let code, _) = error,
                   code == "registration_expired" || code == "identity_registered" {
                    model.show(error)
                    back()
                    return
                }
                _ = await model.recoverChinaLoginRoute(after: error)
                guard operationID == id, !Task.isCancelled else { return }
                model.show(error)
            }
        }
    }

    private func cancel() {
        operation?.cancel()
        operation = nil
        operationID = nil
        busy = false
    }
}

private struct LoginPillStyle: ButtonStyle {
    @ScaledMetric(relativeTo: .body) private var titleSize = LoginProviderButton.titlePointSize

    let outlined: Bool
    let height: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: titleSize, weight: .medium))
            .foregroundStyle(outlined ? Color.primary : Color(uiColor: .systemBackground))
            .frame(maxWidth: .infinity, minHeight: height)
            .background(outlined ? Color(uiColor: .systemBackground) : Color.primary, in: Capsule())
            .overlay {
                if outlined { Capsule().strokeBorder(CoveyColor.line, lineWidth: 1).allowsHitTesting(false) }
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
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
