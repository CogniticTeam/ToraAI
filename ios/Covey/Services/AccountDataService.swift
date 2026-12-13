import Foundation

struct AccountDevice: Decodable, Identifiable, Sendable { let id: String; let name: String; let platform: String; let updated_at: Double }
struct AccountPoll: Decodable, Identifiable, Sendable {
    let id: String; let title: String; let description: String; let type: String
    let maxSelections: Int; let state: String; let myVoteCount: Int?
    let frequency: String; let resultVisibility: String; let endAt: String?
}
struct AccountPollOption: Decodable, Identifiable, Sendable { let id: String; let label: String; let note: String? }
struct AccountPollPage: Decodable, Sendable { let polls: [AccountPoll]; let nextOffset: Int? }
struct AccountPollResults: Decodable, Sendable {
    struct Option: Decodable, Identifiable, Sendable {
        let id: String; let label: String; let votes: Int; let averageScore: Double?
    }
    let participants: Int?
    let options: [Option]
}
struct AccountQuotaOverview: Decodable, Sendable {
    struct Subscription: Decodable, Sendable {
        let planId: String
        let name: String?
        let expiresAt: String
        let source: String?
        var promotionId: String? = nil

        /// Free time-limited access every account receives, not something the person bought.
        var isPromotion: Bool { source == "promotion" }
    }

    struct Window: Decodable, Identifiable, Sendable {
        let key: String
        let remainingPercent: Double
        let limitCredits: Double?
        let availableCredits: Double?
        let resetAt: String?

        var id: String { key }
    }

    struct Card: Decodable, Identifiable, Sendable {
        let id: String
        let expires_at: Double
        let status: String
    }

    struct Reset: Decodable, Identifiable, Sendable {
        let id: String
        let card_id: String?
        let created_at: Double
    }

    let subscription: Subscription?
    let workAllowed: Bool?
    let windows: [Window]
    let cards: [Card]
    let history: [Reset]

    var hasWorkAccess: Bool {
        workAllowed ?? (subscription.map { ["pro", "max5", "max20", "ultra", "ultrax"].contains($0.planId) } ?? false)
    }

    var workWindows: [Window] { hasWorkAccess ? windows : [] }
}

struct AccountDataService: Sendable {
    let client: HTTPClient; let baseURL: URL; let token: String
    struct OK: Decodable { let ok: Bool }

    /// A one-time WebSocket address for this account's live events (ticket valid for 30 seconds).
    func accountEventsURL() async throws -> URL {
        struct Ticket: Decodable { let ticket: String }
        let result: Ticket = try await client.json(
            at: baseURL.appending(path: "account/events-ticket").appending(queryItems: [.init(name: "platform", value: "app")]),
            method: "POST", token: token, body: Data("{}".utf8))
        guard var components = URLComponents(url: baseURL.appending(path: "account/events"), resolvingAgainstBaseURL: false) else {
            throw ChatError.invalidURL
        }
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        components.queryItems = [.init(name: "ticket", value: result.ticket)]
        guard let url = components.url else { throw ChatError.invalidURL }
        return url
    }

    func quota() async throws -> AccountQuotaOverview {
        try await client.json(at: baseURL.appending(path: "quota/overview"), token: token)
    }

    struct PurchaseBinding: Decodable, Sendable {
        let appAccountToken: UUID
        let subscription: AccountQuotaOverview.Subscription?
    }

    struct StoreSync: Decodable, Sendable {
        let ok: Bool
        let subscription: AccountQuotaOverview.Subscription?
        let sandboxPlan: String?
    }

    struct DesktopQRDetails: Decodable, Sendable {
        let code: String
        let provider: String?
        let canApprove: Bool?

        var providerName: String? {
            switch provider {
            case "apple": "Apple"
            case "google": "Google"
            case "github": "GitHub"
            case "qq": "QQ"
            default: nil
            }
        }
    }

    func inspectDesktopQR(_ scanToken: String) async throws -> DesktopQRDetails {
        try await client.json(at: baseURL.appending(path: "auth/desktop-qr/inspect"), method: "POST", token: token,
                              body: JSONEncoder().encode(["scanToken": scanToken]))
    }

    func approveDesktopQR(_ scanToken: String) async throws {
        let result: OK = try await client.json(at: baseURL.appending(path: "auth/desktop-qr/approve"), method: "POST", token: token,
                                               body: JSONEncoder().encode(["scanToken": scanToken]))
        guard result.ok else { throw ChatError.invalidResponse(L10n.text("我们遇到了一些错误，请稍后再试")) }
    }

    func appStoreAccountToken() async throws -> PurchaseBinding {
        try await client.json(at: baseURL.appending(path: "billing/app-store/account-token"),
                              method: "POST", token: token)
    }

    @discardableResult
    func syncAppStoreTransaction(_ signedTransaction: String) async throws -> StoreSync {
        let response: StoreSync = try await client.json(
            at: baseURL.appending(path: "billing/app-store/transactions"), method: "POST", token: token,
            body: JSONEncoder().encode(["signedTransaction": signedTransaction]), timeout: 30
        )
        guard response.ok else { throw ChatError.invalidResponse(L10n.text("订阅暂未同步，请使用恢复购买重试。")) }
        return response
    }

    func useQuotaResetCard(_ id: String) async throws {
        let result: OK = try await client.json(
            at: baseURL.appending(path: "quota/cards/use"), method: "POST", token: token,
            body: JSONEncoder().encode(["cardId": id])
        )
        guard result.ok else { throw ChatError.invalidResponse(L10n.text("额度重置失败，请重试。")) }
    }

    func devices() async throws -> [AccountDevice] {
        struct List: Decodable { let devices: [AccountDevice] }
        let result: List = try await client.json(at: baseURL.appending(path: "mobile/devices"), token: token); return result.devices
    }
    func registerDevice(id: String, name: String, platform: String, pushToken: String? = nil, pushEnvironment: String? = nil) async throws {
        struct Body: Encodable { let id: String; let name: String; let platform: String; let token: String?; let pushEnvironment: String? }
        let _: OK = try await client.json(at: baseURL.appending(path: "mobile/devices"), method: "POST", token: token, body: JSONEncoder().encode(Body(id: id,name: name,platform: platform,token: pushToken,pushEnvironment: pushEnvironment)))
    }
    func logoutDevice(_ id: String) async throws {
        guard id.range(of: "^[a-zA-Z0-9_-]{1,100}$", options: .regularExpression) != nil else { throw ChatError.invalidURL }
        let _: OK = try await client.json(at: baseURL.appending(path: "mobile/devices/" + id), method: "DELETE", token: token)
    }
    func logoutAll() async throws {
        let _: OK = try await client.json(at: baseURL.appending(path: "mobile/devices/logout-all"), method: "POST", token: token, body: Data("{}".utf8))
    }
    struct PollConfig: Decodable, Sendable { let enabled: Bool; let entryVisible: Bool }
    func pollConfig() async throws -> PollConfig {
        try await client.json(at: baseURL.appending(path: "polls/config"), token: token)
    }
    func polls(offset: Int = 0) async throws -> AccountPollPage {
        try await client.json(at: baseURL.appending(path: "polls").appending(queryItems: [.init(name: "offset", value: String(offset))]), token: token)
    }
    func poll(_ id: String) async throws -> PollDetail {
        try await client.json(at: pollURL(id), token: token)
    }
    func pollResults(_ id: String) async throws -> AccountPollResults {
        try await client.json(at: pollURL(id).appending(path: "results"), token: token)
    }
    private func pollURL(_ id: String) throws -> URL {
        guard id.range(of: "^[a-zA-Z0-9-]{1,100}$", options: .regularExpression) != nil else { throw ChatError.invalidURL }
        return baseURL.appending(path: "polls").appending(component: id)
    }
    struct PollDetail: Decodable { let poll: AccountPoll; let options: [AccountPollOption] }
    func vote(id: String, submission: UUID, choices: [String], scores: [String:Int], deviceID: String) async throws {
        struct Item: Encodable { let optionId: String; let score: Int? }
        struct Body: Encodable { let submissionId: String; let items: [Item]; let deviceId: String }
        let _: OK = try await client.json(at: pollURL(id).appending(path: "votes"), method: "POST", token: token,
            body: JSONEncoder().encode(Body(submissionId: submission.uuidString, items: choices.map { Item(optionId: $0,score: scores[$0]) }, deviceId: deviceID)))
    }
}

/// A message from Covey in the account inbox. `platform=app` limits the list to messages meant for the app.
struct AccountMessage: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let body: String
    let created_at: String
    var read_at: String?
    let source_language: String?

    var isUnread: Bool { read_at == nil }
    var date: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: created_at) ?? ISO8601DateFormatter().date(from: created_at)
    }
}

struct AccountMessagePage: Decodable, Sendable {
    let messages: [AccountMessage]
    let unread: Int
    let nextOffset: Int?
}

struct AccountMessageTranslation: Decodable, Sendable {
    let translated: Bool
    let title: String?
    let body: String?
}

extension AccountDataService {
    private func inboxURL(_ path: String, _ items: [URLQueryItem] = []) -> URL {
        baseURL.appending(path: path).appending(queryItems: [.init(name: "platform", value: "app")] + items)
    }

    func messages(offset: Int = 0) async throws -> AccountMessagePage {
        try await client.json(at: inboxURL("account/messages", [.init(name: "offset", value: String(offset))]), token: token)
    }

    func markMessagesRead(_ ids: [String]) async throws {
        struct Body: Encodable { let ids: [String] }
        let _: OK = try await client.json(at: inboxURL("account/messages/read"), method: "POST", token: token,
                                          body: JSONEncoder().encode(Body(ids: Array(ids.prefix(50)))))
    }

    /// Server-side translation into the interface language; cached on the server per message.
    func translateMessage(_ id: String, to targetLanguage: String) async throws -> AccountMessageTranslation {
        struct Body: Encodable { let id: String; let targetLanguage: String }
        return try await client.json(at: inboxURL("account/messages/translate"), method: "POST", token: token,
                                     body: JSONEncoder().encode(Body(id: id, targetLanguage: targetLanguage)), timeout: 75)
    }
}
