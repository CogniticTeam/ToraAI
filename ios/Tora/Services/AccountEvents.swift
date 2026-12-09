import Foundation

/// The account's live event stream (`/account/events`). The server sends `account-changed` when an
/// administrator or automatic enforcement bans or restores the account.
enum AccountEvents {
    private struct Event: Decodable { let type: String }

    /// Returns when the connection closes; throws if it fails. Calls `onChange` for each account change.
    static func listen(at url: URL, onChange: @escaping @MainActor () async -> Void) async throws {
        let session = URLSession(configuration: .ephemeral)
        let socket = session.webSocketTask(with: url)
        socket.resume()
        // The server answers "ping" with "pong"; this keeps proxies from closing an idle connection.
        let keepAlive = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(25)) } catch { return }
                try? await socket.send(.string("ping"))
            }
        }
        defer {
            keepAlive.cancel()
            socket.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                guard case .string(let text) = try await socket.receive(),
                      let event = try? JSONDecoder().decode(Event.self, from: Data(text.utf8)) else { continue }
                if event.type == "account-changed" { await onChange() }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }
}
