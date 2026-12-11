import XCTest
@testable import CoveyChatCore

@MainActor
final class StreamedSpeechTests: XCTestCase {
    func testEverySelectableVoiceReachesThePCMAndWAVRequests() async throws {
        for voice in SpeechVoice.allCases {
            var wav = Data(repeating: 0, count: 44)
            wav.replaceSubrange(0..<4, with: Data("RIFF".utf8))
            wav.replaceSubrange(8..<12, with: Data("WAVE".utf8))
            let audio = wav
            TestURLProtocol.install { request in
                let body = try fixtureRequestBody(request)
                XCTAssertEqual(body["voice_id"] as? String, voice.rawValue)
                if body["format"] as? String == "pcm" {
                    return HTTPFixture(headers: ["Content-Type": "audio/pcm"], chunks: [Data(repeating: 0, count: 8192)])
                }
                return HTTPFixture(headers: ["Content-Type": "audio/wav"], chunks: [audio])
            }
            let service = SpeechSynthesisService(client: TestURLProtocol.client())
            let synthesized = try await service.synthesize("test", apiKey: "fixture-key", voice: voice)
            XCTAssertEqual(synthesized, audio)
            try await service.streamPCM("test", apiKey: "fixture-key", voice: voice) { data in
                XCTAssertEqual(data.count, 8192)
            }
        }
    }

    private final class Collected {
        var parts: [Data] = []
        var first: Date?
    }
    func testFirstAudioIsDeliveredBeforeTheEntireResponseFinishes() async throws {
        let first = Data(repeating: 0, count: 8192), second = Data(repeating: 1, count: 8192)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.host, "api.deepseek.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer pcm-key")
            XCTAssertEqual(try fixtureRequestBody(request)["format"] as? String, "pcm")
            return HTTPFixture(headers: ["Content-Type": "audio/pcm; rate=24000; bits=16; channels=1"], chunks: [first, second], delayNanoseconds: 150_000_000)
        }
        let collected = Collected()
        try await SpeechSynthesisService(client: TestURLProtocol.client()).streamPCM("流式语音测试", apiKey: "pcm-key") { data in
            if collected.first == nil { collected.first = Date() }
            collected.parts.append(data)
        }
        XCTAssertEqual(collected.parts, [first, second])
        XCTAssertGreaterThan(Date().timeIntervalSince(try XCTUnwrap(collected.first)), 0.1)
    }
    func testIncompletePCMAndProviderCredentialErrorsFailInsteadOfPretendingPlaybackFinished() async throws {
        for status in [200, 401] {
            TestURLProtocol.install { _ in HTTPFixture(status: status, headers: ["Content-Type": "audio/pcm"], chunks: [Data([0, 1, 2])]) }
            do {
                try await SpeechSynthesisService(client: TestURLProtocol.client()).streamPCM("test", apiKey: "key") { _ in }
                XCTFail("Invalid audio must fail")
            } catch {
                if status == 401 {
                    XCTAssertTrue((error as? ChatError)?.invalidatesDeepSeekCredential == true)
                    XCTAssertFalse((error as? ChatError)?.requiresLogin == true)
                }
            }
        }
    }
}
