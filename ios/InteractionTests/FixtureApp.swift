// Only compiled by test-interactions.py in a temporary UI-test host. Never part of the shipping target.
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct ApprovedAIConsentFixture: AIDataConsentStorage {
    func aiDataConsents(owner: String) -> Set<String> { [] }
    func setAIDataConsents(_ consents: Set<String>, owner: String) {}
    func hasAIDataConsent(_ recipientID: String, owner: String) -> Bool { true }
}

// Deterministic transport only for UI wiring tests, never shipped or reported as real Apple inference.
actor InteractionAppleIntelligence: AppleIntelligenceServing {
    func capabilities() -> AppleIntelligenceCapabilities { .init(localModel: true, semanticSearch: true) }
    func stream(messages: [WireMessage], cloud: Bool) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { c in c.yield(.text("Apple 本机测试回答")); c.yield(.finished("stop")); c.finish() }
    }
    func generate(task: AppleAssistanceTask, text: String) -> String {
        switch task { case .title: "测试会话标题"; case .summary: "本机测试摘要"; case .tasks: "- 测试待办"; case .rewrite: "本机测试润色" }
    }
    func semanticSearch(query: String, candidates: [ConversationSummary]) -> [ConversationSummary] { Array(candidates.prefix(2)) }
}

// No physical microphone is used by gesture tests. The production factory creates MobileAudioRecorder.
@MainActor
final class InteractionAudioRecorder: MobileAudioRecording {
    var recording = false
    var preparing = false
    var completed: ((URL) -> Void)?
    var failed: ((String) -> Void)?
    private var began: Date?
    var elapsed: Double { began.map { Date().timeIntervalSince($0) } ?? 0 }
    var level: Double { recording ? 0.25 + 0.2 * sin(elapsed * 12) : 0 }
    func requestPermission() async -> Bool { true }
    func start() async { began = Date(); recording = true }
    func cancel() { recording = false; began = nil }
    func stop() {
        guard recording else { return }
        recording = false
        var data = Data("RIFF".utf8)
        func u32(_ n: UInt32) { var v = n.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func u16(_ n: UInt16) { var v = n.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        u32(32_036); data.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        data.append(Data("data".utf8)); u32(32_000); data.append(Data(repeating: 0, count: 32_000))
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".wav")
        do { try data.write(to: url); completed?(url) }
        catch { failed?("测试音频写入失败") }
    }
}

final class InteractionCredentials: CredentialStorage, @unchecked Sendable {
    private var values: [String: String] = [:]
    func string(for key: String) throws -> String? { values[key] }
    func set(_ value: String?, for key: String) throws { values[key] = value }
}

final class InteractionHTTP: URLProtocol, @unchecked Sendable {
    private let workLock = NSLock()
    private var streamTask: Task<Void, Never>?
    private var stopped = false
    private static let loginLock = NSLock()
    private static var loginAttempts = 0
    private static var codeRecipients = Set<String>()
    private static var documentUploads = 0
    private static var replyAttempts = 0
    private static var ttsAttempts = 0
    private static var quotaCardUsed = false
    private static var fixtureDeviceID: String?
    private static var fixtureOtherDeviceActive = true
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body: [String: Any]
        var status = 200
        if request.url?.path == "/mobile/moderation" {
            let value = ["allowed": true, "closed": false]
            let data = try! JSONSerialization.data(withJSONObject: value)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type":"application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self); return
        }
        switch request.url?.path {
        case "/mobile/devices" where CommandLine.arguments.contains("--device-settings-fixture"):
            if request.httpMethod == "POST" {
                let id = requestJSON()["id"] as? String
                Self.loginLock.withLock { Self.fixtureDeviceID = id }
                body = ["ok": true]
            } else {
                let devices = Self.loginLock.withLock {
                    var rows: [[String: Any]] = []
                    if let id = Self.fixtureDeviceID {
                        rows.append(["id": id, "name": "Fixture iPhone", "platform": "ios", "updated_at": 1_790_000_000_000.0])
                    }
                    if Self.fixtureOtherDeviceActive {
                        rows.append(["id": "fixture-mac", "name": "Fixture Mac", "platform": "macos", "updated_at": 1_789_990_000_000.0])
                    }
                    return rows
                }
                body = ["devices": devices]
            }
        case "/mobile/devices/fixture-mac" where CommandLine.arguments.contains("--device-settings-fixture") && request.httpMethod == "DELETE":
            Self.loginLock.withLock { Self.fixtureOtherDeviceActive = false }
            body = ["ok": true]
        case "/geo":
            let edgeResponds = CommandLine.arguments.contains("--mainland-geo-fixture")
                && request.url?.host == "geo.ohfun.online"
            status = edgeResponds ? 200 : 503
            body = ["country": edgeResponds ? "CN" as Any : NSNull()]
        case "/tochat/images/quota":
            let now = Date().timeIntervalSince1970 * 1000
            body = ["available": CommandLine.arguments.contains("--image-quota-empty") ? 0 : 30, "limit": 30, "day": "2026-11-15", "server_now": now, "resets_at": now + 3_600_000]
        case "/tochat/images/generations":
            let value = requestJSON(), now = Date().timeIntervalSince1970 * 1000
            body = ["request_id": value["request_id"] ?? "", "status": "complete", "model": value["model"] ?? "", "url": "https://images.fixture.invalid/generated.png", "quota": ["available": 29.5, "limit": 30, "day": "2026-11-15", "server_now": now, "resets_at": now + 3_600_000]]
        case "/generated.png":
            guard request.value(forHTTPHeaderField: "Authorization") == nil else { client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired)); return }
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 256, height: 256))
            let data = renderer.pngData { context in
                UIColor.systemGreen.setFill(); context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self); return
        case "/files":
            Self.loginLock.lock(); Self.documentUploads += 1; let number = Self.documentUploads; Self.loginLock.unlock()
            if CommandLine.arguments.contains("--document-draft"), number > 1 {
                status = 503; body = ["error": "Repeated upload must reuse the saved file reference"]
            } else {
                body = ["id": "file-api-native-document", "purpose": "rich_layout_recognition", "expires_at": 4102444800]
            }
        case "/quota/overview":
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-not-a-real-token" else {
                status = 401
                body = ["detail": "Fixture quota requires the Covey account"]
                break
            }
            let used = Self.loginLock.withLock { Self.quotaCardUsed }
            let now = Date()
            let cardID = String(repeating: "f", count: 32)
            body = [
                "subscription": CommandLine.arguments.contains("--holiday-promotion")
                    ? ["planId": "pro", "name": "Pro", "source": "promotion", "promotionId": "holiday-fixture-pro",
                       "expiresAt": now.addingTimeInterval(19.5 * 3600).ISO8601Format()]
                    : ["planId": "pro", "name": "Covey Pro", "expiresAt": now.addingTimeInterval(86400 * 30).ISO8601Format()],
                "workAllowed": true,
                "windows": [
                    ["key": "fiveHour", "remainingPercent": used ? 100 : 77, "limitCredits": 200,
                     "availableCredits": used ? 200 : 154, "resetAt": now.addingTimeInterval(7200).ISO8601Format()],
                    ["key": "week", "remainingPercent": used ? 100 : 77, "limitCredits": 900,
                     "availableCredits": used ? 900 : 693, "resetAt": now.addingTimeInterval(86400 * 6).ISO8601Format()],
                ],
                "cards": [["id": cardID, "expires_at": now.addingTimeInterval(86400 * 30).timeIntervalSince1970 * 1000,
                           "status": used ? "used" : "available"]],
                "history": used ? [["id": "fixture-reset", "card_id": cardID, "created_at": now.timeIntervalSince1970 * 1000]] : [],
            ]
        case "/quota/cards/use":
            guard request.httpMethod == "POST",
                  request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-not-a-real-token",
                  requestJSON()["cardId"] as? String == String(repeating: "f", count: 32) else {
                status = 400
                body = ["detail": "Fixture reset needs the authenticated card"]
                break
            }
            let accepted = Self.loginLock.withLock {
                guard !Self.quotaCardUsed else { return false }
                Self.quotaCardUsed = true
                return true
            }
            status = accepted ? 200 : 400
            body = accepted ? ["ok": true] : ["code": "card_unavailable"]
        case "/auth/apple": body = ["linked": false]
        case "/mobile/entitlements":
            body = ["internal": false, "unlimited": false, "moderationExempt": false]
        case "/mobile/agents":
            body = ["agents": [["id": "fixture-agent", "name": "测试智能体", "description": "", "prompt": "提供简洁的回答。"]]]
        case "/v1/tools/tts":
            if CommandLine.arguments.contains("--tts-voice-fixture"), requestJSON()["voice_id"] as? String != "tide" {
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 422, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("{}".utf8)); client?.urlProtocolDidFinishLoading(self); return
            }
            Self.loginLock.lock(); Self.ttsAttempts += 1; let number = Self.ttsAttempts; Self.loginLock.unlock()
            if CommandLine.arguments.contains("--tts-cache-fixture"), number > 1 {
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("{}".utf8)); client?.urlProtocolDidFinishLoading(self); return
            }
            var data = Data("RIFF".utf8)
            func u32(_ n: UInt32) { var v = n.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
            func u16(_ n: UInt16) { var v = n.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
            let isPCM = requestJSON()["format"] as? String == "pcm"
            if isPCM { data = Data(repeating: 0, count: 144_000) }
            else {
                u32(96_036); data.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
                data.append(Data("data".utf8)); u32(96_000); data.append(Data(repeating: 0, count: 96_000))
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": isPCM ? "audio/pcm; rate=24000; bits=16; channels=1" : "audio/wav"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self); return
        case "/tochat/feedback":
            let data: Data
            if let value = request.httpBody { data = value }
            else if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }; var value = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; value.append(contentsOf: buffer.prefix(count)) }
                data = value
            } else { data = Data() }
            let sent = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            body = ["ok": true, "id": "F95E91CF-E5BD-471A-B93E-DA4455A638C6", "rating": sent?["rating"] as? Int ?? -1]
        case "/v1/tools/search": body = ["results": [["title": "联网测试来源", "url": "https://example.com/search-source", "summary": "实际检索提供给当前模型的参考材料。"]]]
        case "/tochat/deepseek/direct": body = ["api_key": "fixture-official-deepseek-key"]
        case "/auth/check":
            body = ["registered": requestJSON()["account"] as? String != "signup@fixture.invalid"]
        case "/auth/email-code":
            let values = requestJSON()
            let recipient = values["email"] as? String ?? ""
            if values["purpose"] as? String == "login", !recipient.isEmpty {
                let firstSend = Self.loginLock.withLock { Self.codeRecipients.insert(recipient).inserted }
                let canSend = firstSend && !CommandLine.arguments.contains("--login-email-cooldown")
                status = canSend ? 200 : 429
                body = canSend ? ["ok": true] : ["code": "email_cooldown"]
            } else {
                body = ["ok": true]
            }
        case "/auth/email-login":
            let values = requestJSON()
            let recipient = values["email"] as? String ?? ""
            let sentCode = Self.loginLock.withLock { Self.codeRecipients.contains(recipient) }
            if sentCode, values["code"] as? String == "123456" {
                body = ["token": "fixture-persisted-login-token"]
            } else {
                status = 400
                body = ["code": "invalid_code"]
            }
        case "/auth/google/challenge" where CommandLine.arguments.contains("--hold-google-sign-in"):
            let task = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                guard let self, let url = self.request.url, !Task.isCancelled else { return }
                let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data(#"{"detail":"Not found"}"#.utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            }
            workLock.lock()
            if stopped { task.cancel() }
            else { streamTask = task }
            workLock.unlock()
            return
        case "/auth/google/challenge" where CommandLine.arguments.contains("--google-route-missing"):
            status = 404
            body = ["detail": "Not found"]
        case "/mobile/guest/chat":
            let messages = requestJSON()["messages"] as? [[String: String]]
            guard request.value(forHTTPHeaderField: "Authorization") == nil,
                  messages?.last?["role"] == "user" else {
                client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
                return
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "text/event-stream"])!
            let chunk = #"data: {"choices":[{"index":0,"delta":{"content":"游客测试回复"},"finish_reason":"stop"}]}"#
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((chunk + "\n\ndata: [DONE]\n\n").utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        case "/auth/login": body = ["token": "fixture-persisted-login-token"]
        case "/auth/logout": body = ["ok": true]
        case "/v1/tools/asr":
            body = ["text": CommandLine.arguments.contains("--empty-asr-fixture") ? " \n" : "语音手势测试"]
        case "/auth/me":
            if CommandLine.arguments.contains("--offline-saved-login-fixture") {
                let task = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(7)) } catch { return }
                    guard let self, let url = self.request.url, !Task.isCancelled else { return }
                    let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil,
                                                   headerFields: ["Content-Type": "application/json"])!
                    self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    self.client?.urlProtocol(self, didLoad: Data(#"{"detail":"temporary network failure"}"#.utf8))
                    self.client?.urlProtocolDidFinishLoading(self)
                }
                workLock.lock(); if stopped { task.cancel() } else { streamTask = task }; workLock.unlock()
                return
            }
            if CommandLine.arguments.contains("--transient-session-fixture") {
                Self.loginLock.lock(); Self.loginAttempts += 1; let attempt = Self.loginAttempts; Self.loginLock.unlock()
                if attempt <= 2 { status = 503; body = ["detail": "temporary network failure"] }
                else { body = ["id": 42, "email": "layout@fixture.invalid", "username": "布局测试", "banned": false] }
            } else if CommandLine.arguments.contains("--persistent-login-fixture") &&
                (CommandLine.arguments.contains("--reject-saved-login") || request.value(forHTTPHeaderField: "Authorization") != "Bearer fixture-persisted-login-token") {
                status = 401; body = ["detail": "fixture session expired"]
            } else { body = ["id": 42, "email": "layout@fixture.invalid", "username": "布局测试", "banned": CommandLine.arguments.contains("--banned-account-fixture")] }
        case "/tochat/quota": body = ["enabled": true, "models": [["id": "deepseek-flash", "name": "DeepSeek Flash", "enabled": true, "allowed": true, "modes": ["chat"], "efforts": ["low", "medium", "high"]], ["id": "doubao-seed-2-1-lite-260915", "name": "Doubao Seed 2.1 Lite", "enabled": true, "allowed": true, "modes": ["chat"], "efforts": ["low", "medium", "high", "max"], "input_modalities": ["text", "image", "video"]]]]
        case "/tochat/v1/chat/completions", "/v1/chat/completions", "/chat/completions":
            if CommandLine.arguments.contains("--chat-error-fixture") {
                status = 503
                body = ["detail": "fixture upstream error detail"]
                break
            }
            if CommandLine.arguments.contains("--document-draft") {
                let payload = requestJSON(), messages = payload["messages"] as? [[String: Any]] ?? []
                let hasDocument = messages.contains { message in
                    (message["content"] as? [[String: Any]] ?? []).contains { $0["type"] as? String == "file" && $0["file_id"] as? String == "file-api-native-document" }
                }
                if !hasDocument { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return }
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if CommandLine.arguments.contains("--image-stages-fixture"), (requestJSON()["messages"] as? [[String: Any]])?.last?["role"] as? String != "tool" {
                if requestJSON()["model"] as? String == OfficialChatPolicy.modelID, requestJSON()["safety_check"] == nil {
                    emitImageTool(prompt: "森林图片", reference: false); client?.urlProtocolDidFinishLoading(self)
                } else { startImageNarration() }
                return
            }
            if CommandLine.arguments.contains("--thinking-search-progress-fixture") { startThinkingSearchReply(); return }
            if CommandLine.arguments.contains("--background-reply-fixture") { startBackgroundReply(); return }
            if CommandLine.arguments.contains("--stream-scroll-fixture") {
                startStreamingReply()
                return
            }
            let payloadBody = requestJSON()
            let rows = payloadBody["messages"] as? [[String: Any]] ?? []
            if rows.last?["role"] as? String == "tool" {
                if (rows.last?["content"] as? String)?.contains("pending_review") == true {
                    if CommandLine.arguments.contains("--image-stages-fixture") { startImageNarration(includeTool: false) }
                    else { emit("附件测试回答"); emitFinish() }
                    return
                }
                let payload = "data: {\"choices\":[{\"delta\":{\"content\":\"图片结果已返回。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
                client?.urlProtocol(self, didLoad: Data(payload.utf8)); client?.urlProtocolDidFinishLoading(self); return
            }
            let userContent = rows.last(where: { $0["role"] as? String == "user" })?["content"]
            let userText = userContent as? String ?? (userContent as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            let mockImageRequest = ["森林中的小屋", "画一只可爱的橘猫", "画一只小猫", "画一片森林", "做一张春日咖啡店海报", "把刚才那张海报改成黑白"].contains { userText.hasPrefix($0) }
            if mockImageRequest {
                emit("附件测试回答")
                emitImageTool(prompt: userText.components(separatedBy: "\n").first ?? userText, reference: userText.hasPrefix("把刚才"))
                client?.urlProtocolDidFinishLoading(self); return
            }
            let final = CommandLine.arguments.contains("--deepseek-chat-fixture") ? #"{"title":"新会话标题","annotations":[{"type":"url_citation","url_citation":{"url":"https://example.com/reference","title":"测试资料","start_index":0,"end_index":2}}]}"# : "{}"
            Self.loginLock.lock(); Self.replyAttempts += 1; let number = Self.replyAttempts; Self.loginLock.unlock()
            let answer = CommandLine.arguments.contains("--reply-versions-fixture") ? "第\(number)版回答" : "附件测试回答"
            let payload = "data: {\"choices\":[{\"delta\":{\"content\":\"\(answer)\"}}]}\n\ndata: {\"choices\":[{\"delta\":\(final),\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5,\"total_tokens\":15}}\n\ndata: [DONE]\n\n"
            client?.urlProtocol(self, didLoad: Data(payload.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if CommandLine.arguments.contains("--image-stages-fixture"), request.url?.path == "/tochat/images/generations" {
            startImageReceipt(body); return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }
    private func requestJSON() -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count))
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func emitImageTool(prompt: String, reference: Bool) {
        let arguments = String(decoding: try! JSONSerialization.data(withJSONObject: [
            "prompt": prompt, "use_reference_image": reference
        ]), as: UTF8.self)
        let event: [String: Any] = ["choices": [["delta": ["tool_calls": [["index": 0, "id": "fixture-image-tool", "type": "function", "function": ["name": "generate_image", "arguments": arguments]]]], "finish_reason": "tool_calls"]]]
        let json = String(data: try! JSONSerialization.data(withJSONObject: event), encoding: .utf8)!
        client?.urlProtocol(self, didLoad: Data(("data: " + json + "\n\ndata: [DONE]\n\n").utf8))
    }

    private func emitFinish() {
        client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func startImageNarration(includeTool: Bool = true) {
        let task = Task { [weak self] in
            guard let self else { return }
            self.emit("我会先描绘构图，")
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self.emit("再为你生成图片。")
            if includeTool {
                self.emitImageTool(prompt: "森林图片", reference: false)
                self.client?.urlProtocolDidFinishLoading(self)
            } else { self.emitFinish() }
        }
        workLock.lock(); if stopped { task.cancel() } else { streamTask = task }; workLock.unlock()
    }

    private func startImageReceipt(_ body: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: body)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        let task = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        workLock.lock(); if stopped { task.cancel() } else { streamTask = task }; workLock.unlock()
    }

    private func startBackgroundReply() {
        let task = Task { [weak self] in
            guard let self else { return }
            self.emit("回答已开始。")
            do {
                for _ in 0..<80 {
                    let background = await MainActor.run { UIApplication.shared.applicationState == .background }
                    if background {
                        try await Task.sleep(for: .seconds(1))
                        guard await MainActor.run(body: { UIApplication.shared.applicationState == .background }) else { return }
                        self.emit("后台已继续回答。")
                        self.emitFinish()
                        return
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                self.client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            } catch { return }
        }
        workLock.withLock { if stopped { task.cancel() } else { streamTask = task } }
    }

    private func startThinkingSearchReply() {
        let task = Task { [weak self] in
            guard let self else { return }
            let events: [[String: Any]] = [
                ["choices": [["delta": ["reasoning_content": "正在检查这个问题的关键事实。"]]]],
                ["choices": [["server_tool_event": ["type": "call_started", "step": 0, "call": ["id": "s1", "action": ["type": "search", "queries": ["公开资料"]]]], "delta": [:]]]],
                ["choices": [["server_tool_event": ["type": "call_completed", "step": 0, "call": ["id": "s1", "status": "completed", "sources": [["url": "https://example.com/a", "title": "第一条资料"], ["url": "https://example.org/b", "title": "第二条资料"]]]], "delta": [:]]]],
                ["choices": [["delta": ["reasoning_content": "搜索资料后，继续检查页面内容。"]]]],
                ["choices": [["server_tool_event": ["type": "call_started", "step": 1, "call": ["id": "b1", "action": ["type": "open"]]], "delta": [:]]]],
                ["choices": [["server_tool_event": ["type": "call_completed", "step": 1, "call": ["id": "b1", "status": "completed", "sources": [["url": "https://example.com/a", "title": "页面甲"], ["url": "https://example.org/b", "title": "页面乙"]]]], "delta": [:]]]],
                ["choices": [["server_tool_event": ["type": "call_started", "step": 2, "call": ["id": "s2", "action": ["type": "search", "queries": ["补充资料"]]]], "delta": [:]]]],
                ["choices": [["server_tool_event": ["type": "call_completed", "step": 2, "call": ["id": "s2", "status": "completed", "sources": [["url": "https://example.com/a"], ["url": "https://example.org/b"], ["url": "https://example.net/c", "title": "补充资料"]]]], "delta": [:]]]],
                ["choices": [["delta": ["reasoning_content": "核对完成，准备回答。"]]]]
            ]
            for (index, event) in events.enumerated() {
                guard !Task.isCancelled else { return }
                let data = try! JSONSerialization.data(withJSONObject: event)
                self.client?.urlProtocol(self, didLoad: Data(("data: " + String(data: data, encoding: .utf8)! + "\n\n").utf8))
                do { try await Task.sleep(for: .seconds(index == 1 ? 3 : 1)) } catch { return }
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self.emit("核查完成。")
            self.client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n".utf8))
            self.client?.urlProtocol(self, didLoad: Data("data: [DONE]\n\n".utf8)); self.client?.urlProtocolDidFinishLoading(self)
        }
        workLock.lock(); if stopped { task.cancel() } else { streamTask = task }; workLock.unlock()
    }

    private func startStreamingReply() {
        let task = Task { [weak self] in
            guard let self else { return }
            let initial = (1...40).map { "流式段落 \($0)：这段内容用于验证手动上滑后，持续生成的新内容不会改变阅读位置。" }.joined(separator: "\n\n")
            self.emit(initial)
            for index in 41...180 {
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard !Task.isCancelled else { return }
                self.emit("\n\n流式段落 \(index)：持续生成时，用户应当可以自由阅读上方的内容。")
            }
            guard !Task.isCancelled else { return }
            self.client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        workLock.lock()
        if stopped { task.cancel() } else { streamTask = task }
        workLock.unlock()
    }

    private func emit(_ text: String) {
        let payload: [String: Any] = ["choices": [["delta": ["content": text]]]]
        let json = try! JSONSerialization.data(withJSONObject: payload)
        var data = Data("data: ".utf8); data.append(json); data.append(Data("\n\n".utf8))
        client?.urlProtocol(self, didLoad: data)
    }

    override func stopLoading() {
        workLock.lock()
        stopped = true
        let task = streamTask; streamTask = nil
        workLock.unlock()
        task?.cancel()
    }
}

@main
struct InteractionApp: App {
    @StateObject private var model: AppModel
    private let store: ConversationStore
    @State private var ready = false
    @State private var mediaPrepared = false
    @State private var feedbackPrepared = false
    @State private var readingPrepared = false
    @State private var readingConversationID: UUID?

    init() {
        let persistentLanguage = CommandLine.arguments.contains("--persistent-language-fixture")
        let suite = persistentLanguage ? "com.cogniticteam.tora.interactionhost.language" : UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        if CommandLine.arguments.contains("--reset-language-fixture") { defaults.removePersistentDomain(forName: suite) }
        let preferences = ChatPreferences(defaults: defaults)
        if !persistentLanguage || CommandLine.arguments.contains("--reset-language-fixture") { preferences.language = .simplifiedChinese }
        if let index = CommandLine.arguments.firstIndex(of: "--ui-language"), CommandLine.arguments.count > index + 1 {
            preferences.language = AppLanguage(rawValue: CommandLine.arguments[index + 1]) ?? .system
        }
        preferences.serviceURL = "https://layout.fixture.invalid"
        if CommandLine.arguments.contains("--document-draft") || CommandLine.arguments.contains("--official-model-fixture") {
            preferences.selectModel(OfficialChatPolicy.selectionID, owner: preferences.serviceURL + "|account:42")
        }
        if CommandLine.arguments.contains("--dark") { preferences.appearance = .dark }
        let persistentLogin = CommandLine.arguments.contains("--persistent-login-fixture")
        let credentials: any CredentialStorage = persistentLogin
            ? KeychainStore(service: "com.cogniticteam.tora.interactionhost.saved-login")
            : InteractionCredentials()
        if persistentLogin, CommandLine.arguments.contains("--reset-saved-login") {
            try! credentials.set(nil, for: "session." + ChatPreferences.scope(preferences.serviceURL))
            try! credentials.set(nil, for: "recent-password-login." + ChatPreferences.scope(preferences.serviceURL))
        }
        if CommandLine.arguments.contains("--recent-welcome-fixture") {
            let recent = RecentPasswordAccount(id: 42, email: "lin@fixture.invalid", displayName: "Lin")
            try! credentials.set(String(decoding: JSONEncoder().encode(recent), as: UTF8.self),
                                 for: "recent-password-login." + ChatPreferences.scope(preferences.serviceURL))
        }
        var customModels = [
            CustomModel(name: "同名模型", model: "fixture-a", baseURL: "https://first.fixture.invalid/v1"),
            CustomModel(name: "同名模型", model: "fixture-b", baseURL: "https://second.fixture.invalid/v1")
        ]
        if CommandLine.arguments.contains("--long-model-list") {
            customModels += (1...30).map { CustomModel(name: "滚动模型 \($0)", model: "scroll-\($0)", baseURL: "https://models.fixture.invalid/v1") }
        }
        if CommandLine.arguments.contains("--brand-models") {
            customModels += [
                CustomModel(name: "Qwen 3 VL", model: "qwen/qwen3-vl", baseURL: "https://brands.fixture.invalid/v1", providerID: "openrouter"),
                CustomModel(name: "Claude Sonnet", model: "claude-sonnet-4", baseURL: "https://brands.fixture.invalid/v1"),
                CustomModel(name: "GPT", model: "gpt-5", baseURL: "https://brands.fixture.invalid/v1")
            ]
        }
        if CommandLine.arguments.contains("--media-supported") || CommandLine.arguments.contains("--media-draft") {
            let media = CustomModel(name: "多模态测试", model: "media-fixture", baseURL: "https://media.fixture.invalid/v1", inputTypes: ["text", "image", "video", "file"])
            customModels.append(media)
            if CommandLine.arguments.contains("--media-draft") { preferences.selectModel(media.id, owner: preferences.serviceURL + "|account:42") }
        }
        try! preferences.saveModels(customModels, owner: preferences.serviceURL + "|account:42")
        let session = AuthSession(token: "fixture-not-a-real-token", profile: AccountProfile(id: 42, email: "layout@fixture.invalid", username: "布局测试", banned: false, banReason: nil))
        if !persistentLogin && !CommandLine.arguments.contains("--show-login") {
            try! credentials.set(String(decoding: JSONEncoder().encode(session), as: UTF8.self), for: "session." + ChatPreferences.scope(preferences.serviceURL))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [InteractionHTTP.self]
        let database = try! ConversationStore(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/chat.sqlite3"))
        store = database
        let apple: any AppleIntelligenceServing = CommandLine.arguments.contains("--apple-supported") ? InteractionAppleIntelligence() : AppleIntelligenceService()
        let value = AppModel(preferences: preferences, credentials: credentials, client: HTTPClient(session: URLSession(configuration: config)), store: database, apple: apple,
                             uploads: AttachmentStore(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/uploads")),
                             regionalRouting: CommandLine.arguments.contains("--mainland-geo-fixture")
                                || CommandLine.arguments.contains("--unavailable-geo-fixture"),
                             aiConsent: CommandLine.arguments.contains("--ai-consent-fixture") ? nil : ApprovedAIConsentFixture())
        if CommandLine.arguments.contains("--generation-lifecycle-fixture") {
            value.generationLifecycle = IOSGenerationLifecycle()
        }
        _model = StateObject(wrappedValue: value)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if ready, CommandLine.arguments.contains("--subscription-celebration-fixture") {
                    SubscriptionCelebrationFixture()
                        .environmentObject(model)
                        .task { await model.bootstrap() }
                } else if ready {
                    RootView().environmentObject(model).tint(CoveyColor.accent)
                        .task { await prepareMedia(); await prepareFeedback(); await prepareReading() }
                        .onChange(of: model.sheet) { _, sheet in
                            if CommandLine.arguments.contains("--feedback-fixture"), !CommandLine.arguments.contains("--feedback-storage"), sheet == .models || sheet == .settings {
                                model.banner = "操作已完成"
                            }
                        }
                }
                else { ProgressView().task { await seed() } }
            }
            .preferredColorScheme(model.appearance == .dark ? .dark : model.appearance == .light ? .light : nil)
            .environment(\.locale, L10n.locale)
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.mobileRecorderFactory, MobileRecorderFactory(make: {
                if CommandLine.arguments.contains("--voice-fixture") { return InteractionAudioRecorder() }
                return MobileAudioRecorder()
            }))
        }
    }

    @MainActor private func prepareMedia() async {
        guard CommandLine.arguments.contains("--media-draft") || CommandLine.arguments.contains("--document-draft"), !mediaPrepared else { return }
        mediaPrepared = true
        await model.bootstrap()
        if CommandLine.arguments.contains("--document-draft") {
            let url = FileManager.default.temporaryDirectory.appending(path: "解析测试.pdf")
            let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 300))
            try? renderer.writePDF(to: url) { context in
                context.beginPage(); ("Document parsing fixture" as NSString).draw(at: CGPoint(x: 24, y: 24), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
            await model.importAttachment(from: url, context: model.draftInputContext())
            try? FileManager.default.removeItem(at: url)
            return
        }
        let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let url = FileManager.default.temporaryDirectory.appending(path: "fixture-image.png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil); _ = CGImageDestinationFinalize(dest)
        await model.importAttachment(from: url, context: model.draftInputContext())
        try? FileManager.default.removeItem(at: url)
    }

    @MainActor private func prepareFeedback() async {
        guard CommandLine.arguments.contains("--feedback-fixture"), !feedbackPrepared else { return }
        feedbackPrepared = true
        await model.bootstrap()
        do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
        if CommandLine.arguments.contains("--feedback-storage") { model.storageError = "设备暂时无法保存，请稍后重试。" }
        else { model.banner = "操作已完成" }
    }

    @MainActor private func prepareReading() async {
        if CommandLine.arguments.contains("--official-model-fixture"), !readingPrepared {
            readingPrepared = true
            await model.bootstrap()
            model.officialModels.append(ChatModel(id: OfficialChatPolicy.deepSeekProID, name: "DeepSeek V4 Pro",
                model: OfficialChatPolicy.deepSeekProID, source: .official, baseURL: nil, efforts: ["high", "max"], allowed: true))
            return
        }
        guard (CommandLine.arguments.contains("--reasoning-scroll-fixture") || CommandLine.arguments.contains("--image-viewer-fixture") || CommandLine.arguments.contains("--sidebar-reference-fixture")), !readingPrepared, let readingConversationID else { return }
        readingPrepared = true
        await model.bootstrap()
        await model.openConversation(readingConversationID)
    }

    @MainActor
    private func seed() async {
        let owner = "https://layout.fixture.invalid|account:42"
        if CommandLine.arguments.contains("--sidebar-reference-fixture") {
            let records = [("问候对话", "哈喽，你好～最近咋样啊？"), ("问候聊天", "你好！又见面啦。想聊点啥？"),
                           ("问候交流", "你好"), ("出发前的问候", "你好，我们明天见。"), ("周末问候", "你好，周末愉快！"),
                           ("问候回复", "你好！今天想聊点什么？"), ("早上好", "你好，我们开始吧。"),
                           ("阅读清单", "读到这里了。"), ("旅行计划", "整理本周行程。")]
            let files = AttachmentStore(root: FileManager.default.temporaryDirectory.appending(path: "uploads"))
            let draw = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48))
            let thumbnail = draw.pngData { c in UIColor.systemIndigo.setFill(); c.fill(CGRect(x: 0, y: 0, width: 48, height: 48)) }
            let document = Data("出发前检查车次。".utf8)
            for (index, record) in records.enumerated() {
                var item = Conversation(owner: owner, title: record.0, modelID: OfficialChatPolicy.selectionID,
                                        updatedAt: Date().addingTimeInterval(-Double(index * 60)))
                item.messages = [ChatMessage(role: .user, text: "打个招呼"), ChatMessage(role: .assistant, text: record.1)]
                if index == 0 {
                    readingConversationID = item.id
                    for turn in 1...16 {
                        item.messages.append(ChatMessage(role: .user, text: "后来讨论的第 \(turn) 个问题。"))
                        item.messages.append(ChatMessage(role: .assistant, text: "这段后续回复用于验证搜索能回到早先的命中位置。"))
                    }
                }
                if index == 8 {
                    let picture = ChatAttachment(id: UUID(), kind: .image, mimeType: "image/png", name: "行程照片.png", byteCount: thumbnail.count)
                    let file = ChatAttachment(id: UUID(), kind: .file, mimeType: "text/plain", name: "行程清单.txt", byteCount: document.count)
                    try! await files.restore(picture, data: thumbnail, owner: owner)
                    try! await files.restore(file, data: document, owner: owner)
                    item.messages[0].attachments = [picture, file]
                    item.messages[1].citations = [ChatCitation(url: "https://example.com/guide", title: "行程参考网页", startIndex: 0, endIndex: 1)]
                }
                try! await store.save(item)
                if index >= 7 { try! await store.setPinned(true, id: item.id, owner: owner) }
            }
            ready = true
            return
        }
        for i in 0..<(CommandLine.arguments.contains("--empty-history") ? 0 : 24) {
            var conversation = Conversation(owner: owner, title: "布局测试对话 \(i + 1)", modelID: OfficialChatPolicy.selectionID,
                updatedAt: Date().addingTimeInterval(Double(-i * 60)),
                messages: [ChatMessage(role: .user, text: "如何让展开态聊天更舒适？"),
                           ChatMessage(role: .assistant, text: "正文与输入区保持合理宽度，历史记录使用独立侧栏。\n\n- 支持双栏与窄窗口\n- 保留原生系统状态\n- 可以在大范围内拖动侧栏")])
            if i == 0, CommandLine.arguments.contains("--reasoning-scroll-fixture") {
                let earlier = (1...(CommandLine.arguments.contains("--very-long-chat-fixture") ? 350 : 70)).map { "较早的回复 \($0)：这是一段用于检查滚动与阅读位置的对话内容。" }.joined(separator: "\n\n")
                let reasoning = (1...50).map { "分析步骤 \($0)：展开过程应当保持当前阅读位置，让用户自行阅读各项细节。" }.joined(separator: "\n\n")
                conversation.messages = [ChatMessage(role: .user, text: "较早的问题"), ChatMessage(role: .assistant, text: earlier),
                                         ChatMessage(role: .user, text: "请检查最后这个问题"), ChatMessage(role: .assistant, text: "最后一条已完成回答。", reasoning: reasoning,
                                             citations: CommandLine.arguments.contains("--compact-reply-fixture") ? [ChatCitation(url: "https://example.com/reference", title: "参考资料", startIndex: 0, endIndex: 1)] : nil)]
                readingConversationID = conversation.id
            }
            if i == 0, CommandLine.arguments.contains("--image-viewer-fixture") {
                let images = GeneratedImageStore()
                var messages: [ChatMessage] = []
                for index in 0..<2 {
                    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 720, height: 480))
                    let image = renderer.image { context in
                        (index == 0 ? UIColor.systemIndigo : UIColor.systemOrange).setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 720, height: 480))
                        UIColor.white.withAlphaComponent(0.25).setFill()
                        context.cgContext.fillEllipse(in: CGRect(x: 150, y: 80, width: 320, height: 320))
                        ("Covey \(index + 1)" as NSString).draw(at: CGPoint(x: 250, y: 210), withAttributes: [.font: UIFont.systemFont(ofSize: 42, weight: .semibold), .foregroundColor: UIColor.white])
                    }
                    let id = try! await images.importData(image.jpegData(compressionQuality: 0.9)!, owner: owner)
                    messages.append(ChatMessage(role: .assistant, text: "图片 \(index + 1)", imageID: id, imageGeneration: true))
                }
                conversation.messages = messages
                readingConversationID = conversation.id
            }
            try! await store.save(conversation)
        }
        ready = true
    }
}

private struct SubscriptionCelebrationFixture: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsOffers = false
    @State private var opened = false

    var body: some View {
        NavigationStack {
            SubscriptionQuotaView()
                .navigationDestination(isPresented: $showsOffers) {
                    SubscriptionOffersView(playsCelebrationEffects: !CommandLine.arguments.contains("--subscription-celebration-reduced"))
                        .toolbar {
                            if model.canUseAccount {
                                ToolbarItem(placement: .topBarTrailing) {
                                    Button("预览") {
                                        NotificationCenter.default.post(name: AppStoreSubscriptions.activated,
                                            object: SubscriptionActivation(id: 1, owner: model.owner, planName: "Pro"))
                                    }
                                    .accessibilityIdentifier("subscription-celebration-preview")
                                }
                            }
                        }
                }
                .onAppear {
                    if !opened { opened = true; showsOffers = true }
                }
        }
    }
}
