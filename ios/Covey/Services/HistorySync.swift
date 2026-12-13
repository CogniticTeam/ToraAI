import CryptoKit
import Foundation

/// End-to-end encryption for chat-history sync with Covey for desktop. The format matches
/// `packages/core/src/asapi/history-sync-crypto.js`:
///
/// - subkeys: HMAC-SHA256(K, "covey-sync-enc-v1" | "covey-sync-id-v1" | "covey-sync-check-v1")
/// - record id: base64url(HMAC-SHA256(idKey, recordKey)), recordKey "c:<conv>" or "m:<conv>:<msg>"
/// - payload: base64url(nonce ‖ AES-256-GCM ciphertext ‖ tag), additional data = record id
/// - key grant: wrapKey = HMAC-SHA256(ECDH shared secret, "covey-sync-wrap-v1"), AAD = device id
/// - pairing code: SHA-256(raw public key), first 4 bytes big-endian mod 1 000 000
enum HistorySyncCrypto {
    struct Keys: Sendable {
        let encryption: SymmetricKey
        let identifier: SymmetricKey
        let keyCheck: String

        func recordID(_ recordKey: String) -> String {
            Data(HMAC<SHA256>.authenticationCode(for: Data(recordKey.utf8), using: identifier)).base64URL
        }
        func seal(_ value: HistorySyncRecord, id: String) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let sealed = try AES.GCM.seal(try encoder.encode(value), using: encryption, authenticating: Data(id.utf8))
            guard let combined = sealed.combined else { throw ChatError.storage }
            return combined.base64URL
        }
        func open(_ payload: String, id: String) throws -> HistorySyncRecord {
            guard let data = Data(base64URL: payload) else { throw ChatError.storage }
            let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: encryption, authenticating: Data(id.utf8))
            return try JSONDecoder().decode(HistorySyncRecord.self, from: plain)
        }
    }

    static func keys(_ syncKey: Data) -> Keys {
        let key = SymmetricKey(data: syncKey)
        func derive(_ label: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8), using: key)) }
        return Keys(encryption: SymmetricKey(data: derive("covey-sync-enc-v1")),
                    identifier: SymmetricKey(data: derive("covey-sync-id-v1")),
                    keyCheck: derive("covey-sync-check-v1").base64URL)
    }

    static func newSyncKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    private static func wrapKey(privateKey: P256.KeyAgreement.PrivateKey, publicKey: String) throws -> SymmetricKey {
        guard let raw = Data(base64URL: publicKey) else { throw ChatError.storage }
        let other = try P256.KeyAgreement.PublicKey(x963Representation: raw)
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: other).withUnsafeBytes { Data($0) }
        return SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data("covey-sync-wrap-v1".utf8), using: SymmetricKey(data: secret))))
    }

    static func wrap(_ syncKey: Data, privateKey: P256.KeyAgreement.PrivateKey, targetPublicKey: String, targetDevice: String) throws -> String {
        let sealed = try AES.GCM.seal(syncKey, using: try wrapKey(privateKey: privateKey, publicKey: targetPublicKey), authenticating: Data(targetDevice.utf8))
        guard let combined = sealed.combined else { throw ChatError.storage }
        return combined.base64URL
    }

    static func unwrap(_ wrapped: String, privateKey: P256.KeyAgreement.PrivateKey, senderPublicKey: String, device: String) throws -> Data {
        guard let data = Data(base64URL: wrapped) else { throw ChatError.storage }
        let key = try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: try wrapKey(privateKey: privateKey, publicKey: senderPublicKey),
                                   authenticating: Data(device.utf8))
        guard key.count == 32 else { throw ChatError.storage }
        return key
    }

    static func publicKey(_ privateKey: P256.KeyAgreement.PrivateKey) -> String { privateKey.publicKey.x963Representation.base64URL }

    static func pairingCode(_ publicKey: String) -> String {
        guard let raw = Data(base64URL: publicKey) else { return "------" }
        let digest = Array(SHA256.hash(data: raw))
        let value = (UInt32(digest[0]) << 24) | (UInt32(digest[1]) << 16) | (UInt32(digest[2]) << 8) | UInt32(digest[3])
        return String(format: "%06u", value % 1_000_000)
    }
}

/// One plaintext record: a conversation header (`t == "c"`) or a message (`t == "m"`).
struct HistorySyncRecord: Codable, Equatable, Sendable {
    var t: String
    var id: String
    var conv: String?
    var title: String?
    var origin: String?
    var kind: String?
    var role: String?
    var text: String?
    var tools: String?
    var from: String?
    var status: String?
    var run: Bool?
    var createdAt: String?
    var updatedAt: String?

    var recordKey: String { t == "c" ? "c:\(id)" : "m:\(conv ?? ""):\(id)" }

    /// Hash of everything but the timestamp, to tell real changes from a round trip.
    var digest: String {
        var copy = self
        copy.updatedAt = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: (try? encoder.encode(copy)) ?? Data())).base64URL
    }
}

struct HistorySyncDevice: Decodable, Identifiable, Sendable {
    let device_id: String
    let name: String
    let platform: String
    let public_key: String
    let trusted: Bool
    var id: String { device_id }
}

struct HistorySyncRemoteStatus: Decodable, Sendable {
    struct Device: Decodable, Sendable { let trusted: Bool; let granted: Bool }
    let enabled: Bool
    let keyCheck: String?
    let bytes: Int
    let limit: Int
    let device: Device?
    let devices: [HistorySyncDevice]
}

/// The account service's `/sync/*` endpoints. Every call names this device.
struct HistorySyncAPI: Sendable {
    let client: HTTPClient
    let baseURL: URL
    let token: String
    let device: String

    struct OK: Decodable { let ok: Bool }
    struct Grant: Decodable { let wrapped: String; let senderKey: String }
    struct Item: Codable, Sendable { let id: String; var seq: Int?; var deleted: Bool?; var payload: String? }
    struct Page: Decodable { let items: [Item]; let seq: Int; let more: Bool }

    private func url(_ path: String, _ items: [URLQueryItem] = []) -> URL {
        baseURL.appending(path: path).appending(queryItems: [.init(name: "device", value: device)] + items)
    }
    private func post<T: Decodable>(_ path: String, _ body: [String: Any]) async throws -> T {
        var value = body
        value["device"] = device
        return try await client.json(at: baseURL.appending(path: path), method: "POST", token: token,
                                     body: try JSONSerialization.data(withJSONObject: value), timeout: 30)
    }

    func status() async throws -> HistorySyncRemoteStatus { try await client.json(at: url("sync/status"), token: token) }
    func setup(publicKey: String, keyCheck: String, name: String) async throws {
        let _: OK = try await post("sync/setup", ["publicKey": publicKey, "keyCheck": keyCheck, "name": name, "platform": "ios"])
    }
    func register(publicKey: String, name: String) async throws {
        let _: OK = try await post("sync/devices", ["publicKey": publicKey, "name": name, "platform": "ios"])
    }
    func grant() async throws -> Grant { try await client.json(at: url("sync/grant"), token: token) }
    func approve(target: HistorySyncDevice, wrapped: String, senderKey: String) async throws {
        let _: OK = try await post("sync/grants", ["target": target.device_id, "targetKey": target.public_key, "wrapped": wrapped, "senderKey": senderKey])
    }
    func remove(_ target: String) async throws {
        let _: OK = try await client.json(at: url("sync/devices/" + target), method: "DELETE", token: token)
    }
    func reset() async throws { let _: OK = try await post("sync/reset", [:]) }
    func push(_ items: [Item]) async throws {
        let encoded = try JSONEncoder().encode(items)
        let list = try JSONSerialization.jsonObject(with: encoded)
        let _: OK = try await post("sync/push", ["items": list])
    }
    func pull(since: Int) async throws -> Page {
        try await client.json(at: url("sync/pull", [.init(name: "since", value: String(since))]), token: token, timeout: 30)
    }
}

/// Sync bookkeeping kept on this device (not secret: no keys, no message text).
struct HistorySyncState: Codable, Sendable {
    struct Known: Codable, Sendable { var id: String; var hash: String }
    var enabled = false
    var since = 0
    var records: [String: Known] = [:]
    var lastSync: Date?
}

extension HistorySyncRecord {
    static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static func string(_ date: Date) -> String { dateFormatter.string(from: date) }
    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        return dateFormatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

/// A stable UUID for an id that came from another device in a non-UUID form.
func historySyncUUID(_ remote: String) -> UUID {
    if let value = UUID(uuidString: remote) { return value }
    var bytes = Array(SHA256.hash(data: Data(("covey-sync:" + remote).utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x80
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                       bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
}
