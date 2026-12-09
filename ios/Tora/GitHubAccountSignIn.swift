import AuthenticationServices
import SwiftUI
import UIKit

@MainActor
final class GitHubAccountSignIn: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var operation: UUID?
    private weak var window: UIWindow?

    func authorize(_ url: URL, in window: UIWindow) async throws -> URL {
        guard operation == nil else { throw CancellationError() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                operation = id
                self.window = window
                let session = ASWebAuthenticationSession(url: url, callback: .customScheme(GitHubAuthFlow.callbackScheme)) { [weak self] callback, error in
                    Task { @MainActor [weak self] in
                        if let callback {
                            self?.finish(.success(callback), operation: id)
                        } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                            self?.finish(.failure(CancellationError()), operation: id)
                        } else {
                            self?.finish(.failure(GitHubAuthFlow.invalidAuthorization), operation: id)
                        }
                    }
                }
                session.presentationContextProvider = self
                self.session = session
                if !session.start() { finish(.failure(GitHubAuthFlow.invalidAuthorization), operation: id) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(operation: id) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }

    private func cancel(operation id: UUID) {
        guard operation == id else { return }
        session?.cancel()
        finish(.failure(CancellationError()), operation: id)
    }

    private func finish(_ result: Result<URL, Error>, operation id: UUID) {
        guard operation == id else { return }
        let continuation = self.continuation
        self.continuation = nil
        operation = nil
        session = nil
        window = nil
        continuation?.resume(with: result)
    }
}
