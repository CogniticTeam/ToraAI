import SwiftUI
import AuthenticationServices
import CryptoKit
import UIKit

@MainActor
final class AppleAccountAuthorization: NSObject, ObservableObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    @Published private(set) var working = false
    private weak var model: AppModel?
    private weak var window: UIWindow?
    private var authorization: ASAuthorizationController?
    private var challenge: AppleAuthChallenge?
    private var identity = 0
    private var linking = false
    private var operation: UUID?
    private var work: Task<Void, Never>?

    func start(model: AppModel, linking: Bool, window: UIWindow?) {
        guard !working, !model.isSigningOut, let window else { return }
        ToraHaptics.tap()
        self.model = model; self.window = window; self.linking = linking
        identity = model.identityGeneration
        let id = UUID(); operation = id; working = true
        work = Task { @MainActor [weak self, weak model] in
            guard let self, let model else { return }
            do {
                let challenge = try await model.appleAuthorizationChallenge(linking: linking)
                guard !Task.isCancelled, self.operation == id, model.identityGeneration == self.identity else { throw CancellationError() }
                self.challenge = challenge
                let request = ASAuthorizationAppleIDProvider().createRequest()
                request.requestedScopes = [.email]
                request.state = challenge.id
                request.nonce = SHA256.hash(data: Data(challenge.nonce.utf8)).map { String(format: "%02x", $0) }.joined()
                let controller = ASAuthorizationController(authorizationRequests: [request])
                controller.delegate = self; controller.presentationContextProvider = self
                self.authorization = controller
                controller.performRequests()
            } catch { self.fail(error, operation: id) }
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window ?? ASPresentationAnchor() }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let id = operation, let model, let challenge,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              credential.state == challenge.id,
              let data = credential.identityToken, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            if let id = operation { fail(AuthorizationFailure.invalid, operation: id) }; return
        }
        let linking = self.linking, identity = self.identity
        work = Task { @MainActor [weak self, weak model] in
            guard let self, let model else { return }
            do {
                try await model.completeAppleAuthorization(identityToken: token, challengeID: challenge.id, linking: linking, expectedIdentity: identity)
                guard self.operation == id else { return }
                self.finish(); ToraHaptics.success()
            } catch { self.fail(error, operation: id) }
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if let id = operation { fail(error, operation: id) }
    }

    func cancel() { operation = nil; work?.cancel(); work = nil; authorization?.cancel(); finish() }
    private func finish() { operation = nil; working = false; authorization = nil; challenge = nil; work = nil }
    private func fail(_ error: Error, operation id: UUID) {
        guard operation == id else { return }
        let cancelled = error is CancellationError || (error as? ASAuthorizationError)?.code == .canceled
        if !cancelled { model?.banner = AuthService.appleMessage(for: error); ToraHaptics.warning() }
        finish()
    }
    private enum AuthorizationFailure: Error { case invalid }
}

struct AppleAccountButton: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var authorization: AppleAccountAuthorization
    let model: AppModel
    var linking = false
    var enabled = true
    var authorize: () -> Bool = { true }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(authorizationButtonType: linking ? .continue : .signIn, authorizationButtonStyle: colorScheme == .dark ? .white : .black)
        button.cornerRadius = 24
        button.addTarget(context.coordinator, action: #selector(Coordinator.press(_:)), for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = enabled && !authorization.working
        button.accessibilityIdentifier = linking ? "apple-link-account" : "apple-sign-in"
    }
    @MainActor final class Coordinator: NSObject {
        var parent: AppleAccountButton
        init(_ parent: AppleAccountButton) { self.parent = parent }
        @objc func press(_ button: ASAuthorizationAppleIDButton) {
            guard parent.authorize() else { return }
            parent.authorization.start(model: parent.model, linking: parent.linking, window: button.window)
        }
    }
}
