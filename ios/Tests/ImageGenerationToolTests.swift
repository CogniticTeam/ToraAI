import Foundation
import XCTest
@testable import ToraChatCore

final class ImageGenerationToolTests: XCTestCase {
    func testDeepSeekDisabledThinkingReviewsTheProposedCallBeforeExecution() async throws {
        let model = ChatModel(id: "deepseek-tool-test", name: "DeepSeek", model: "deepseek-flash", source: .official, baseURL: nil, efforts: [], allowed: true)
        var user = WireMessage(role: .user, content: "按刚才的构图执行")
        user.allowsImageTool = true
        var previous = WireMessage(role: .assistant, content: "之前查到的构图资料")
        previous.serverToolCalls = [.object(["id": .string("previous-native-search")])]
        previous.reasoning = "先前的思考"
        for blocked in [false, true] {
            TestURLProtocol.install { request in
                let body = try fixtureRequestBody(request)
                XCTAssertEqual((body["thinking"] as? [String: String])?["type"], "disabled")
                let rows = try XCTUnwrap(body["messages"] as? [[String: Any]])
                if rows.last?["role"] as? String == "tool" {
                    XCTAssertEqual(body["tool_choice"] as? String, "none")
                    XCTAssertEqual((body["safety_check"] as? [String: String])?["level"], "high")
                    XCTAssertEqual(rows.last?["tool_call_id"] as? String, "image-fixture-call")
                    XCTAssertNotNil(rows.first(where: { $0["role"] as? String == "assistant" })?["server_tool_calls"])
                    if blocked { return .stream([try fixtureDelta(text: "", finish: "content_filter"), "[DONE]"]) }
                    return .stream([try fixtureDelta(text: "我会采用温暖的构图。", finish: "stop"), "[DONE]"])
                }
                XCTAssertNil(body["safety_check"])
                XCTAssertNil(body["title"])
                XCTAssertNil(rows.first(where: { $0["role"] as? String == "assistant" })?["server_tool_calls"])
                XCTAssertEqual((body["tools"] as? [[String: Any]])?.compactMap { $0["type"] as? String }, ["function"])
                return try fixtureImageToolReply(request, text: "不应直接展示的草稿", prompt: "forest sunrise")
            }
            var events: [ChatEvent] = []
            for try await event in ChatService(client: TestURLProtocol.client()).stream(model: model, credential: "fixture-key", messages: [previous, user], effort: nil,
                deepSeek: DeepSeekChatOptions(thinking: false, search: true, generateTitle: true)) { events.append(event) }
            XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 2)
            XCTAssertFalse(events.contains(.text("不应直接展示的草稿")))
            if blocked {
                XCTAssertTrue(events.contains(.refused))
                XCTAssertFalse(events.contains { if case .toolCall = $0 { return true }; return false })
            } else {
                let narration = try XCTUnwrap(events.firstIndex(of: .text("我会采用温暖的构图。")))
                let call = try XCTUnwrap(events.firstIndex { if case .toolCall = $0 { return true }; return false })
                XCTAssertLessThan(narration, call)
            }
        }
    }
    func testFragmentedCallsAssembleOnlyWhenComplete() throws {
        var buffer = ImageToolAccumulator()
        try buffer.append(index: 0, id: "call-1", name: "generate_", arguments: "{\"prompt\":\"forest")
        XCTAssertThrowsError(try buffer.finish())
        try buffer.append(index: 0, id: nil, name: "image", arguments: "\",\"use_reference_image\":false}")
        let call = try XCTUnwrap(buffer.finish())
        XCTAssertEqual(call.id, "call-1")
        XCTAssertEqual(try ImageGenerationTool.arguments(for: call), .init(prompt: "forest", use_reference_image: false))
    }
    func testUnexposedNamesMalformedArgumentsAndParallelCallsCannotExecute() throws {
        for call in [ChatToolCall(id: "1", name: "write_file", arguments: "{}"), ChatToolCall(id: "1", name: "generate_image", arguments: "{}"), ChatToolCall(id: "1", name: "generate_image", arguments: "{\"prompt\":\"\",\"use_reference_image\":false}")] {
            XCTAssertThrowsError(try ImageGenerationTool.arguments(for: call))
        }
        var calls = ImageToolAccumulator()
        XCTAssertThrowsError(try calls.append(index: 1, id: "2", name: "generate_image", arguments: "{}"))
    }
    func testToolResultWireFormatKeepsTheOriginalCallID() throws {
        var result = WireMessage(role: .tool, content: "{\"status\":\"success\"}")
        result.toolCallID = "from-model"
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
        XCTAssertEqual(value["role"] as? String, "tool")
        XCTAssertEqual(value["tool_call_id"] as? String, "from-model")
    }
    func testResponsesFunctionCallAndOpaqueReasoningAreAvailableOnlyWhenOffered() throws {
        let arguments = "{\"prompt\":\"forest\",\"use_reference_image\":false}"
        let body: [String: Any] = ["object": "response", "status": "completed", "output": [
            ["id": "rs-1", "type": "reasoning", "encrypted_content": "opaque-test", "summary": []],
            ["id": "fc-1", "type": "function_call", "call_id": "call-1", "name": "generate_image", "arguments": arguments]
        ]]
        let data = try JSONSerialization.data(withJSONObject: body)
        var parser = ChatGPTResponsesParser(allowsImageTools: true)
        var events = try parser.feed(data); events += try parser.finish()
        XCTAssertTrue(events.contains { if case .toolCall(let call) = $0 { return call.id == "call-1" }; return false })
        XCTAssertTrue(events.contains { if case .providerContext = $0 { return true }; return false })
        var disabled = ChatGPTResponsesParser()
        _ = try disabled.feed(data)
        XCTAssertThrowsError(try disabled.finish())
    }
    func testServiceRejectsCallsWhenNotOfferedAndRetainsNoCallOnModeration() async throws {
        let arguments = "{\"prompt\":\"forest\",\"use_reference_image\":false}"
        let event: [String: Any] = ["choices": [["delta": ["tool_calls": [["index": 0, "id": "real-call", "function": ["name": "generate_image", "arguments": arguments]]]]]]]
        let encoded = String(data: try JSONSerialization.data(withJSONObject: event), encoding: .utf8)!
        TestURLProtocol.install { _ in .stream([encoded, "{\"choices\":[{\"delta\":{},\"finish_reason\":\"content_filter\"}]}", "[DONE]"]) }
        var offered = WireMessage(role: .user, content: "any subject")
        offered.allowsImageTool = true
        let model = ChatModel(id: "test", name: "Test", model: "test", source: .custom, baseURL: "https://model.fixture.invalid", efforts: [], allowed: true)
        var received: [ChatEvent] = []
        for try await value in ChatService(client: TestURLProtocol.client()).stream(model: model, credential: "fixture", messages: [offered], effort: nil) { received.append(value) }
        XCTAssertFalse(received.contains { if case .toolCall = $0 { return true }; return false })
        XCTAssertTrue(received.contains(.refused))
        do {
            for try await _ in ChatService(client: TestURLProtocol.client()).stream(model: model, credential: "fixture", messages: [WireMessage(role: .user, content: "no tools")], effort: nil) {}
            XCTFail("Unexposed tools must fail")
        } catch { }
    }
}
