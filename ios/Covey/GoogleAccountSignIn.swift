import GoogleSignIn
import UIKit

@MainActor
enum GoogleAccountSignIn {
    static func handle(_ url: URL) {
        _ = GIDSignIn.sharedInstance.handle(url)
    }

    static func identityToken(in window: UIWindow, nonce: String) async throws -> String {
        let signIn = GIDSignIn.sharedInstance
        guard let clientID = signIn.configuration?.clientID, !clientID.isEmpty,
              let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]],
              types.compactMap({ $0["CFBundleURLSchemes"] as? [String] }).joined()
                .contains(clientID.split(separator: ".").reversed().joined(separator: ".")) else {
            throw ChatError.http(503, "google_unavailable", "")
        }
        // Consent and window transitions can replace the controller that owned the tapped button.
        guard var controller = window.rootViewController else {
            throw ChatError.http(401, "google_authorization_invalid", "")
        }
        while let presented = controller.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        guard controller.viewIfLoaded?.window === window, !controller.isBeingDismissed else {
            throw ChatError.http(401, "google_authorization_invalid", "")
        }

        // Covey uses its own session and does not need to retain Google credentials.
        defer { signIn.signOut() }
        do {
            let result = try await signIn.signIn(withPresenting: controller, hint: nil, additionalScopes: nil, nonce: nonce)
            try Task.checkCancellation()
            guard let token = result.user.idToken?.tokenString, !token.isEmpty else {
                throw ChatError.credentials
            }
            return token
        } catch {
            if error is CancellationError || (error as? GIDSignInError)?.code == .canceled {
                throw CancellationError()
            }
            if (error as? GIDSignInError)?.code == .keychain { throw ChatError.credentials }
            if let networkError = error as? URLError { throw networkError }
            if let chatError = error as? ChatError { throw chatError }
            throw ChatError.http(401, "google_authorization_invalid", "")
        }
    }
}
