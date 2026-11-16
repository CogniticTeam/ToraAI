import Foundation

actor ChatGPTAccountService {
    private let client: HTTPClient
    private let credentials: any CredentialStorage
    private let now: @Sendable () -> Date
    private var owners: [String: OwnerState] = [:]

    init(client: HTTPClient, credentials: any CredentialStorage) {
        self.client = client
        self.credentials = credentials
        self.now = { Date() }
    }

    // A clock is a dependency, not a replacement for the service or its HTTP path.
    init(client: HTTPClient, credentials: any CredentialStorage, now: @escaping @Sendable () -> Date) {
        self.client = client
        self.credentials = credentials
        self.now = now
    }

    func status(owner: String) throws -> ChatGPTAccountStatus {
        let state = try state(for: owner)
        let saved = state.saved
        return ChatGPTAccountStatus(connected: saved != nil && saved?.account.needsReauth == false,
                                    needsReauth: saved?.account.needsReauth == true,
                                    email: Self.maskEmail(saved?.account.email ?? ""),
                                    models: saved?.models ?? [], selectedModelIDs: saved?.selectedModelIDs ?? [])
    }

    func startLogin(owner: String) async throws -> ChatGPTDeviceFlow {
        try Task.checkCancellation()
        let state = try state(for: owner)
        cancelPending(state)
        let sequence = state.loginSequence
        let epoch = state.epoch
        do {
            let result = try await jsonRequest(ChatGPTProtocol.userCodeURL,
                                               fields: ["client_id": ChatGPTProtocol.clientID])
            try Task.checkCancellation()
            try assertLoginStart(owner: owner, epoch: epoch, sequence: sequence)
            guard (200..<300).contains(result.response.statusCode) else { throw Self.httpError(result.response.statusCode) }
            let body = try ChatGPTProtocol.object(result.data)
            guard let deviceID = body["device_auth_id"] as? String, Self.validOpaque(deviceID),
                  let userCode = body["user_code"] as? String, userCode.count <= 128, Self.validOpaque(userCode),
                  !userCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ChatGPTAccountError.invalidResponse
            }
            let rawInterval = ChatGPTProtocol.number(body["interval"]) ?? 5
            let rawExpiry = ChatGPTProtocol.number(body["expires_in"]) ?? 900
            let interval = min(60, max(1, rawInterval == 0 ? 5 : rawInterval))
            let expiresIn = min(900, max(1, rawExpiry == 0 ? 900 : rawExpiry))
            let flow = ChatGPTDeviceFlow(id: UUID().uuidString, userCode: userCode,
                                         verificationURL: ChatGPTProtocol.verificationURL,
                                         expiresAt: now().addingTimeInterval(expiresIn), interval: interval)
            state.pending = PendingLogin(flow: flow, deviceID: deviceID)
            return flow
        } catch { throw Self.safeError(error) }
    }

    func pollLogin(_ flow: ChatGPTDeviceFlow, owner: String) async throws -> ChatGPTLoginResult {
        try Task.checkCancellation()
        let state = try state(for: owner)
        let pending = try activeLogin(owner: owner, epoch: state.epoch, flowID: flow.id)
        if let flight = pending.flight { return try await Self.wait(for: flight.task) }
        if now() < pending.nextPollAt { return .pending(interval: pending.interval) }
        pending.nextPollAt = now().addingTimeInterval(pending.interval)
        let id = UUID()
        let epoch = state.epoch
        let task = Task { try await self.performPoll(owner: owner, epoch: epoch, flowID: flow.id, jobID: id) }
        pending.flight = Flight(id: id, task: task)
        return try await Self.wait(for: task)
    }

    func cancelLogin(owner: String, flowID: String) {
        guard let state = owners[owner], state.pending?.flow.id == flowID else { return }
        cancelPending(state)
    }

    func catalog(owner: String) async throws -> [ChatGPTCatalogModel] {
        try Task.checkCancellation()
        let state = try state(for: owner)
        let account = try connectedAccount(state)
        if let flight = state.catalogFlight { return try await Self.wait(for: flight.task) }
        let id = UUID()
        let epoch = state.epoch
        let task = Task { try await self.performCatalog(owner: owner, epoch: epoch, connectionID: account.connectionID, jobID: id) }
        state.catalogFlight = Flight(id: id, task: task)
        return try await Self.wait(for: task)
    }

    func selectModels(_ ids: [String], owner: String) throws {
        let state = try state(for: owner)
        _ = try connectedAccount(state)
        guard ids.count <= 200, ids.allSatisfy({ id in state.saved?.models.contains(where: { $0.id == id }) == true }) else {
            throw ChatGPTAccountError.invalidSelection
        }
        var selected: [String] = []
        for id in ids where !selected.contains(id) { selected.append(id) }
        var next = state.saved!
        next.selectedModelIDs = selected
        try save(next, owner: owner, state: state)
    }

    func disconnect(owner: String) throws {
        let key = try Self.credentialKey(owner)
        let state = owners[owner] ?? OwnerState(saved: nil)
        owners[owner] = state
        invalidateOperations(state)
        state.saved = nil
        state.lastUsage = nil
        do {
            try credentials.set(nil, for: key)
            state.storageBlocked = false
        } catch {
            state.storageBlocked = true
            throw ChatGPTAccountError.storage
        }
    }

    // Tora logout/account switch invalidates work, but does not delete another owner's connection.
    func suspend(owner: String) {
        guard let state = owners[owner] else { return }
        invalidateOperations(state)
    }

    func stream(owner: String, modelID: String, messages: [WireMessage], effort: String?, allowToolCalls: Bool = true) async throws -> AsyncThrowingStream<ChatEvent, Error> {
        try Task.checkCancellation()
        let state = try state(for: owner)
        let account = try connectedAccount(state)
        guard let model = state.saved?.models.first(where: { $0.id == modelID }),
              state.saved?.selectedModelIDs.contains(modelID) == true,
              effort == nil || model.efforts.contains(effort!) else { throw ChatGPTAccountError.invalidSelection }
        let attachments = messages.flatMap(\.attachments)
        guard messages.allSatisfy({ $0.attachments.isEmpty || $0.role == .user }),
              attachments.isEmpty || (model.vision && attachments.allSatisfy { $0.kind == .image }) else { throw ChatGPTAccountError.invalidSelection }
        let request = ChatRequest(model: modelID, messages: messages, effort: effort, allowToolCalls: allowToolCalls)
        let body: Data
        do { body = try JSONEncoder().encode(request) }
        catch { throw ChatGPTAccountError.invalidResponse }
        guard body.count <= 16 * 1024 * 1024 else { throw ChatGPTAccountError.invalidResponse }
        let epoch = state.epoch
        let id = UUID()
        return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(256)) { continuation in
            let task = Task {
                await self.produce(owner: owner, epoch: epoch, connectionID: account.connectionID,
                                   modelID: modelID, body: body, allowImageTools: allowToolCalls && messages.contains(where: \.allowsImageTool), streamID: id, continuation: continuation)
            }
            state.streams[id] = task
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func performPoll(owner: String, epoch: UUID, flowID: String, jobID: UUID) async throws -> ChatGPTLoginResult {
        defer {
            if let pending = owners[owner]?.pending, pending.flow.id == flowID, pending.flight?.id == jobID { pending.flight = nil }
        }
        do {
            let pending = try activeLogin(owner: owner, epoch: epoch, flowID: flowID)
            let result = try await jsonRequest(ChatGPTProtocol.deviceTokenURL,
                                               fields: ["device_auth_id": pending.deviceID, "user_code": pending.flow.userCode])
            try Task.checkCancellation()
            _ = try activeLogin(owner: owner, epoch: epoch, flowID: flowID)
            let status = result.response.statusCode
            let codeValue = Self.errorCode(result.data)
            if codeValue == "access_denied" {
                cancelPending(owners[owner]!)
                throw ChatGPTAccountError.permissionDenied
            }
            if status == 410 || ["expired_token", "expired_device_code"].contains(codeValue ?? "") {
                cancelPending(owners[owner]!)
                throw ChatGPTAccountError.expired
            }
            if status == 403 || status == 404 {
                return .pending(interval: pending.interval)
            }
            if status == 429 {
                let retry = Self.retryAfter(result.response, now: now())
                pending.interval = min(60, max(pending.interval + 5, retry))
                pending.nextPollAt = now().addingTimeInterval(pending.interval)
                return .pending(interval: pending.interval)
            }
            guard (200..<300).contains(status) else { throw Self.httpError(status) }
            let code = try ChatGPTProtocol.object(result.data)
            guard let authorizationCode = code["authorization_code"] as? String, Self.validOpaque(authorizationCode),
                  let verifier = code["code_verifier"] as? String, Self.validOpaque(verifier) else { throw ChatGPTAccountError.invalidResponse }
            let tokens = try await formRequest(["grant_type": "authorization_code", "code": authorizationCode,
                                                "code_verifier": verifier, "redirect_uri": ChatGPTProtocol.callbackURL,
                                                "client_id": ChatGPTProtocol.clientID])
            try Task.checkCancellation()
            _ = try activeLogin(owner: owner, epoch: epoch, flowID: flowID)
            guard (200..<300).contains(tokens.response.statusCode) else {
                if Self.errorCode(tokens.data) == "invalid_grant" {
                    cancelPending(owners[owner]!)
                    throw ChatGPTAccountError.expired
                }
                throw Self.httpError(tokens.response.statusCode)
            }
            let account = try Self.parseTokens(ChatGPTProtocol.object(tokens.data), previous: nil, now: now())
            try Task.checkCancellation()
            _ = try activeLogin(owner: owner, epoch: epoch, flowID: flowID)
            let state = owners[owner]!
            let sameIdentity = state.saved?.account.accountID == account.accountID && state.saved?.account.subject == account.subject
            let next = Saved(owner: owner, account: account, models: sameIdentity ? state.saved?.models ?? [] : [],
                             selectedModelIDs: sameIdentity ? state.saved?.selectedModelIDs ?? [] : [])
            invalidateOperations(state)
            state.lastUsage = nil
            try save(next, owner: owner, state: state)
            return .connected
        } catch { throw Self.safeError(error) }
    }

    private func authorization(owner: String, force: Bool = false, rejectedToken: String? = nil) async throws -> Account {
        try Task.checkCancellation()
        let state = try state(for: owner)
        let current = try connectedAccount(state)
        // A simultaneous request may already have rotated the rejected token.
        if force, let rejectedToken, current.accessToken != rejectedToken { return current }
        if !force && current.expiresAt > now().addingTimeInterval(60) { return current }
        if let flight = state.refreshFlight { return try await Self.wait(for: flight.task) }
        let id = UUID()
        let epoch = state.epoch
        let task = Task { try await self.performRefresh(owner: owner, epoch: epoch, current: current, jobID: id) }
        state.refreshFlight = Flight(id: id, task: task)
        return try await Self.wait(for: task)
    }

    private func performRefresh(owner: String, epoch: UUID, current: Account, jobID: UUID) async throws -> Account {
        defer { if owners[owner]?.refreshFlight?.id == jobID { owners[owner]?.refreshFlight = nil } }
        do {
            let result = try await formRequest(["grant_type": "refresh_token", "refresh_token": current.refreshToken,
                                                "client_id": ChatGPTProtocol.clientID, "scope": "openid profile email"])
            try Task.checkCancellation()
            let state = try assertConnection(owner: owner, epoch: epoch, connectionID: current.connectionID)
            guard state.saved?.account.refreshToken == current.refreshToken else { throw ChatGPTAccountError.requiresReauthentication }
            if !(200..<300).contains(result.response.statusCode) {
                let permanent = ["invalid_grant", "refresh_token_expired", "refresh_token_reused", "refresh_token_invalidated"]
                if result.response.statusCode == 401 || (result.response.statusCode == 400 && permanent.contains(Self.errorCode(result.data) ?? "")) {
                    try markNeedsReauthentication(owner: owner, state: state)
                    throw ChatGPTAccountError.requiresReauthentication
                }
                throw Self.httpError(result.response.statusCode)
            }
            let nextAccount: Account
            do { nextAccount = try Self.parseTokens(ChatGPTProtocol.object(result.data), previous: current, now: now()) }
            catch ChatGPTAccountError.requiresReauthentication {
                try markNeedsReauthentication(owner: owner, state: state)
                throw ChatGPTAccountError.requiresReauthentication
            }
            try Task.checkCancellation()
            var next = state.saved!
            next.account = nextAccount
            // All rotating secrets and their metadata commit in one Keychain item update.
            // Never publish new in-memory tokens before the durable update succeeds.
            try save(next, owner: owner, state: state)
            return nextAccount
        } catch { throw Self.safeError(error) }
    }

    private func performCatalog(owner: String, epoch: UUID, connectionID: UUID, jobID: UUID) async throws -> [ChatGPTCatalogModel] {
        defer { if owners[owner]?.catalogFlight?.id == jobID { owners[owner]?.catalogFlight = nil } }
        do {
            _ = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
            var auth = try await authorization(owner: owner)
            _ = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
            var result = try await accountRequest(ChatGPTProtocol.modelsURL, account: auth)
            if result.response.statusCode == 401 {
                _ = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
                auth = try await authorization(owner: owner, force: true, rejectedToken: auth.accessToken)
                _ = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
                result = try await accountRequest(ChatGPTProtocol.modelsURL, account: auth)
            }
            try Task.checkCancellation()
            let state = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
            if result.response.statusCode == 401 { try markNeedsReauthentication(owner: owner, state: state) }
            guard (200..<300).contains(result.response.statusCode) else { throw Self.httpError(result.response.statusCode) }
            let models = try ChatGPTProtocol.models(result.data)
            var next = state.saved!
            next.models = models
            // Stale selections remain explicit; they never silently fall back to a different model.
            try save(next, owner: owner, state: state)
            return models
        } catch { throw Self.safeError(error) }
    }

    private func produce(owner: String, epoch: UUID, connectionID: UUID, modelID: String, body: Data, allowImageTools: Bool,
                         streamID: UUID, continuation: AsyncThrowingStream<ChatEvent, Error>.Continuation) async {
        defer { owners[owner]?.streams[streamID] = nil }
        do {
            try assertModel(owner: owner, epoch: epoch, connectionID: connectionID, modelID: modelID)
            var auth = try await authorization(owner: owner)
            try assertModel(owner: owner, epoch: epoch, connectionID: connectionID, modelID: modelID)
            var result = try await responseBytes(account: auth, body: body)
            if result.response.statusCode == 401 {
                result.bytes.task.cancel() // No body has been consumed or emitted.
                _ = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
                auth = try await authorization(owner: owner, force: true, rejectedToken: auth.accessToken)
                try assertModel(owner: owner, epoch: epoch, connectionID: connectionID, modelID: modelID)
                result = try await responseBytes(account: auth, body: body)
            }
            let bytes = result.bytes
            defer { bytes.task.cancel() }
            let state = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
            if result.response.statusCode == 401 { try markNeedsReauthentication(owner: owner, state: state) }
            guard (200..<300).contains(result.response.statusCode) else { throw Self.httpError(result.response.statusCode) }
            let mime = result.response.value(forHTTPHeaderField: "Content-Type")?.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard mime == nil || mime == "" || ["text/event-stream", "text/plain", "application/json"].contains(mime!) else {
                throw ChatGPTAccountError.invalidResponse
            }
            var received = false
            do {
                let usage = try await withTaskCancellationHandler {
                    var parser = ChatGPTResponsesParser(allowsImageTools: allowImageTools)
                    var buffer = Data()
                    func emit(_ events: [ChatEvent]) throws {
                        try Task.checkCancellation()
                        _ = try self.assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
                        for event in events {
                            switch continuation.yield(event) {
                            case .enqueued: break
                            case .dropped: throw ChatGPTAccountError.invalidResponse
                            case .terminated: throw CancellationError()
                            @unknown default: throw CancellationError()
                            }
                        }
                    }
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        received = true
                        buffer.append(byte)
                        if byte == 10 || byte == 13 || buffer.count >= 4096 {
                            try emit(parser.feed(buffer))
                            buffer.removeAll(keepingCapacity: true)
                            if parser.completed { break }
                        }
                    }
                    if !parser.completed { try emit(parser.feed(buffer)) }
                    try emit(parser.finish())
                    return parser.usage
                } onCancel: {
                    bytes.task.cancel()
                }
                let current = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
                current.lastUsage = usage
                continuation.finish()
            } catch {
                let failure = Self.safeError(error)
                if received, failure as? ChatGPTAccountError == .network { throw ChatGPTAccountError.interrupted }
                throw failure
            }
        } catch { continuation.finish(throwing: Self.safeError(error)) }
    }

    private func state(for owner: String) throws -> OwnerState {
        let key = try Self.credentialKey(owner)
        if let state = owners[owner] {
            guard !state.storageBlocked else { throw ChatGPTAccountError.storage }
            return state
        }
        do {
            let saved: Saved?
            if let value = try credentials.string(for: key) {
                guard value.utf8.count <= 2 * 1024 * 1024 else { throw ChatGPTAccountError.storage }
                let decoded = try JSONDecoder().decode(Saved.self, from: Data(value.utf8))
                guard Self.validSaved(decoded, owner: owner) else { throw ChatGPTAccountError.storage }
                saved = decoded
            } else { saved = nil }
            let state = OwnerState(saved: saved)
            owners[owner] = state
            return state
        } catch {
            let state = OwnerState(saved: nil)
            state.storageBlocked = true
            owners[owner] = state
            throw ChatGPTAccountError.storage
        }
    }

    private func save(_ value: Saved, owner: String, state: OwnerState) throws {
        do {
            guard Self.validSaved(value, owner: owner) else { throw ChatGPTAccountError.storage }
            let data = try JSONEncoder().encode(value)
            guard data.count <= 2 * 1024 * 1024, let string = String(data: data, encoding: .utf8) else { throw ChatGPTAccountError.storage }
            try credentials.set(string, for: Self.credentialKey(owner))
            state.saved = value
        } catch {
            invalidateOperations(state, cancelRequests: false)
            state.saved = nil
            state.storageBlocked = true
            throw ChatGPTAccountError.storage
        }
    }

    private func connectedAccount(_ state: OwnerState) throws -> Account {
        guard !state.storageBlocked else { throw ChatGPTAccountError.storage }
        guard let account = state.saved?.account, !account.needsReauth else { throw ChatGPTAccountError.requiresReauthentication }
        return account
    }

    private func assertConnection(owner: String, epoch: UUID, connectionID: UUID) throws -> OwnerState {
        guard let state = owners[owner], !state.storageBlocked else { throw ChatGPTAccountError.storage }
        guard state.epoch == epoch, try connectedAccount(state).connectionID == connectionID else {
            throw ChatGPTAccountError.requiresReauthentication
        }
        return state
    }

    private func assertModel(owner: String, epoch: UUID, connectionID: UUID, modelID: String) throws {
        let state = try assertConnection(owner: owner, epoch: epoch, connectionID: connectionID)
        guard state.saved?.selectedModelIDs.contains(modelID) == true, state.saved?.models.contains(where: { $0.id == modelID }) == true else {
            throw ChatGPTAccountError.invalidSelection
        }
    }

    private func assertLoginStart(owner: String, epoch: UUID, sequence: UUID) throws {
        guard let state = owners[owner], !state.storageBlocked else { throw ChatGPTAccountError.storage }
        guard state.epoch == epoch, state.loginSequence == sequence else { throw ChatGPTAccountError.expired }
    }

    private func activeLogin(owner: String, epoch: UUID, flowID: String) throws -> PendingLogin {
        guard let state = owners[owner], !state.storageBlocked else { throw ChatGPTAccountError.storage }
        guard state.epoch == epoch, let pending = state.pending, pending.flow.id == flowID else { throw ChatGPTAccountError.expired }
        guard pending.flow.expiresAt > now() else {
            cancelPending(state)
            throw ChatGPTAccountError.expired
        }
        return pending
    }

    private func cancelPending(_ state: OwnerState) {
        state.loginSequence = UUID()
        state.pending?.flight?.task.cancel()
        state.pending = nil
    }

    private func invalidateOperations(_ state: OwnerState, cancelRequests: Bool = true) {
        state.epoch = UUID()
        cancelPending(state)
        if cancelRequests {
            state.refreshFlight?.task.cancel()
            state.catalogFlight?.task.cancel()
            for task in state.streams.values { task.cancel() }
        }
        state.refreshFlight = nil
        state.catalogFlight = nil
        state.streams = [:]
    }

    private func markNeedsReauthentication(owner: String, state: OwnerState) throws {
        guard var next = state.saved else { throw ChatGPTAccountError.requiresReauthentication }
        next.account.needsReauth = true
        // Let refresh waiters receive the typed auth failure, not a cancellation caused by us.
        // The epoch/invalid flag still prevents any late request from emitting or saving.
        invalidateOperations(state, cancelRequests: false)
        try save(next, owner: owner, state: state)
    }

    private func jsonRequest(_ url: URL, fields: [String: String]) async throws -> (data: Data, response: HTTPURLResponse) {
        try await rawRequest(url, method: "POST", body: JSONEncoder().encode(fields))
    }

    private func formRequest(_ fields: [String: String]) async throws -> (data: Data, response: HTTPURLResponse) {
        try await rawRequest(ChatGPTProtocol.tokenURL, method: "POST", body: HTTPClient.formEncodedBody(fields),
                             contentType: "application/x-www-form-urlencoded")
    }

    private func accountRequest(_ url: URL, account: Account) async throws -> (data: Data, response: HTTPURLResponse) {
        try await rawRequest(url, token: account.accessToken, headers: Self.headers(account))
    }

    private func rawRequest(_ url: URL, method: String = "GET", token: String? = nil, body: Data? = nil,
                            contentType: String = "application/json", headers: [String: String] = [:]) async throws
        -> (data: Data, response: HTTPURLResponse) {
        do {
            let result = try await client.response(at: url, method: method, token: token, body: body,
                                                   contentType: contentType, headers: headers, rejectRedirects: true)
            guard result.response.url == url else { throw ChatGPTAccountError.invalidResponse }
            return result
        } catch { throw Self.safeError(error) }
    }

    private func responseBytes(account: Account, body: Data) async throws -> (bytes: URLSession.AsyncBytes, response: HTTPURLResponse) {
        do {
            var headers = Self.headers(account)
            headers["Accept"] = "text/event-stream"
            let result = try await client.bytes(at: ChatGPTProtocol.responsesURL, method: "POST", token: account.accessToken,
                                                body: body, headers: headers, timeout: 310, rejectRedirects: true)
            guard result.response.url == ChatGPTProtocol.responsesURL else {
                result.bytes.task.cancel()
                throw ChatGPTAccountError.invalidResponse
            }
            return result
        } catch { throw Self.safeError(error) }
    }

    private static func headers(_ account: Account) -> [String: String] {
        ["chatgpt-account-id": account.accountID, "originator": "codex_cli_rs", "version": ChatGPTProtocol.clientVersion]
    }

    private static func credentialKey(_ owner: String) throws -> String {
        guard !owner.isEmpty, owner == owner.trimmingCharacters(in: .whitespacesAndNewlines), owner.utf8.count <= 512,
              owner.rangeOfCharacter(from: .controlCharacters) == nil else { throw ChatGPTAccountError.invalidOwner }
        // A reversible, collision-free key avoids mixing Tora owners (not an auth assertion).
        return "chatgpt.account.v1." + Data(owner.utf8).base64EncodedString()
    }

    private static func validOpaque(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 8192 && value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func validToken(_ value: String) -> Bool {
        validOpaque(value) && value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    }

    private static func validSaved(_ value: Saved, owner: String) -> Bool {
        value.version == 1 && value.owner == owner && validToken(value.account.accessToken) && validToken(value.account.refreshToken)
            && validToken(value.account.accountID) && value.account.accountID.count <= 512
            && validOpaque(value.account.subject) && value.account.expiresAt.timeIntervalSince1970.isFinite
            && value.account.email.count <= 320 && value.account.email.rangeOfCharacter(from: .controlCharacters) == nil
            && value.models.count <= 5000 && Set(value.models.map(\.id)).count == value.models.count
            && value.models.allSatisfy { model in
                !model.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.id.count <= 200
                    && model.id.rangeOfCharacter(from: .controlCharacters) == nil && model.name.count <= 500
                    && model.context >= 1024 && model.context <= 10_000_000 && model.maxOutput > 0 && model.maxOutput < 1_000_000
                    && !model.efforts.isEmpty && model.efforts.allSatisfy { ChatGPTProtocol.efforts.contains($0) }
            } && value.selectedModelIDs.count <= 200 && Set(value.selectedModelIDs).count == value.selectedModelIDs.count
            && value.selectedModelIDs.allSatisfy { !$0.isEmpty && $0.count <= 200 && $0.rangeOfCharacter(from: .controlCharacters) == nil }
    }

    private static func parseTokens(_ body: [String: Any], previous: Account?, now: Date) throws -> Account {
        guard let accessToken = body["access_token"] as? String, validToken(accessToken),
              let refreshToken = (body["refresh_token"] as? String) ?? previous?.refreshToken, validToken(refreshToken) else {
            throw ChatGPTAccountError.invalidResponse
        }
        // JWT claims are unverified display/routing hints only, never proof of authorization.
        // The upstream OAuth exchange and subsequent authenticated HTTP responses establish access.
        let identity = claims(body["id_token"] as? String)
        let access = claims(accessToken)
        let info = (identity["https://api.openai.com/auth"] as? [String: Any]) ?? (access["https://api.openai.com/auth"] as? [String: Any]) ?? [:]
        guard let accountID = (info["chatgpt_account_id"] as? String) ?? previous?.accountID, validToken(accountID), accountID.count <= 512,
              let subject = (identity["sub"] as? String) ?? (access["sub"] as? String) ?? previous?.subject, validOpaque(subject) else {
            throw ChatGPTAccountError.invalidResponse
        }
        if let previous, previous.accountID != accountID || previous.subject != subject { throw ChatGPTAccountError.requiresReauthentication }
        let seconds = ChatGPTProtocol.number(body["expires_in"])
        let expiry: Date
        if let seconds, seconds > 0 { expiry = now.addingTimeInterval(seconds) }
        else if let exp = ChatGPTProtocol.number(access["exp"]), exp > 0 { expiry = Date(timeIntervalSince1970: exp) }
        else { expiry = now.addingTimeInterval(3600) }
        guard expiry.timeIntervalSince1970.isFinite else { throw ChatGPTAccountError.invalidResponse }
        let rawEmail = (identity["email"] as? String) ?? (access["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String ?? previous?.email ?? ""
        let email = rawEmail.count <= 320 && rawEmail.rangeOfCharacter(from: .controlCharacters) == nil ? rawEmail : ""
        return Account(accessToken: accessToken, refreshToken: refreshToken, accountID: accountID, subject: subject,
                       email: email, expiresAt: expiry, connectionID: previous?.connectionID ?? UUID(), needsReauth: false)
    }

    private static func claims(_ token: String?) -> [String: Any] {
        guard let token, token.utf8.count <= 65536 else { return [:] }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return [:] }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: payload), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func maskEmail(_ value: String) -> String {
        guard let first = value.first, let at = value.firstIndex(of: "@"), at != value.startIndex else { return "" }
        return String(first) + "***" + value[at...]
    }

    private static func errorCode(_ data: Data) -> String? {
        guard let body = try? ChatGPTProtocol.object(data) else { return nil }
        return (body["error"] as? String) ?? (body["error"] as? [String: Any])?["code"] as? String
    }

    private static func retryAfter(_ response: HTTPURLResponse, now: Date) -> TimeInterval {
        guard let value = response.value(forHTTPHeaderField: "Retry-After") else { return 0 }
        if let seconds = Double(value), seconds.isFinite { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) } ?? 0
    }

    private static func httpError(_ status: Int) -> ChatGPTAccountError {
        switch status {
        case 401: .requiresReauthentication
        case 403: .permissionDenied
        case 429: .quota
        case 500...599: .network
        default: .invalidResponse
        }
    }

    private static func safeError(_ error: Error) -> Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if let error = error as? ChatGPTAccountError { return error }
        if case .invalidResponse = error as? ChatError { return ChatGPTAccountError.invalidResponse }
        if let error = error as? ChatError, error == .credentials || error == .invalidURL { return ChatGPTAccountError.invalidResponse }
        return ChatGPTAccountError.network
    }

    private static func wait<Value: Sendable>(for task: Task<Value, Error>) async throws -> Value {
        let waiter = TaskWaiter<Value>()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                waiter.install(continuation)
                Task {
                    do { waiter.resolve(.success(try await task.value)) }
                    catch { waiter.resolve(.failure(error)) }
                }
            }
        } onCancel: {
            // Cancel only this waiter, not the shared refresh/token rotation.
            waiter.resolve(.failure(CancellationError()))
        }
    }

    private struct Account: Codable, Sendable {
        let accessToken: String
        let refreshToken: String
        let accountID: String
        let subject: String
        let email: String
        let expiresAt: Date
        let connectionID: UUID
        var needsReauth: Bool
    }

    private struct Saved: Codable, Sendable {
        var version = 1
        let owner: String
        var account: Account
        var models: [ChatGPTCatalogModel]
        var selectedModelIDs: [String]
    }

    private struct Flight<Value: Sendable> {
        let id: UUID
        let task: Task<Value, Error>
    }

    private final class OwnerState {
        var epoch = UUID()
        var loginSequence = UUID()
        var saved: Saved?
        var storageBlocked = false
        var pending: PendingLogin?
        var refreshFlight: Flight<Account>?
        var catalogFlight: Flight<[ChatGPTCatalogModel]>?
        var streams: [UUID: Task<Void, Never>] = [:]
        var lastUsage: ChatGPTResponseUsage?
        init(saved: Saved?) { self.saved = saved }
    }

    private final class PendingLogin {
        let flow: ChatGPTDeviceFlow
        let deviceID: String
        var interval: TimeInterval
        var nextPollAt = Date.distantPast
        var flight: Flight<ChatGPTLoginResult>?
        init(flow: ChatGPTDeviceFlow, deviceID: String) {
            self.flow = flow
            self.deviceID = deviceID
            self.interval = flow.interval
        }
    }

    private struct ChatRequest: Encodable {
        let model: String
        let instructions: String
        let input: [JSONValue]
        let tools: [JSONValue]?
        let tool_choice: String?
        let parallel_tool_calls: Bool?
        let include: [String]?
        let reasoning: Reasoning
        let stream = true
        let store = false
        init(model: String, messages: [WireMessage], effort: String?, allowToolCalls: Bool) {
            self.model = model
            let enabled = messages.contains(where: \.allowsImageTool)
            instructions = CoveyPrompt.render(providedSearchResults: messages.contains(where: \.hasWebContext), writingFocus: messages.contains(where: \.writingFocus), imageGenerationContext: messages.contains(where: \.imageGenerationContext), imageToolsAvailable: enabled, imageFocus: messages.contains(where: \.imageFocus))
            tools = enabled ? [ImageGenerationTool.responsesDefinition] : nil
            tool_choice = enabled ? (allowToolCalls ? "auto" : "none") : nil
            parallel_tool_calls = enabled ? false : nil
            include = enabled ? ["reasoning.encrypted_content"] : nil
            var items: [JSONValue] = []
            for message in messages {
                if message.role == .tool, let callID = message.toolCallID {
                    items.append(.object(["type": .string("function_call_output"), "call_id": .string(callID), "output": .string(message.content)])); continue
                }
                for case .object(var value) in message.providerContext ?? [] where value["type"] == .string("reasoning") {
                    value.removeValue(forKey: "tora_provider"); items.append(.object(value))
                }
                if !message.content.isEmpty || !message.attachments.isEmpty {
                    var parts: [JSONValue] = []
                    if !message.content.isEmpty { parts.append(.object(["type": .string(message.role == .assistant ? "output_text" : "input_text"), "text": .string(message.content)])) }
                    parts += message.attachments.map { .object(["type": .string("input_image"), "image_url": .string($0.dataURL)]) }
                    items.append(.object(["role": .string(message.role.rawValue), "content": .array(parts)]))
                }
                for call in message.toolCalls ?? [] { items.append(.object(["type": .string("function_call"), "call_id": .string(call.id), "name": .string(call.name), "arguments": .string(call.arguments)])) }
            }
            input = items
            reasoning = Reasoning(effort: effort)
        }
        struct Part: Encodable {
            let type: String
            var text: String? = nil
            var image_url: String? = nil
        }
        struct Reasoning: Encodable { let effort: String?; let summary = "auto" }
    }
}

// Installs/resolves exactly once, including cancellation before continuation installation.
private final class TaskWaiter<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var result: Result<Value, Error>?

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func resolve(_ result: Result<Value, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
