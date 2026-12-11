import Foundation

enum RegionConsentPage: Hashable {
    case cloudflareNotice, mainlandTransfer, globalTransfer, declined
}

enum CoveyServiceEdition: String, Codable, CaseIterable, Sendable {
    case china, global

    static let defaultOrigin = "https://api.cogniticteam.com"
    static let chinaWebsiteBase = "https://cogniticteam.com.cn/app-api"
    static let chinaBackupBase = "https://api-global.cogniticteam.com/cn"
    private static let regionBackupOrigin = "https://geo.ohfun.online"
    static let chinaServiceBases = [chinaWebsiteBase, Self.china.origin, chinaBackupBase]

    var origin: String {
        switch self {
        case .china: "https://api.cogniticteam.com.cn"
        case .global: "https://api-global.cogniticteam.com"
        }
    }

    static func isOfficialOrigin(_ origin: String) -> Bool {
        officialEdition(for: origin) != nil
    }

    static func officialEdition(for origin: String) -> Self? {
        if chinaServiceBases.contains(origin) { return .china }
        return origin == defaultOrigin ? .global : allCases.first { $0.origin == origin }
    }

    static func serviceBaseURL(_ value: String) throws -> URL {
        try HTTPClient.httpsURL(value, originOnly: value != chinaBackupBase && value != chinaWebsiteBase)
    }

    static func reachableChinaRoute(_ candidates: [String], client: HTTPClient) async -> String? {
        let cloudflare = await withTaskGroup(of: String?.self, returning: String?.self) { group in
            for candidate in candidates where candidate != chinaBackupBase {
                group.addTask { await chinaRouteResponds(candidate, client: client) ? candidate : nil }
            }
            for await candidate in group {
                if let candidate {
                    group.cancelAll()
                    return candidate
                }
            }
            return nil
        }
        if let cloudflare { return cloudflare }
        guard !Task.isCancelled, candidates.contains(chinaBackupBase) else { return nil }
        return await chinaRouteResponds(chinaBackupBase, client: client) ? chinaBackupBase : nil
    }

    private static func chinaRouteResponds(_ base: String, client: HTTPClient) async -> Bool {
        struct Health: Decodable { let status: String; let service: String }
        guard chinaServiceBases.contains(base),
              let url = try? serviceBaseURL(base) else { return false }
        let probe = client.newSession(resourceTimeout: 5)
        defer { probe.invalidateSession() }
        let health: Health? = try? await probe.json(at: url.appending(path: "health"), timeout: 4)
        return health?.status == "ok" && health?.service == "tora-auth"
    }

    static func canUseLoginBackup(after error: Error) -> Bool {
        if let network = error as? URLError {
            return [.timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                    .networkConnectionLost, .secureConnectionFailed].contains(network.code)
        }
        if case let .http(status, code, _) = error as? ChatError {
            return [502, 503, 504, 521, 522, 523, 524].contains(status) || code == "gateway_challenge"
        }
        return false
    }

    static func edition(for country: String?) -> Self? {
        guard let country, country.utf8.count == 2,
              country.utf8.allSatisfy({ (65...90).contains($0) }), !["XX", "ZZ"].contains(country) else { return nil }
        return country == "CN" ? .china : .global
    }

    struct Location: Decodable, Sendable {
        let country: String?
        var verifiedServiceBase: String? = nil
        var edition: CoveyServiceEdition? { CoveyServiceEdition.edition(for: country) }

        private enum CodingKeys: String, CodingKey { case country }
    }

    static func location(client: HTTPClient) async -> Location? {
        // Use a fresh connection for the startup location check.
        let probe = client.newSession(resourceTimeout: 8)
        defer { probe.invalidateSession() }
        @Sendable func lookup(_ endpoint: String) async -> Location? {
            guard !Task.isCancelled else { return nil }
            guard let origin = try? serviceBaseURL(endpoint) else { return nil }
            let chinaEdge = endpoint == chinaWebsiteBase || endpoint == Self.china.origin
            let result: Location?
            if chinaEdge {
                guard var components = URLComponents(url: origin.appending(path: "auth/check"), resolvingAgainstBaseURL: false) else { return nil }
                components.queryItems = [URLQueryItem(name: "tora_startup", value: "1")]
                guard let url = components.url else { return nil }
                result = try? await probe.json(at: url, method: "POST", body: Data("{}".utf8), timeout: 7)
            } else {
                result = try? await probe.json(at: origin.appending(path: "geo"), timeout: 3)
            }
            guard var verified = result, let edition = verified.edition else { return nil }
            if chinaEdge && edition == .china { verified.verifiedServiceBase = endpoint }
            return verified
        }
        let endpoints = [defaultOrigin, chinaWebsiteBase, Self.china.origin, regionBackupOrigin, Self.global.origin, chinaBackupBase]
        return await withTaskGroup(of: Location?.self, returning: Location?.self) { group in
            for endpoint in endpoints {
                group.addTask { await lookup(endpoint) }
            }
            for await location in group {
                if let location, !Task.isCancelled {
                    group.cancelAll()
                    return location
                }
            }
            return nil
        }
    }
}
