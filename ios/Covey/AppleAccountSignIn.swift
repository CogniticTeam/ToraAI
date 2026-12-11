import SwiftUI
import AuthenticationServices
import UIKit

@MainActor
final class AppleAccountAuthorization: NSObject, ObservableObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    @Published private(set) var working = false
    private weak var model: AppModel?
    private weak var window: UIWindow?
    private var authorization: ASAuthorizationController?
    private var challenge: ProviderAuthChallenge?
    private var identity = 0
    private var linking = false
    private var deletionCode: String?
    private var onRegistration: ((FederatedRegistration) -> Void)?
    private var operation: UUID?
    private var work: Task<Void, Never>?

    func start(model: AppModel, linking: Bool, window: UIWindow?, deletionCode: String? = nil,
               onRegistration: ((FederatedRegistration) -> Void)? = nil) {
        guard !working, !model.isSigningOut else { return }
        guard let window else {
            model.showError()
            return
        }
        CoveyHaptics.tap()
        self.model = model; self.window = window; self.linking = linking; self.deletionCode = deletionCode
        self.onRegistration = onRegistration
        identity = model.identityGeneration
        let id = UUID(); operation = id; working = true
        work = Task { @MainActor [weak self, weak model] in
            guard let self, let model else { return }
            do {
                let challenge: ProviderAuthChallenge
                if deletionCode != nil { challenge = try await model.appleDeletionChallenge() }
                else { challenge = try await model.appleAuthorizationChallenge(linking: linking) }
                guard !Task.isCancelled, self.operation == id, model.identityGeneration == self.identity else { throw CancellationError() }
                self.challenge = challenge
                let request = ASAuthorizationAppleIDProvider().createRequest()
                request.requestedScopes = deletionCode == nil ? [.email] : []
                request.state = challenge.id
                request.nonce = challenge.nonceHash
                let controller = ASAuthorizationController(authorizationRequests: [request])
                controller.delegate = self; controller.presentationContextProvider = self
                self.authorization = controller
                controller.performRequests()
            } catch { await self.failServiceRequest(error, model: model, operation: id) }
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window ?? ASPresentationAnchor() }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard self.authorization === controller, let id = operation else { return }
        // The signed token's nonce still binds the response to the server challenge if Apple omits state.
        guard let model, let challenge,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              credential.state == nil || credential.state == challenge.id,
              let data = credential.identityToken, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            fail(AuthorizationFailure.invalid, operation: id)
            return
        }
        let linking = self.linking, identity = self.identity, deletionCode = self.deletionCode
        let authorizationCode = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        work = Task { @MainActor [weak self, weak model] in
            guard let self, self.operation == id else { return }
            guard let model, model.identityGeneration == identity else { self.finish(); return }
            do {
                let registration: FederatedRegistration?
                if let deletionCode {
                    guard let authorizationCode, !authorizationCode.isEmpty else { throw AuthorizationFailure.invalid }
                    try await model.deleteOwnAccount(code: deletionCode, appleProof: AppleDeletionProof(challengeID: challenge.id, identityToken: token, authorizationCode: authorizationCode))
                    registration = nil
                } else {
                    registration = try await model.completeAppleAuthorization(identityToken: token, challengeID: challenge.id, linking: linking, expectedIdentity: identity)
                }
                guard self.operation == id else { return }
                let onRegistration = self.onRegistration
                self.finish()
                if let registration { onRegistration?(registration) }
                CoveyHaptics.success()
            } catch { await self.failServiceRequest(error, model: model, operation: id) }
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if self.authorization === controller, let id = operation { fail(error, operation: id) }
    }

    func cancel() { operation = nil; work?.cancel(); work = nil; authorization?.cancel(); finish() }
    private func finish() {
        operation = nil
        working = false
        authorization = nil
        challenge = nil
        deletionCode = nil
        onRegistration = nil
        work = nil
    }
    private func failServiceRequest(_ error: Error, model: AppModel, operation id: UUID) async {
        guard operation == id else { return }
        if !linking, deletionCode == nil, await model.recoverChinaLoginRoute(after: error) {
            guard operation == id, !Task.isCancelled else { return }
            model.show(error)
            finish()
        } else {
            fail(error, operation: id)
        }
    }
    private func fail(_ error: Error, operation id: UUID) {
        guard operation == id else { return }
        let cancelled = error is CancellationError || (error as? ASAuthorizationError)?.code == .canceled
        if !cancelled {
            model?.show(error)
            CoveyHaptics.warning()
        }
        finish()
    }

    private enum AuthorizationFailure: Error { case invalid }
}

struct AppleAccountButton: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @ObservedObject var authorization: AppleAccountAuthorization
    let model: AppModel
    var linking = false
    var enabled = true
    var deletionCode: String? = nil
    var onRegistration: ((FederatedRegistration) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    private var isAccountLinkAction: Bool { linking && deletionCode == nil }

    func makeUIView(context: Context) -> UIControl {
        let button: UIControl
        if isAccountLinkAction {
            button = UIButton(type: .system)
        } else {
            let style: ASAuthorizationAppleIDButton.Style
            if colorScheme == .dark {
                style = .white
            } else {
                style = linking ? .black : .whiteOutline
            }
            let appleButton = ASAuthorizationAppleIDButton(
                authorizationButtonType: .continue,
                authorizationButtonStyle: style
            )
            appleButton.cornerRadius = linking ? 24 : 28
            button = appleButton
        }
        button.addTarget(context.coordinator, action: #selector(Coordinator.press(_:)), for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: UIControl, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = isEnabled && enabled && !authorization.working
        button.accessibilityIdentifier = linking ? "apple-link-account" : "apple-sign-in"
        if let linkButton = button as? UIButton, isAccountLinkAction {
            var configuration = UIButton.Configuration.filled()
            configuration.title = L10n.text("绑定Apple账户")
            configuration.image = UIImage(systemName: "apple.logo")
            configuration.imagePadding = 7
            configuration.cornerStyle = .medium
            configuration.baseBackgroundColor = colorScheme == .dark ? .white : .black
            configuration.baseForegroundColor = colorScheme == .dark ? .black : .white
            linkButton.configuration = configuration
        }
    }
    @MainActor final class Coordinator: NSObject {
        var parent: AppleAccountButton
        init(_ parent: AppleAccountButton) { self.parent = parent }
        @objc func press(_ button: UIControl) {
            let parent = self.parent
            let window = button.window
            parent.authorization.start(model: parent.model, linking: parent.linking, window: window,
                                       deletionCode: parent.deletionCode, onRegistration: parent.onRegistration)
        }
    }
}
