import Foundation

/// A dotted app version such as 1.1 or 1.2.3. Missing parts count as 0, so 1.1 == 1.1.0.
struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    let parts: [Int]

    init?(_ raw: String?) {
        guard let raw else { return nil }
        let pieces = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(pieces.count) else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard (1...4).contains(piece.count), piece.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(piece) else { return nil }
            parts.append(value)
        }
        self.parts = parts
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    private func part(_ index: Int) -> Int { index < parts.count ? parts[index] : 0 }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) where lhs.part(index) != rhs.part(index) {
            return lhs.part(index) < rhs.part(index)
        }
        return false
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// The server's update rule, from `GET /mobile/app-version?platform=ios`.
struct AppVersionPolicy: Decodable, Equatable, Sendable {
    /// Versions below this must update. Nil: no minimum.
    var minimumVersion: String?
    /// The app must match the version live on the App Store.
    var requireLatest: Bool
    /// Text for the update screen; nil uses the app's own text.
    var message: String?

    /// Used when the server cannot be reached or does not know the route yet: every new App Store
    /// release must be installed, as asked for on 2026-12-12.
    static let fallback = AppVersionPolicy(minimumVersion: nil, requireLatest: true, message: nil)
}

/// The version currently live on the App Store (iTunes lookup).
struct AppStoreRelease: Equatable, Sendable {
    let version: String
    let trackID: Int
}

/// Shown full screen until the person installs a newer build.
struct AppUpdateRequirement: Equatable, Sendable {
    let installedVersion: String
    /// The version to install, when known.
    let requiredVersion: String?
    let message: String?
    let storeURL: URL
}

enum AppUpdateRule {
    static let appStoreID = 6835101484

    static func storeURL(trackID: Int?) -> URL {
        URL(string: "itms-apps://apps.apple.com/app/id\(trackID ?? appStoreID)")!
    }

    /// Nil when the installed build may be used. An unreadable installed version is never blocked.
    static func evaluate(installed: String?, policy: AppVersionPolicy, store: AppStoreRelease?) -> AppUpdateRequirement? {
        guard let installed, let current = AppVersion(installed) else { return nil }
        let live = store.flatMap { AppVersion($0.version) }
        let minimum = AppVersion(policy.minimumVersion)
        let belowMinimum = minimum.map { current < $0 } ?? false
        let behindStore = policy.requireLatest && live.map { current < $0 } == true
        guard belowMinimum || behindStore else { return nil }
        // Point at the newest version we know of, so a raised minimum and a release agree.
        let target = [minimum, live].compactMap { $0 }.max()
        let message = policy.message?.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppUpdateRequirement(installedVersion: installed, requiredVersion: target?.description,
                                    message: message?.isEmpty == false ? message : nil,
                                    storeURL: storeURL(trackID: store?.trackID))
    }
}

/// Fetches the server rule and the App Store version. Every failure means "unknown", never "blocked".
struct AppUpdateChecker: Sendable {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    enum Outcome: Equatable, Sendable {
        /// Enough was learned to decide; nil requirement means the app may be used.
        case decided(AppUpdateRequirement?)
        /// Neither source answered: keep whatever was decided before.
        case unknown
    }

    var serviceBases: [String]
    var bundleID: String
    var installedVersion: String?
    var region: String?
    var fetch: Fetch

    static let platformPath = "mobile/app-version"

    init(serviceBases: [String], bundleID: String = Bundle.main.bundleIdentifier ?? "com.cogniticteam.tora",
         installedVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         region: String? = Locale.current.region?.identifier, fetch: Fetch? = nil) {
        var unique: [String] = []
        for base in serviceBases where !unique.contains(base) { unique.append(base) }
        self.serviceBases = unique
        self.bundleID = bundleID
        self.installedVersion = installedVersion
        self.region = region
        self.fetch = fetch ?? Self.defaultFetch
    }

    func check() async -> Outcome {
        async let serverPolicy = policy()
        async let storeRelease = latestRelease()
        let (fetched, store) = await (serverPolicy, storeRelease)
        let rule = fetched ?? .fallback
        let requirement = AppUpdateRule.evaluate(installed: installedVersion, policy: rule, store: store)
        if requirement != nil { return .decided(requirement) }
        // "No update needed" is only certain if the rule could be checked against something.
        if store != nil || (fetched != nil && !rule.requireLatest) { return .decided(nil) }
        return .unknown
    }

    /// The first official service that answers. A 404 (route not deployed yet) counts as no answer.
    func policy() async -> AppVersionPolicy? {
        await withTaskGroup(of: AppVersionPolicy?.self, returning: AppVersionPolicy?.self) { group in
            for base in serviceBases {
                group.addTask {
                    guard var components = URLComponents(string: base) else { return nil }
                    components.path += "/" + Self.platformPath
                    components.queryItems = [URLQueryItem(name: "platform", value: "ios")]
                    guard components.scheme == "https", let url = components.url else { return nil }
                    return try? await decode(AppVersionPolicy.self, from: url)
                }
            }
            for await result in group where result != nil {
                group.cancelAll()
                return result
            }
            return nil
        }
    }

    /// The App Store's live version for this bundle, in the person's region first, then the US store.
    func latestRelease() async -> AppStoreRelease? {
        struct Lookup: Decodable {
            struct Result: Decodable { let version: String?; let trackId: Int?; let bundleId: String? }
            let results: [Result]
        }
        var countries: [String?] = []
        if let region, region.utf8.count == 2 { countries.append(region.lowercased()) }
        if !countries.contains("us") { countries.append(nil) }
        for country in countries {
            var components = URLComponents(string: "https://itunes.apple.com/lookup")!
            components.queryItems = [URLQueryItem(name: "bundleId", value: bundleID)] + (country.map { [URLQueryItem(name: "country", value: $0)] } ?? [])
            guard let url = components.url, let lookup = try? await decode(Lookup.self, from: url) else { continue }
            if let match = lookup.results.first(where: { $0.bundleId == nil || $0.bundleId == bundleID }),
               let version = match.version, AppVersion(version) != nil {
                return AppStoreRelease(version: version, trackID: match.trackId ?? AppUpdateRule.appStoreID)
            }
        }
        return nil
    }

    private func decode<T: Decodable>(_ type: T.Type, from url: URL) async throws -> T {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await fetch(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 512 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    private static let defaultFetch: Fetch = { request in try await session.data(for: request) }
}
