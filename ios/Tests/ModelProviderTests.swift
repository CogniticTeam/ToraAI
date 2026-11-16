import Foundation
import XCTest
@testable import ToraChatCore

final class ModelProviderTests: XCTestCase {
    private var directories: [URL] = []

    override func tearDownWithError() throws {
        for directory in directories { try FileManager.default.removeItem(at: directory) }
        directories = []
    }

    func testSeventeenProviderIDsAndFixedPresetsMatchDesktopWithoutPhoneLoopbackDefault() throws {
        let expected: [(String, String, String?)] = [
            ("custom", "", nil),
            ("deepseek", "https://api.deepseek.com/v1", "https://platform.deepseek.com/api_keys"),
            ("volcengine", "https://ark.cn-beijing.volces.com/api/v3", "https://console.volcengine.com/ark"),
            ("minimax-cn", "https://api.minimax.chat/v1", "https://platform.minimaxi.com"),
            ("minimax-global", "https://api.minimax.io/v1", "https://www.minimax.io"),
            ("bigmodel", "https://open.bigmodel.cn/api/paas/v4", "https://open.bigmodel.cn/usercenter/apikeys"),
            ("dashscope", "https://dashscope.aliyuncs.com/compatible-mode/v1", "https://bailian.console.aliyun.com"),
            ("mimo", "https://api.xiaomimimo.com/v1", "https://www.xiaomimimo.com"),
            ("siliconflow", "https://api.siliconflow.cn/v1", "https://cloud.siliconflow.cn/account/ak"),
            ("zai", "https://api.z.ai/api/paas/v4", "https://z.ai"),
            ("openrouter", "https://openrouter.ai/api/v1", "https://openrouter.ai/keys"),
            ("kimi-cn", "https://api.moonshot.cn/v1", "https://platform.moonshot.cn/console/api-keys"),
            ("kimi-global", "https://api.moonshot.ai/v1", "https://platform.moonshot.ai/console/api-keys"),
            ("byteplus", "https://ark.ap-southeast.bytepluses.com/api/v3", "https://www.byteplus.com"),
            ("hunyuan", "https://api.hunyuan.cloud.tencent.com/v1", "https://console.cloud.tencent.com/hunyuan"),
            ("ppio", "https://api.ppinfra.com/v3/openai", "https://ppinfra.com"),
            ("ollama", "", nil)
        ]
        XCTAssertEqual(ModelProvider.all.count, 17)
        XCTAssertEqual(ModelProvider.all.map(\.id), expected.map { $0.0 })
        XCTAssertEqual(Set(ModelProvider.all.map(\.id)).count, 17)
        XCTAssertEqual(Set(ModelProvider.all.filter(\.allowsCustomAddress).map(\.id)), ["custom", "ollama"])
        for (id, base, keyURL) in expected {
            let provider = ModelProvider.find(id)
            XCTAssertEqual(provider.id, id)
            XCTAssertFalse(provider.title.isEmpty)
            XCTAssertEqual(provider.baseURL, base)
            XCTAssertEqual(provider.keyURL?.absoluteString, keyURL)
            XCTAssertEqual(provider.requiresKey, id != "ollama")
            if !base.isEmpty { XCTAssertEqual(try HTTPClient.httpsURL(base).absoluteString, base) }
            if let keyURL = provider.keyURL { XCTAssertEqual(keyURL.scheme, "https") }
        }
        XCTAssertEqual(ModelProvider.find(nil).id, "custom")
        XCTAssertEqual(ModelProvider.find("unknown-provider").id, "custom")
        XCTAssertTrue(ModelProvider.find("ollama").baseURL.isEmpty, "An iPhone cannot use the desktop loopback preset")
    }

    func testLegacyMetadataMigrationIsLosslessAndKeepsOriginalCredentialReferences() throws {
        let owner = fixtureServiceURL.absoluteString + "|account:42"
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        let credentials = MemoryCredentials()
        let legacy: [[String: Any]] = [
            ["id": "custom-legacy-a", "name": "旧模型 A", "model": "deployment/a", "baseURL": "https://legacy.fixture.invalid/v1"],
            ["id": "custom-legacy-b", "name": "旧模型 B", "model": "deployment-b", "baseURL": "https://second.fixture.invalid/api/v1"]
        ]
        let key = "chat.models." + ChatPreferences.scope(owner)
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: key)
        preferences.selectModel("custom-legacy-b", owner: owner)
        for entry in legacy {
            let id = try XCTUnwrap(entry["id"] as? String)
            try credentials.set("legacy-key-\(id)-fixture", for: fixtureModelKey(owner: owner, reference: id))
        }
        let originalCredentials = credentials.storedEntries
        let models = try preferences.models(owner: owner)
        XCTAssertEqual(models.count, legacy.count)
        for (model, entry) in zip(models, legacy) {
            XCTAssertEqual(model.id, entry["id"] as? String)
            XCTAssertEqual(model.name, entry["name"] as? String)
            XCTAssertEqual(model.model, entry["model"] as? String)
            XCTAssertEqual(model.baseURL, entry["baseURL"] as? String)
            XCTAssertEqual(model.providerID, "custom")
            XCTAssertEqual(model.enabled, true)
            XCTAssertEqual(model.credentialID, model.id)
            XCTAssertTrue(model.option.allowed)
        }
        XCTAssertEqual(preferences.selectedModel(owner: owner), "custom-legacy-b")
        XCTAssertEqual(credentials.storedEntries, originalCredentials)
        let migratedData = try XCTUnwrap(defaults.data(forKey: key))
        let migrated = try XCTUnwrap(JSONSerialization.jsonObject(with: migratedData) as? [[String: Any]])
        XCTAssertEqual(migrated.map { $0["credentialID"] as? String }, ["custom-legacy-a", "custom-legacy-b"])
        XCTAssertEqual(migrated.map { $0["providerID"] as? String }, ["custom", "custom"])
        XCTAssertEqual(try ChatPreferences(defaults: defaults).models(owner: owner), models)
        XCTAssertEqual(defaults.data(forKey: key), migratedData, "Migration must be idempotent")
        XCTAssertFalse(String(decoding: migratedData, as: UTF8.self).contains("legacy-key-"))
    }

    func testExistingProviderDisabledStateAndSharedCredentialMetadataSurviveReload() throws {
        let owner = fixtureServiceURL.absoluteString + "|account:42"
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        let items = [
            CustomModel(id: "custom-disabled", name: "Disabled", model: "model-a", baseURL: "https://api.deepseek.com/v1", providerID: "deepseek", enabled: false, credentialID: "shared-reference"),
            CustomModel(id: "custom-enabled", name: "Enabled", model: "model-b", baseURL: "https://api.deepseek.com/v1", providerID: "deepseek", enabled: true, credentialID: "shared-reference")
        ]
        try preferences.saveModels(items, owner: owner)
        let restored = try ChatPreferences(defaults: defaults).models(owner: owner)
        XCTAssertEqual(restored, items)
        XCTAssertFalse(restored[0].option.allowed)
        XCTAssertTrue(restored[1].option.allowed)
        XCTAssertEqual(restored[0].option.providerID, "deepseek")
        XCTAssertEqual(restored.map(\.credentialID), ["shared-reference", "shared-reference"])
    }

    func testCorruptModelMetadataIsNotSilentlyDroppedOrOverwritten() throws {
        let owner = fixtureServiceURL.absoluteString + "|account:42"
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        let key = "chat.models." + ChatPreferences.scope(owner)
        for data in [Data("not-json".utf8), Data("[{\"id\":\"custom-incomplete\"}]".utf8)] {
            defaults.set(data, forKey: key)
            XCTAssertThrowsError(try preferences.models(owner: owner))
            XCTAssertEqual(defaults.data(forKey: key), data)
        }
    }

    func testProviderMetadataAndSelectionAreIsolatedByBothAccountAndService() throws {
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        let owners = ["https://api.fixture.invalid|account:42", "https://api.fixture.invalid|account:43", "https://other.fixture.invalid|account:42"]
        for (index, owner) in owners.enumerated() {
            let item = CustomModel(id: "custom-\(index)", name: "Owner \(index)", model: "model-\(index)", baseURL: "https://custom.fixture.invalid/v1")
            try preferences.saveModels([item], owner: owner)
            preferences.selectModel(item.id, owner: owner)
        }
        for (index, owner) in owners.enumerated() {
            XCTAssertEqual(try preferences.models(owner: owner).map(\.id), ["custom-\(index)"])
            XCTAssertEqual(preferences.selectedModel(owner: owner), "custom-\(index)")
        }
        XCTAssertTrue(try preferences.models(owner: "https://api.fixture.invalid|guest").isEmpty)
        XCTAssertNil(preferences.selectedModel(owner: "https://api.fixture.invalid|guest"))
        XCTAssertEqual(Set(owners.map(ChatPreferences.scope)).count, 3)
    }

    @MainActor
    func testMigratedLegacyKeychainReferenceStillWorksForDiscoveryAndInference() async throws {
        TestURLProtocol.installAccountResponses { request in
            XCTAssertEqual(request.url?.host, "legacy.fixture.invalid")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer legacy-model-key-fixture")
            if request.url?.path == "/v1/models" {
                XCTAssertEqual(request.httpMethod, "GET")
                return try .json(["data": [["id": "legacy-deployment"]]])
            }
            XCTAssertEqual(request.url?.path, "/v1/chat/completions")
            return .stream([try fixtureDelta(text: "旧凭据仍有效", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: false)
        let owner = fixtureServiceURL.absoluteString + "|account:42"
        let legacy = CustomModel(id: "custom-old-reference", name: "Legacy", model: "legacy-deployment", baseURL: "https://legacy.fixture.invalid/v1")
        try fixture.preferences.saveModels([legacy], owner: owner)
        fixture.preferences.selectModel(legacy.id, owner: owner)
        let originalKey = fixtureModelKey(owner: owner, reference: legacy.id)
        try fixture.credentials.set("legacy-model-key-fixture", for: originalKey)
        try await authenticate(fixture)
        let migrated = try XCTUnwrap(fixture.model.customModels.first)
        XCTAssertEqual(migrated.credentialID, legacy.id)
        XCTAssertTrue(fixture.model.hasCredential(for: migrated))
        let ids = try await fixture.model.fetchModelIDs(migrated, apiKey: "")
        XCTAssertEqual(ids, ["legacy-deployment"])
        await fixture.model.chooseModel(migrated.option)
        fixture.model.draft = "验证迁移"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "旧凭据仍有效")
        XCTAssertEqual(fixture.credentials.storedEntries.filter { $0.key.hasPrefix("model.") }, [originalKey: "legacy-model-key-fixture"])
        XCTAssertEqual(Set(fixture.credentials.readKeys.filter { $0.hasPrefix("model.") }), [originalKey])
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
    }

    @MainActor
    func testDirectoryGETReturnsDeduplicatedIDsForMultiselectAndManualEntry() async throws {
        TestURLProtocol.installAccountResponses { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://custom.fixture.invalid/v1/models")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer directory-key-fixture")
            XCTAssertNil(request.httpBody)
            return try .json(["data": [["id": "directory-a"], ["id": "directory-b"], ["id": "directory-a"], ["id": ""], ["id": String(repeating: "x", count: 201)]]])
        }
        let fixture = try await makeModel()
        let candidate = customModel()
        let ids = try await fixture.model.fetchModelIDs(candidate, apiKey: "directory-key-fixture")
        XCTAssertEqual(ids, ["directory-a", "directory-b"])
        XCTAssertTrue(fixture.model.customModels.isEmpty, "Discovery is read-only until the user saves a selection")
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: candidate.baseURL,
                                             modelIDs: [ids[1], ids[0], "  manual/private-deployment  ", ids[1]], apiKey: "directory-key-fixture")
        let saved = fixture.model.customModels
        XCTAssertEqual(saved.map(\.model), ["directory-b", "directory-a", "manual/private-deployment"])
        XCTAssertEqual(saved.map(\.providerID), ["custom", "custom", "custom"])
        XCTAssertTrue(saved.allSatisfy { $0.enabled == true })
        XCTAssertEqual(Set(saved.compactMap(\.credentialID)).count, 1)
        XCTAssertEqual(Set(saved.map(\.id)).count, 3)
        XCTAssertEqual(try fixture.preferences.models(owner: fixture.model.owner), saved)
        XCTAssertEqual(fixture.credentials.storedEntries.filter { $0.key.hasPrefix("model.") }.count, 1)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        XCTAssertNil(fixture.model.conversation)
        assertNoSecretInDefaults(fixture.defaults, secrets: ["directory-key-fixture", fixtureSessionToken])
    }

    @MainActor
    func testRemovingOneSharedCredentialModelDoesNotBreakAnotherAndLastRemovalDeletesKey() async throws {
        TestURLProtocol.installAccountResponses { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer shared-provider-key-fixture")
            XCTAssertEqual(try fixtureRequestBody(request)["model"] as? String, "provider-b")
            return .stream([try fixtureDelta(text: "共享凭据仍可发送", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel()
        try fixture.model.saveProviderModels(providerID: "deepseek", baseURL: "https://api.deepseek.com/v1",
                                             modelIDs: ["provider-a", "provider-b"], apiKey: "shared-provider-key-fixture")
        let items = fixture.model.customModels
        let reference = try XCTUnwrap(items[0].credentialID)
        XCTAssertEqual(items[1].credentialID, reference)
        let key = fixtureModelKey(owner: fixture.model.owner, reference: reference)
        let writes = fixture.credentials.writtenKeys.count
        try fixture.model.removeCustomModel(items[0])
        XCTAssertEqual(fixture.credentials.writtenKeys.count, writes, "Removing a sibling must not delete or rewrite the shared key")
        XCTAssertEqual(try fixture.credentials.string(for: key), "shared-provider-key-fixture")
        XCTAssertTrue(fixture.model.hasCredential(for: items[1]))
        await fixture.model.chooseModel(items[1].option)
        fixture.model.draft = "剩余模型要继续工作"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "共享凭据仍可发送")
        try fixture.model.removeCustomModel(items[1])
        XCTAssertNil(try fixture.credentials.string(for: key))
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertTrue(try fixture.preferences.models(owner: fixture.model.owner).isEmpty)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
        assertNoSecretInDefaults(fixture.defaults, secrets: ["shared-provider-key-fixture"])
    }

    @MainActor
    func testSameProviderBatchReusesSavedCredentialAndReenablesExistingIDsWithoutDuplicates() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["a", "b"], apiKey: "reused-batch-key-fixture")
        var first = try XCTUnwrap(fixture.model.customModels.first)
        let originalID = first.id
        first.enabled = false
        try fixture.model.saveCustomModel(first, apiKey: "")
        XCTAssertEqual(fixture.model.customModels.first?.enabled, false)
        let credentials = fixture.credentials.storedEntries
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1/", modelIDs: ["a", "c", "a"], apiKey: "")
        let saved = fixture.model.customModels
        XCTAssertEqual(saved.map(\.model), ["a", "b", "c"])
        XCTAssertEqual(saved[0].id, originalID)
        XCTAssertEqual(saved[0].enabled, true)
        XCTAssertEqual(Set(saved.compactMap(\.credentialID)).count, 1)
        XCTAssertEqual(fixture.credentials.storedEntries, credentials)
        XCTAssertTrue(saved.allSatisfy { fixture.model.hasCredential(for: $0) })
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
    }

    @MainActor
    func testPresetSingleAndBatchSavesRejectOverriddenAddressesWithoutMutation() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        let originalCredentials = fixture.credentials.storedEntries
        for provider in ModelProvider.all where !provider.allowsCustomAddress {
            let candidate = customModel(providerID: provider.id, baseURL: "https://overridden.fixture.invalid/v1")
            XCTAssertThrowsError(try fixture.model.saveCustomModel(candidate, apiKey: "not-to-be-stored-fixture"))
            XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: provider.id, baseURL: candidate.baseURL,
                                                                     modelIDs: ["fixture-model"], apiKey: "not-to-be-stored-fixture"))
            XCTAssertTrue(fixture.model.customModels.isEmpty)
            XCTAssertTrue(try fixture.preferences.models(owner: fixture.model.owner).isEmpty)
            XCTAssertEqual(fixture.credentials.storedEntries, originalCredentials)
        }
        try fixture.model.saveProviderModels(providerID: "deepseek", baseURL: "HTTPS://API.DEEPSEEK.COM:443/v1/",
                                             modelIDs: ["normalized-preset"], apiKey: "normalized-preset-key-fixture")
        XCTAssertEqual(fixture.model.customModels.first?.baseURL, "https://api.deepseek.com/v1")
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
    }

    @MainActor
    func testPresetDiscoveryCannotSendAKeyToAnOverriddenAddress() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        TestURLProtocol.install { _ in
            XCTFail("Fixed provider addresses must be enforced before discovery transport too")
            return try .json(["data": [["id": "must-not-be-returned"]]])
        }
        let candidate = customModel(providerID: "deepseek", baseURL: "https://overridden.fixture.invalid/v1")
        do {
            _ = try await fixture.model.fetchModelIDs(candidate, apiKey: "fixed-preset-key-fixture")
            XCTFail("A preset provider must not probe an arbitrary overridden host")
        } catch { XCTAssertNotNil(error as? ChatError) }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
        XCTAssertTrue(fixture.model.customModels.isEmpty)
    }

    @MainActor
    func testCustomAndOllamaAllowExplicitHTTPSAddressesButOnlyOllamaCanOmitKey() async throws {
        TestURLProtocol.installAccountResponses { request in
            XCTAssertEqual(request.url?.absoluteString, "https://ollama.fixture.invalid/v1/chat/completions")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"), "Ollama must not receive the Tora account token")
            return .stream([try fixtureDelta(text: "显式 TLS Ollama 地址", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel()
        XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["custom-a"], apiKey: ""))
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["custom-a"], apiKey: "custom-required-key-fixture")
        try fixture.model.saveProviderModels(providerID: "ollama", baseURL: "https://ollama.fixture.invalid/v1", modelIDs: ["local-a"], apiKey: "")
        let ollama = try XCTUnwrap(fixture.model.customModels.first { $0.providerID == "ollama" })
        XCTAssertFalse(fixture.model.hasCredential(for: ollama))
        XCTAssertTrue(ollama.option.allowed)
        await fixture.model.chooseModel(ollama.option)
        fixture.model.draft = "手机显式地址"
        XCTAssertTrue(fixture.model.canSend)
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "显式 TLS Ollama 地址")
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
    }

    @MainActor
    func testOllamaAndCustomRejectEmptyPlaintextLoopbackAndCredentialBearingAddresses() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        TestURLProtocol.install { _ in XCTFail("Unsafe address must fail before transport"); throw URLError(.unsupportedURL) }
        let addresses = ["", "http://127.0.0.1:11434/v1", "http://localhost:11434/v1", "http://ollama.fixture.invalid/v1",
                         "https://user:password@custom.fixture.invalid/v1", "https://custom.fixture.invalid/v1?token=unsafe", "https://custom.fixture.invalid/v1#unsafe"]
        for provider in ["custom", "ollama"] {
            for address in addresses {
                let candidate = customModel(providerID: provider, baseURL: address)
                XCTAssertThrowsError(try fixture.model.saveCustomModel(candidate, apiKey: "unsafe-address-key-fixture")) {
                    XCTAssertEqual($0 as? ChatError, .invalidURL)
                }
                XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: provider, baseURL: address, modelIDs: ["fixture-model"], apiKey: "unsafe-address-key-fixture"))
                do {
                    _ = try await fixture.model.fetchModelIDs(candidate, apiKey: "unsafe-address-key-fixture")
                    XCTFail("Discovery must enforce the same HTTPS boundary")
                } catch { XCTAssertEqual(error as? ChatError, .invalidURL) }
            }
        }
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    @MainActor
    func testRequiredKeysAndInvalidKeyValuesFailWithoutPersistingMetadataOrCredentials() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        let originalCredentials = fixture.credentials.storedEntries
        for provider in ModelProvider.all where provider.requiresKey {
            let base = provider.allowsCustomAddress ? "https://custom.fixture.invalid/v1" : provider.baseURL
            XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: provider.id, baseURL: base, modelIDs: ["fixture-model"], apiKey: ""))
            XCTAssertThrowsError(try fixture.model.saveCustomModel(customModel(providerID: provider.id, baseURL: base), apiKey: ""))
        }
        for key in ["header\ninjection", String(repeating: "k", count: 8193)] {
            XCTAssertThrowsError(try fixture.model.saveCustomModel(customModel(), apiKey: key)) { XCTAssertEqual($0 as? ChatError, .credentials) }
            XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["fixture-model"], apiKey: key)) {
                XCTAssertEqual($0 as? ChatError, .credentials)
            }
        }
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertEqual(fixture.credentials.storedEntries, originalCredentials)
        XCTAssertTrue(try fixture.preferences.models(owner: fixture.model.owner).isEmpty)
    }

    @MainActor
    func testBatchSelectionValidationIsAtomicAndSupportsTheTwoHundredModelBoundary() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        let invalidSelections = [[], [""], ["   "], [String(repeating: "x", count: 201)], ["valid", ""], (0..<201).map { "model-\($0)" }]
        let originalCredentials = fixture.credentials.storedEntries
        for ids in invalidSelections {
            XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ids, apiKey: "batch-boundary-key-fixture"))
            XCTAssertTrue(fixture.model.customModels.isEmpty)
            XCTAssertEqual(fixture.credentials.storedEntries, originalCredentials)
        }
        let validIDs = (0..<200).map { "model-\($0)" }
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: validIDs, apiKey: "batch-boundary-key-fixture")
        XCTAssertEqual(fixture.model.customModels.map(\.model), validIDs)
        XCTAssertEqual(Set(fixture.model.customModels.compactMap(\.credentialID)).count, 1)
        XCTAssertEqual(try fixture.preferences.models(owner: fixture.model.owner), fixture.model.customModels)
    }

    @MainActor
    func testKeychainWriteFailureCannotPublishSingleOrBatchModelsAndExplicitSaveCanRecover() async throws {
        for batch in [false, true] {
            TestURLProtocol.installAccountResponses()
            let fixture = try await makeModel()
            let before = fixture.credentials.storedEntries
            fixture.credentials.rejectWrites = true
            do {
                if batch {
                    try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["a", "b"], apiKey: "write-failure-key-fixture")
                } else {
                    try fixture.model.saveCustomModel(customModel(), apiKey: "write-failure-key-fixture")
                }
                XCTFail("An unsuccessful Keychain write must not publish model metadata")
            } catch { XCTAssertEqual(error as? ChatError, .credentials) }
            XCTAssertTrue(fixture.model.customModels.isEmpty)
            XCTAssertTrue(try fixture.preferences.models(owner: fixture.model.owner).isEmpty)
            XCTAssertEqual(fixture.credentials.storedEntries, before)
            fixture.credentials.rejectWrites = false
            try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["recovered"], apiKey: "write-recovered-key-fixture")
            XCTAssertEqual(fixture.model.customModels.map(\.model), ["recovered"])
            XCTAssertTrue(fixture.model.hasCredential(for: try XCTUnwrap(fixture.model.customModels.first)))
            assertNoSecretInDefaults(fixture.defaults, secrets: ["write-failure-key-fixture", "write-recovered-key-fixture"])
        }
    }

    @MainActor
    func testKeychainReadFailureBlocksDiscoveryAndBatchReuseBeforeUpstream() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["a"], apiKey: "read-failure-key-fixture")
        let original = fixture.model.customModels
        fixture.credentials.rejectReads = true
        TestURLProtocol.install { _ in XCTFail("Unreadable saved credentials must not reach upstream"); throw URLError(.unsupportedURL) }
        do {
            _ = try await fixture.model.fetchModelIDs(XCTUnwrap(original.first), apiKey: "")
            XCTFail("Credential read failure must not become an anonymous provider probe")
        } catch { XCTAssertEqual(error as? ChatError, .credentials) }
        XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["b"], apiKey: "")) {
            XCTAssertEqual($0 as? ChatError, .credentials)
        }
        XCTAssertEqual(fixture.model.customModels, original)
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    @MainActor
    func testSharedSiblingRemovalDoesNotNeedAWriteButLastCredentialDeleteFailsClosed() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["a", "b"], apiKey: "delete-failure-key-fixture")
        let original = fixture.model.customModels
        let originalCredentials = fixture.credentials.storedEntries
        fixture.credentials.rejectWrites = true
        try fixture.model.removeCustomModel(original[0])
        XCTAssertEqual(fixture.model.customModels, [original[1]])
        XCTAssertEqual(fixture.credentials.storedEntries, originalCredentials)
        XCTAssertThrowsError(try fixture.model.removeCustomModel(original[1])) { XCTAssertEqual($0 as? ChatError, .credentials) }
        XCTAssertEqual(fixture.model.customModels, [original[1]])
        XCTAssertEqual(try fixture.preferences.models(owner: fixture.model.owner), [original[1]])
        fixture.credentials.rejectWrites = false
        try fixture.model.removeCustomModel(original[1])
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertTrue(fixture.credentials.storedEntries.filter { $0.key.hasPrefix("model.") }.isEmpty)
    }

    @MainActor
    func testSingleModelSameOriginEditRetainsCredentialReferenceAcrossPathAndDefaultPortChanges() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        try fixture.model.saveCustomModel(customModel(), apiKey: "same-origin-key-fixture")
        var edited = try XCTUnwrap(fixture.model.customModels.first)
        let reference = edited.credentialID
        edited.name = "Renamed model"
        edited.baseURL = "HTTPS://CUSTOM.FIXTURE.INVALID:443/another/v1/"
        let before = fixture.credentials.storedEntries
        try fixture.model.saveCustomModel(edited, apiKey: "")
        let saved = try XCTUnwrap(fixture.model.customModels.first)
        XCTAssertEqual(saved.id, edited.id)
        XCTAssertEqual(saved.credentialID, reference)
        XCTAssertEqual(saved.baseURL, "https://custom.fixture.invalid/another/v1")
        XCTAssertEqual(fixture.credentials.storedEntries, before)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://custom.fixture.invalid/another/v1/models")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer same-origin-key-fixture")
            return try .json(["data": [["id": "same-origin-discovered"]]])
        }
        let ids = try await fixture.model.fetchModelIDs(saved, apiKey: "")
        XCTAssertEqual(ids, ["same-origin-discovered"])
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    @MainActor
    func testCrossOriginHostPortAndLookalikeHostNeverReceiveStoredKey() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        try fixture.model.saveCustomModel(customModel(), apiKey: "cross-origin-old-key-fixture")
        let original = try XCTUnwrap(fixture.model.customModels.first)
        let originalCredentials = fixture.credentials.storedEntries
        for base in ["https://changed.fixture.invalid/v1", "https://custom.fixture.invalid:8443/v1", "https://custom.fixture.invalid.evil.invalid/v1"] {
            var edited = original
            edited.baseURL = base
            XCTAssertThrowsError(try fixture.model.saveCustomModel(edited, apiKey: ""))
            XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: "custom", baseURL: base, modelIDs: ["other"], apiKey: ""))
            XCTAssertEqual(fixture.model.customModels, [original])
            XCTAssertEqual(fixture.credentials.storedEntries, originalCredentials)
            TestURLProtocol.install { request in
                XCTAssertEqual(request.url?.absoluteString, base + "/models")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return try .json(["data": [["id": "anonymous-discovery"]]])
            }
            let ids = try await fixture.model.fetchModelIDs(edited, apiKey: "")
            XCTAssertEqual(ids, ["anonymous-discovery"])
            XCTAssertEqual(TestURLProtocol.requests.count, 1)
        }
        var changed = original
        changed.baseURL = "https://changed.fixture.invalid/v1"
        try fixture.model.saveCustomModel(changed, apiKey: "cross-origin-new-key-fixture")
        let saved = try XCTUnwrap(fixture.model.customModels.first)
        XCTAssertNotEqual(saved.credentialID, original.credentialID)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.host, "changed.fixture.invalid")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cross-origin-new-key-fixture")
            return try .json(["data": [["id": "new-key-discovery"]]])
        }
        let ids = try await fixture.model.fetchModelIDs(saved, apiKey: "")
        XCTAssertEqual(ids, ["new-key-discovery"])
        assertNoSecretInDefaults(fixture.defaults, secrets: ["cross-origin-old-key-fixture", "cross-origin-new-key-fixture"])
    }

    @MainActor
    func testDifferentProviderGroupsOnSameOriginDoNotBorrowEachOthersCredentials() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["custom-a"], apiKey: "other-provider-key-fixture")
        let ollama = customModel(providerID: "ollama")
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/v1/models")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return try .json(["data": [["id": "ollama-a"]]])
        }
        let ids = try await fixture.model.fetchModelIDs(ollama, apiKey: "")
        XCTAssertEqual(ids, ["ollama-a"])
        try fixture.model.saveProviderModels(providerID: "ollama", baseURL: ollama.baseURL, modelIDs: ids, apiKey: "")
        let saved = fixture.model.customModels
        XCTAssertNotEqual(saved[0].credentialID, saved[1].credentialID)
        XCTAssertTrue(fixture.model.hasCredential(for: saved[0]))
        XCTAssertFalse(fixture.model.hasCredential(for: saved[1]))
    }

    @MainActor
    func testServiceAccountChangesAndSignOutCancelLateDirectoryResultsWithoutSavingModels() async throws {
        for transition in ["service", "account", "signout"] {
            TestURLProtocol.installAccountResponses { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/v1/models")
                var response = try HTTPFixture.json(["data": [["id": "late-model"]]])
                response.delayNanoseconds = 150_000_000
                return response
            }
            let fixture = try await makeModel()
            let discovery = Task { try await fixture.model.fetchModelIDs(self.customModel(), apiKey: "late-discovery-key-fixture") }
            try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/v1/models" } }
            switch transition {
            case "signout": await fixture.model.signOut()
            case "account":
                TestURLProtocol.installAccountResponses(accountID: 43)
                try await authenticate(fixture, token: "account-43-session-fixture")
            default: try await fixture.model.configureService("https://changed.fixture.invalid")
            }
            do {
                _ = try await discovery.value
                XCTFail("A directory response for a superseded identity must not be published")
            } catch { XCTAssertTrue(error is CancellationError) }
            XCTAssertEqual(fixture.model.canUseAccount, transition == "account")
            if transition == "account" { XCTAssertEqual(fixture.model.account?.id, 43) }
            XCTAssertTrue(fixture.model.customModels.isEmpty)
            XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
            XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.host == "changed.fixture.invalid" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer late-discovery-key-fixture" })
        }
    }

    @MainActor
    func testInvalidEmptyOrRejectedDirectoriesDoNotCreateModelsAndManualEntryStillWorks() async throws {
        let responses = [
            try HTTPFixture.json(["data": []]),
            try HTTPFixture.json(["data": [["id": ""], ["id": String(repeating: "x", count: 201)]]]),
            try HTTPFixture.json(["models": [["id": "wrong-shape"]]]),
            try HTTPFixture.json(["data": [["id": 17]]]),
            try HTTPFixture.json(["detail": "Rejected directory-secret-fixture"], status: 401),
            HTTPFixture.stream(["[DONE]"])
        ]
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        for response in responses {
            TestURLProtocol.install { request in
                XCTAssertEqual(request.url?.path, "/v1/models")
                return response
            }
            do {
                _ = try await fixture.model.fetchModelIDs(customModel(), apiKey: "directory-secret-fixture")
                XCTFail("An invalid directory must not invent selectable models")
            } catch {
                XCTAssertNotNil(error as? ChatError)
                XCTAssertFalse(error.localizedDescription.contains("directory-secret-fixture"))
            }
            XCTAssertEqual(TestURLProtocol.requests.count, 1)
            XCTAssertTrue(fixture.model.customModels.isEmpty)
            XCTAssertTrue(fixture.model.isAuthenticated, "A provider 401 is not a Tora login failure")
            XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        }
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["manual-deployment"], apiKey: "manual-key-fixture")
        XCTAssertEqual(fixture.model.customModels.map(\.model), ["manual-deployment"])
        XCTAssertEqual(TestURLProtocol.requests.count, 1, "Manual entry may not probe or run a chat")
    }

    @MainActor
    func testUnauthenticatedProviderDiscoveryAndBothSavePathsHaveNoSideEffects() async throws {
        TestURLProtocol.install { _ in XCTFail("Every provider requires real Tora authentication"); throw URLError(.unsupportedURL) }
        let fixture = try await makeModel(verifiedSession: false)
        let originalCredentials = fixture.credentials.storedEntries
        for provider in ModelProvider.all {
            let base = provider.allowsCustomAddress ? "https://custom.fixture.invalid/v1" : provider.baseURL
            let candidate = customModel(providerID: provider.id, baseURL: base)
            XCTAssertThrowsError(try fixture.model.saveCustomModel(candidate, apiKey: "guest-key-fixture")) { XCTAssertTrue(($0 as? ChatError)?.requiresLogin == true) }
            XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: provider.id, baseURL: base, modelIDs: ["fixture-model"], apiKey: "guest-key-fixture")) {
                XCTAssertTrue(($0 as? ChatError)?.requiresLogin == true)
            }
            XCTAssertThrowsError(try fixture.model.removeCustomModel(candidate)) { XCTAssertTrue(($0 as? ChatError)?.requiresLogin == true) }
            do {
                _ = try await fixture.model.fetchModelIDs(candidate, apiKey: "guest-key-fixture")
                XCTFail("A provider must not bypass Tora authentication")
            } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
        }
        XCTAssertEqual(fixture.credentials.storedEntries, originalCredentials)
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertTrue(try fixture.preferences.models(owner: fixture.model.owner).isEmpty)
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
        assertNoSecretInDefaults(fixture.defaults, secrets: ["guest-key-fixture"])
    }

    @MainActor
    func testDisabledModelSurvivesRestartButCannotSendOrRetryUntilExplicitlyReenabled() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        var candidate = customModel()
        candidate.enabled = false
        try fixture.model.saveCustomModel(candidate, apiKey: "disabled-model-key-fixture")
        let saved = try XCTUnwrap(fixture.model.customModels.first)
        fixture.preferences.selectModel(saved.id, owner: fixture.model.owner)
        let retained = Conversation(owner: fixture.model.owner, title: "停用模型历史", modelID: saved.id,
                                    messages: [ChatMessage(role: .user, text: "旧问题"), ChatMessage(role: .assistant, text: "旧部分回复", status: .failed)])
        try await fixture.store.save(retained)
        let reopened = AppModel(preferences: fixture.preferences, credentials: fixture.credentials, client: TestURLProtocol.client(), databaseURL: fixture.url)
        await reopened.bootstrap()
        XCTAssertEqual(reopened.customModels, [saved])
        XCTAssertEqual(reopened.selectedModel?.allowed, false)
        reopened.draft = "停用时不能发送"
        XCTAssertFalse(reopened.canSend)
        await reopened.openConversation(retained.id)
        XCTAssertFalse(reopened.canRetry)
        reopened.sendDraft()
        reopened.retryLastMessage()
        XCTAssertEqual(reopened.conversation, retained)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        try reopened.saveProviderModels(providerID: "custom", baseURL: saved.baseURL, modelIDs: [saved.model], apiKey: "")
        XCTAssertEqual(reopened.customModels.count, 1)
        XCTAssertEqual(reopened.customModels.first?.id, saved.id)
        XCTAssertTrue(reopened.canRetry)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty, "Reenabling may not automatically replay a reply")
    }

    @MainActor
    func testSingleBatchAndRemovalMutationsAreBlockedDuringGeneration() async throws {
        TestURLProtocol.installAccountResponses { _ in
            .stream([try fixtureDelta(text: "正在生成"), try fixtureDelta(text: "未接收的内容", finish: "stop"), "[DONE]"], delayNanoseconds: 150_000_000)
        }
        let fixture = try await makeModel()
        try fixture.model.saveProviderModels(providerID: "custom", baseURL: "https://custom.fixture.invalid/v1", modelIDs: ["a", "b"], apiKey: "active-model-key-fixture")
        let original = fixture.model.customModels
        let before = fixture.credentials.storedEntries
        await fixture.model.chooseModel(original[0].option)
        fixture.model.draft = "生成时不可修改凭据"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { fixture.model.conversation?.messages.last?.text == "正在生成" }
        XCTAssertThrowsError(try fixture.model.saveCustomModel(original[0], apiKey: "must-not-replace-fixture"))
        XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: "custom", baseURL: original[0].baseURL, modelIDs: ["c"], apiKey: "must-not-replace-fixture"))
        XCTAssertThrowsError(try fixture.model.removeCustomModel(original[0]))
        XCTAssertEqual(fixture.model.customModels, original)
        XCTAssertEqual(fixture.credentials.storedEntries, before)
        await fixture.model.stopGeneration()
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .stopped)
        try fixture.model.removeCustomModel(original[0])
        XCTAssertEqual(fixture.model.customModels, [original[1]])
        XCTAssertTrue(fixture.model.hasCredential(for: original[1]))
    }

    @MainActor
    private func makeModel(verifiedSession: Bool = true) async throws -> Fixture {
        let directory = try fixtureTemporaryDirectory()
        directories.append(directory)
        let url = directory.appending(path: "chat.sqlite3")
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        preferences.serviceURL = fixtureServiceURL.absoluteString
        let credentials = MemoryCredentials()
        let store = try await Task.detached { try ConversationStore(url: url) }.value
        let model = AppModel(preferences: preferences, credentials: credentials, client: TestURLProtocol.client(), databaseURL: url, store: store)
        await model.bootstrap()
        let fixture = Fixture(model: model, preferences: preferences, defaults: defaults, credentials: credentials, store: store, url: url)
        if verifiedSession { try await authenticate(fixture) }
        return fixture
    }

    @MainActor
    private func authenticate(_ fixture: Fixture, token: String = fixtureSessionToken) async throws {
        let session = try await fixture.model.authenticationService().session(token: token)
        try await fixture.model.acceptSession(session, from: fixtureServiceURL)
        XCTAssertTrue(fixture.model.isAuthenticated)
    }

    private func customModel(providerID: String = "custom", baseURL: String = "https://custom.fixture.invalid/v1") -> CustomModel {
        CustomModel(name: "Provider fixture", model: "fixture-model", baseURL: baseURL, providerID: providerID)
    }

    private func assertNoSecretInDefaults(_ defaults: MemoryDefaults, secrets: [String], file: StaticString = #filePath, line: UInt = #line) {
        let text = defaults.storedValues.map { value in
            if let data = value as? Data { return String(decoding: data, as: UTF8.self) }
            return String(describing: value)
        }.joined()
        for secret in secrets { XCTAssertFalse(text.contains(secret), "Credentials must never enter UserDefaults", file: file, line: line) }
    }

    private struct Fixture {
        let model: AppModel
        let preferences: ChatPreferences
        let defaults: MemoryDefaults
        let credentials: MemoryCredentials
        let store: ConversationStore
        let url: URL
    }
}
