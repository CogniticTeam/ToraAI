import Foundation

final class HTTPClient: @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 330
            self.session = URLSession(configuration: configuration, delegate: SameOriginRedirects(), delegateQueue: nil)
        }
    }

    func newSession(resourceTimeout: TimeInterval) -> HTTPClient {
        let configuration = session.configuration
        configuration.timeoutIntervalForResource = resourceTimeout
        return HTTPClient(session: URLSession(configuration: configuration, delegate: SameOriginRedirects(), delegateQueue: nil))
    }

    func invalidateSession() {
        session.invalidateAndCancel()
    }

    static func httpsURL(_ raw: String, originOnly: Bool = false) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048, var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !originOnly || components.path.isEmpty || components.path == "/" else { throw ChatError.invalidURL }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 { components.port = nil }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        guard let url = components.url else { throw ChatError.invalidURL }
        return url
    }

    static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        first.scheme?.lowercased() == second.scheme?.lowercased()
            && first.host?.lowercased() == second.host?.lowercased()
            && (first.port ?? 443) == (second.port ?? 443)
            && second.user == nil && second.password == nil
    }

    func json<T: Decodable>(at url: URL, method: String = "GET", token: String? = nil, body: Data? = nil, timeout: TimeInterval = 20) async throws -> T {
        var request = try request(url: url, method: method, token: token, body: body)
        guard timeout.isFinite, timeout > 0 else { throw ChatError.invalidURL }
        request.timeoutInterval = timeout
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ChatError.invalidResponse(L10n.text("服务响应无效。")) }
        guard (200..<300).contains(response.statusCode) else { throw Self.responseError(response, data: data, secret: token) }
        guard data.count <= 2 * 1024 * 1024,
              response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("application/json") == true else {
            throw ChatError.invalidResponse(L10n.text("服务没有返回有效的 JSON，请检查服务地址。"))
        }
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw ChatError.invalidResponse(L10n.text("服务数据格式不受支持，请检查服务版本或模型配置。")) }
    }

    func events(at url: URL, token: String?, body: Data, headers: [String: String] = [:], maxEventBytes: Int = 1_048_576) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(256)) { continuation in
            let task = Task {
                do {
                    var request = try self.request(url: url, method: "POST", token: token, body: body)
                    request.timeoutInterval = 310
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                    let (bytes, response) = try await self.session.bytes(for: request)
                    guard let response = response as? HTTPURLResponse else { throw ChatError.invalidResponse(L10n.text("服务响应无效。")) }
                    guard (200..<300).contains(response.statusCode) else {
                        var errorData = Data()
                        for try await byte in bytes {
                            errorData.append(byte)
                            if errorData.count >= 16384 { break }
                        }
                        throw Self.responseError(response, data: errorData, secret: token)
                    }
                    guard response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true else {
                        throw ChatError.invalidResponse(L10n.text("模型没有返回流式响应，请检查接口地址及模型配置。"))
                    }
                    var parser = SSEParser(maxEventBytes: maxEventBytes)
                    var buffer = Data()
                    var received = 0
                    func emit(_ events: [String]) throws {
                        for event in events {
                            switch continuation.yield(event) {
                            case .dropped: throw ChatError.invalidResponse(L10n.text("响应过快，接收已中断。请重试。"))
                            case .terminated: throw CancellationError()
                            case .enqueued: break
                            @unknown default: throw CancellationError()
                            }
                        }
                    }
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        received += 1
                        guard received <= 16 * 1024 * 1024 else { throw ChatError.invalidResponse(L10n.text("回复超出接收限制，已保留收到的内容。")) }
                        buffer.append(byte)
                        if byte == 10 || byte == 13 || buffer.count >= 4096 {
                            try emit(parser.feed(buffer))
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    try emit(parser.feed(buffer))
                    try emit(parser.finish())
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // Raw transport for protocols that inspect status/headers before consuming a body.
    // Unlike events(), this does not infer a streaming format or relax its MIME checks.
    func bytes(at url: URL, method: String = "GET", token: String? = nil, body: Data? = nil,
               contentType: String = "application/json", headers: [String: String] = [:],
               timeout: TimeInterval = 30, rejectRedirects: Bool = false) async throws
        -> (bytes: URLSession.AsyncBytes, response: HTTPURLResponse) {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.fragment == nil,
              timeout.isFinite, timeout > 0 else { throw ChatError.invalidURL }
        var request = try request(url: url, method: method, token: token, body: body)
        request.timeoutInterval = timeout
        if body != nil {
            try Self.validateHeader(name: "Content-Type", value: contentType)
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        let reserved: Set<String> = ["authorization", "proxy-authorization", "cookie", "host", "content-length", "transfer-encoding"]
        for (name, value) in headers {
            try Self.validateHeader(name: name, value: value)
            guard !reserved.contains(name.lowercased()) else { throw ChatError.credentials }
            request.setValue(value, forHTTPHeaderField: name)
        }
        let delegate: any URLSessionTaskDelegate = rejectRedirects ? RejectRedirects() : SameOriginRedirects()
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        bytes.task.prefersIncrementalDelivery = true
        guard let response = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw ChatError.invalidResponse(L10n.text("服务响应无效。"))
        }
        return (bytes, response)
    }

    func response(at url: URL, method: String = "GET", token: String? = nil, body: Data? = nil,
                  contentType: String = "application/json", headers: [String: String] = [:],
                  maxBytes: Int = 2 * 1024 * 1024, rejectRedirects: Bool = false, timeout: TimeInterval = 30) async throws
        -> (data: Data, response: HTTPURLResponse) {
        guard maxBytes > 0 else { throw ChatError.invalidResponse(L10n.text("服务响应大小限制无效。")) }
        let (bytes, response) = try await bytes(at: url, method: method, token: token, body: body,
                                               contentType: contentType, headers: headers, timeout: timeout, rejectRedirects: rejectRedirects)
        defer { bytes.task.cancel() }
        return try await withTaskCancellationHandler {
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < maxBytes else { throw ChatError.invalidResponse(L10n.text("服务响应超出接收限制。")) }
                data.append(byte)
            }
            return (data, response)
        } onCancel: {
            bytes.task.cancel()
        }
    }

    static func formEncodedBody(_ fields: [String: String]) -> Data {
        func encode(_ value: String) -> String {
            var result = ""
            for byte in value.utf8 {
                switch byte {
                case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2A, 0x2D, 0x2E, 0x5F:
                    result.append(Character(UnicodeScalar(byte)))
                case 0x20: result.append("+")
                default: result.append(String(format: "%%%02X", byte))
                }
            }
            return result
        }
        return Data(fields.keys.sorted().map { encode($0) + "=" + encode(fields[$0]!) }.joined(separator: "&").utf8)
    }

    private static func validateHeader(name: String, value: String) throws {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~")
        guard !name.isEmpty, name.utf8.count <= 128, name.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              value.utf8.count <= 8192, value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ChatError.credentials
        }
    }

    private func request(url: URL, method: String, token: String?, body: Data?) throws -> URLRequest {
        if let token {
            guard !token.isEmpty, token.count <= 8192,
                  token.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil else {
                throw ChatError.credentials
            }
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private static func responseError(_ response: HTTPURLResponse, data: Data, secret: String?) -> ChatError {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let detail = object?["detail"] as? String
            ?? (object?["detail"] as? [String: Any])?["message"] as? String
            ?? (object?["error"] as? [String: Any])?["message"] as? String
        var message: String
        if let detail, !detail.isEmpty {
            message = String(detail.prefix(500))
        } else {
            switch response.statusCode {
            case 401: message = L10n.text("登录已过期或 API Key 无效，请检查账号与模型配置。")
            case 403: message = L10n.text("当前账号没有使用权限，请检查模型或完成验证。")
            case 429: message = L10n.text("请求过于频繁或额度已用尽，请稍后重试。")
            case 500...599: message = L10n.text("服务暂时不可用，请稍后重试。")
            default: message = L10n.text("请求失败（HTTP \(response.statusCode)），请检查配置。")
            }
        }
        if let secret, !secret.isEmpty { message = message.replacingOccurrences(of: secret, with: L10n.text("[已隐藏]")) }
        let gatewayChallenge = response.statusCode == 403 && response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
        let code = object?["code"] as? String ?? (gatewayChallenge ? "gateway_challenge" : nil)
        return .http(response.statusCode, code, message)
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url, let target = request.url,
              HTTPClient.sameOrigin(original, target) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
