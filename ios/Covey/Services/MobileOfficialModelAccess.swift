import CryptoKit
import Foundation
#if os(iOS)
import DeviceCheck
#endif

actor MobileOfficialModelAccess {
    private struct Challenge: Decodable { let challenge: String }
    private struct Proof: Encodable {
        let keyId: String
        let challenge: String
        let attestation: String
    }
    private struct Grant: Codable {
        let grant: String
        let expiresAt: Double
    }

    private let client: HTTPClient
    private let credentials: any CredentialStorage
    private var pending: [String: Task<Grant, Error>] = [:]

    init(client: HTTPClient, credentials: any CredentialStorage) {
        self.client = client
        self.credentials = credentials
    }

    func grant(for origin: URL, sessionToken: String) async throws -> String {
        let scope = try scope(for: origin, sessionToken: sessionToken)
        let now = Date().timeIntervalSince1970 * 1000
        if let saved = try credentials.string(for: scope),
           let grant = try? JSONDecoder().decode(Grant.self, from: Data(saved.utf8)), grant.expiresAt > now + 5_000 {
            return grant.grant
        }
        if let task = pending[scope] { return try await task.value.grant }
        let task = Task { try await Self.enroll(client: client, origin: origin, sessionToken: sessionToken) }
        pending[scope] = task
        defer { pending[scope] = nil }
        let result = try await task.value
        let record = try JSONEncoder().encode(result)
        try credentials.set(String(decoding: record, as: UTF8.self), for: scope)
        return result.grant
    }

    func invalidate(origin: URL, sessionToken: String) {
        guard let scope = try? scope(for: origin, sessionToken: sessionToken) else { return }
        pending.removeValue(forKey: scope)?.cancel()
        try? credentials.set(nil, for: scope)
    }

    private func scope(for origin: URL, sessionToken: String) throws -> String {
        guard CoveyServiceEdition.isOfficialOrigin(origin.absoluteString) else { throw ChatError.invalidURL }
        return "mobile-model-grant." + ChatPreferences.scope(origin.absoluteString + "|" + sessionToken)
    }

    private static func enroll(client: HTTPClient, origin: URL, sessionToken: String) async throws -> Grant {
#if os(iOS)
        let appAttest = DCAppAttestService.shared
        guard appAttest.isSupported else { throw ChatError.invalidResponse(L10n.text("此设备暂不支持官方模型所需的 App 验证。")) }
        let base = origin.appending(path: "mobile/official-models")
        let challenge: Challenge = try await client.json(at: base.appending(path: "challenge"), method: "POST", token: sessionToken)
        let key = try await appAttest.generateKey()
        let hash = Data(SHA256.hash(data: Data(challenge.challenge.utf8)))
        let attestation = try await appAttest.attestKey(key, clientDataHash: hash)
        let proof = Proof(keyId: key, challenge: challenge.challenge, attestation: attestation.base64EncodedString())
        return try await client.json(at: base.appending(path: "attest"), method: "POST", token: sessionToken, body: JSONEncoder().encode(proof))
#else
        throw ChatError.invalidResponse(L10n.text("此设备暂不支持官方模型所需的 App 验证。"))
#endif
    }
}
