import Foundation

struct ApprovedAIConsentFixture: AIDataConsentStorage {
    func aiDataConsents(owner: String) -> Set<String> { [] }
    func setAIDataConsents(_ consents: Set<String>, owner: String) {}
    func hasAIDataConsent(_ recipientID: String, owner: String) -> Bool { true }
}
import XCTest
@testable import CoveyChatCore

struct HTTPFixture {
    var status = 200
    var headers = ["Content-Type": "application/json"]
    var chunks: [Data]
    var delayNanoseconds: UInt64 = 0

    static func json(_ value: Any, status: Int = 200) throws -> HTTPFixture {
        HTTPFixture(status: status, chunks: [try JSONSerialization.data(withJSONObject: value)])
    }

    static func stream(_ payloads: [String], delayNanoseconds: UInt64 = 0) -> HTTPFixture {
        HTTPFixture(headers: ["Content-Type": "text/event-stream"],
                    chunks: payloads.map { Data(("data: " + $0 + "\n\n").utf8) }, delayNanoseconds: delayNanoseconds)
    }
}

final class TestURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> HTTPFixture)?
    private static var captured: [URLRequest] = []
    private var delivery: Task<Void, Never>?

    static func install(handleDirectAccess: Bool = true, handleMobileAccess: Bool = true, _ handler: @escaping (URLRequest) throws -> HTTPFixture) {
        lock.lock()
        self.handler = { request in
            if handleMobileAccess, request.url?.path == "/mobile/moderation" { return try .json(["allowed": true, "closed": false]) }
            if handleMobileAccess, request.url?.path == "/mobile/entitlements" { return try .json(["internal": false, "unlimited": false, "moderationExempt": false]) }
            if handleMobileAccess, request.url?.path == "/mobile/agents" { return try .json(["agents": []] as [String: Any]) }
            if handleDirectAccess, request.url?.path == "/tochat/deepseek/direct" {
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
                return try .json(["api_key": fixtureDeepSeekKey])
            }
            return try handler(request)
        }
        captured = []
        lock.unlock()
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }

    static func installAccountResponses(accountID: Int = 42, handleDirectAccess: Bool = true,
                                        upstream: @escaping (URLRequest) throws -> HTTPFixture = { request in
                                            XCTFail("Unexpected upstream request: \(request.httpMethod ?? "") \(request.url?.path ?? "")")
                                            throw URLError(.unsupportedURL)
                                        }) {
        install(handleDirectAccess: handleDirectAccess) { request in
            if let response = try fixtureAccountResponse(request, accountID: accountID) { return response }
            return try upstream(request)
        }
    }

    static var inferenceRequests: [URLRequest] {
        requests.filter { $0.url?.path.hasSuffix("/chat/completions") == true }
    }

    static func client() -> HTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TestURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return HTTPClient(session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.captured.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        do {
            guard let handler else { throw URLError(.unsupportedURL) }
            let fixture = try handler(request)
            guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: fixture.headers) else {
                throw URLError(.badServerResponse)
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if fixture.delayNanoseconds == 0 {
                for chunk in fixture.chunks { client?.urlProtocol(self, didLoad: chunk) }
                client?.urlProtocolDidFinishLoading(self)
            } else {
                delivery = Task {
                    do {
                        for chunk in fixture.chunks {
                            try await Task.sleep(nanoseconds: fixture.delayNanoseconds)
                            try Task.checkCancellation()
                            client?.urlProtocol(self, didLoad: chunk)
                        }
                        client?.urlProtocolDidFinishLoading(self)
                    } catch {}
                }
            }
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    override func stopLoading() { delivery?.cancel() }
}

final class MemoryCredentials: CredentialStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: String] = [:]
    private var reads: [String] = []
    private var writes: [String] = []
    var rejectReads = false
    var rejectWrites = false

    var storedEntries: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    var readKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }

    var writtenKeys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return writes
    }

    func string(for key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        reads.append(key)
        if rejectReads { throw ChatError.credentials }
        return entries[key]
    }

    func set(_ value: String?, for key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        if rejectWrites { throw ChatError.credentials }
        entries[key] = value
        writes.append(key)
    }
}

final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var entries: [String: Any] = [:]
    override func object(forKey defaultName: String) -> Any? { entries[defaultName] }
    override func string(forKey defaultName: String) -> String? { entries[defaultName] as? String }
    override func data(forKey defaultName: String) -> Data? { entries[defaultName] as? Data }
    override func set(_ value: Any?, forKey defaultName: String) { entries[defaultName] = value }
    override func removeObject(forKey defaultName: String) { entries.removeValue(forKey: defaultName) }
    var storedValues: [Any] { Array(entries.values) }
}

let fixtureServiceURL = URL(string: "https://api.fixture.invalid")!
let fixtureSessionToken = "tora-session-fixture"
let fixtureDeepSeekKey = "deepseek-direct-fixture-key"

func fixtureProfile(_ id: Int = 42, banned: Bool = false) -> AccountProfile {
    AccountProfile(id: id, email: "person-\(id)@fixture.invalid", username: nil, banned: banned, banReason: nil)
}

func fixtureOfficialCatalog(models: [[String: Any]]? = nil) throws -> HTTPFixture {
    try .json([
        "models": models ?? [[
            "id": "deepseek-flash", "name": "DeepSeek Flash", "efforts": ["low", "high"],
            "enabled": true, "allowed": true, "modes": ["chat"]
        ]],
        "humanVerification": ["required": false, "verified": true]
    ])
}

func fixtureAccountResponse(_ request: URLRequest, accountID: Int = 42) throws -> HTTPFixture? {
    switch request.url?.path {
    case "/auth/me":
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
        return HTTPFixture(chunks: [try JSONEncoder().encode(fixtureProfile(accountID))])
    case "/tochat/quota":
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
        return try fixtureOfficialCatalog()
    case "/auth/logout":
        XCTAssertEqual(request.httpMethod, "POST")
        return try .json(["ok": true])
    default: return nil
    }
}

func fixtureSessionKey(serviceURL: String = fixtureServiceURL.absoluteString) -> String {
    "session." + ChatPreferences.scope(serviceURL)
}

func fixtureModelKey(owner: String, reference: String) -> String {
    "model." + ChatPreferences.scope(owner) + "." + reference
}

@MainActor
func fixtureWaitUntil(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
    for _ in 0..<500 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Timed out waiting for fixture state", file: file, line: line)
    throw FixtureWaitTimeout()
}

private struct FixtureWaitTimeout: Error {}

func fixtureDelta(text: String? = nil, reasoning: String? = nil, finish: String? = nil) throws -> String {
    var delta: [String: Any] = [:]
    if let text { delta["content"] = text }
    if let reasoning { delta["reasoning_content"] = reasoning }
    let value: [String: Any] = ["choices": [["index": 0, "delta": delta, "finish_reason": finish as Any? ?? NSNull()]]]
    return String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}

func fixtureRequestBody(_ request: URLRequest) throws -> [String: Any] {
    if let data = request.httpBody { return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    guard let stream = request.httpBodyStream else { return [:] }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(contentsOf: buffer.prefix(count))
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

func fixtureTemporaryDirectory() throws -> URL {
    let root = try XCTUnwrap(ProcessInfo.processInfo.environment["TMPDIR"])
    let directory = URL(fileURLWithPath: root, isDirectory: true).appending(path: "tora-chat-test-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}


func fixtureLastUserText(_ request: URLRequest) throws -> String {
    let body = try fixtureRequestBody(request)
    let content = (body["messages"] as? [[String: Any]])?.last(where: { $0["role"] as? String == "user" })?["content"]
    if let text = content as? String { return text }
    return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
}
