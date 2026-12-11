import XCTest
@testable import CoveyChatCore

final class VoiceAudioPreparationTests: XCTestCase {
    private func wav(_ samples: [Int16], channels: UInt16 = 1) -> Data {
        var data = Data("RIFF".utf8)
        func u32(_ n: UInt32) { var value = n.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        func u16(_ n: UInt16) { var value = n.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        u32(UInt32(samples.count * 2 + 36)); data.append(Data("WAVEfmt ".utf8)); u32(16)
        u16(1); u16(channels); u32(16000); u32(UInt32(32000 * Int(channels))); u16(channels * 2); u16(16)
        data.append(Data("data".utf8)); u32(UInt32(samples.count * 2))
        for sample in samples { var value = sample.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
        return data
    }
    private func samples(_ data: Data) -> [Int16] {
        stride(from: 44, to: data.count, by: 2).map { Int16(bitPattern: UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8) }
    }
    func testQuietSpeechGetsRealGainWithAnUnchangedWAVLayout() {
        let original = wav((0..<3200).map { $0 % 2 == 0 ? 80 : -80 })
        let enhanced = VoiceAudioPreparation.boostQuietSpeech(original)
        XCTAssertEqual(enhanced.count, original.count)
        XCTAssertEqual(enhanced.prefix(44), original.prefix(44))
        let peak = samples(enhanced).map { abs(Int($0)) }.max()!
        XCTAssertGreaterThan(peak, 800)
        XCTAssertLessThanOrEqual(peak, 80 * 32)
    }
    func testLoudSpeechDoesNotPreventNearbyWhisperEnhancementOrGetClipped() {
        let quiet: [Int16] = (0..<1920).map { $0 % 2 == 0 ? 60 : -60 }
        let loud: [Int16] = (0..<640).map { $0 % 2 == 0 ? 25000 : -25000 }
        let result = samples(VoiceAudioPreparation.boostQuietSpeech(wav(quiet + loud + quiet)))
        XCTAssertEqual(Array(result[1920..<2560]), loud)
        XCTAssertGreaterThan(abs(Int(result[1000])), 600)
        XCTAssertGreaterThan(abs(Int(result.last!)), 600)
        XCTAssertLessThan(result.map { abs(Int($0)) }.max()!, 32767)
    }
    func testSilenceDitherFullScaleAndUnsupportedAudioStayUnchanged() {
        for samples: [Int16] in [Array(repeating: 0, count: 3200), (0..<3200).map { $0 % 2 == 0 ? 2 : -2 }, (0..<3200).map { $0 % 2 == 0 ? Int16.max : Int16.min }] {
            let original = wav(samples)
            XCTAssertEqual(VoiceAudioPreparation.boostQuietSpeech(original), original)
        }
        let stereo = wav(Array(repeating: 40, count: 3200), channels: 2)
        XCTAssertEqual(VoiceAudioPreparation.boostQuietSpeech(stereo), stereo)
        XCTAssertEqual(VoiceAudioPreparation.boostQuietSpeech(Data("bad".utf8)), Data("bad".utf8))
    }
    func testDigitalPaddingIsRemovedWithSpeechAndSafetyMarginsPreserved() {
        let speech = (0..<4000).map { Int16($0 % 2 == 0 ? 200 : -200) }
        let original = wav(Array(repeating: 0, count: 16000) + speech + Array(repeating: 0, count: 32000))
        let trimmed = VoiceAudioPreparation.trimDigitalSilence(original)
        XCTAssertEqual(trimmed.count, 44 + (4800 + 4000 + 4800) * 2)
        let expected = wav(Array(repeating: 0, count: 4800) + speech + Array(repeating: 0, count: 4800))
        XCTAssertEqual(trimmed, expected)
    }
    func testQuietSpeechUnknownLayoutsAndShortRecordingsAreNotCut() {
        for value: Int16 in [0, 1, 3] {
            let original = wav(Array(repeating: value, count: 32000))
            XCTAssertEqual(VoiceAudioPreparation.trimDigitalSilence(original), original)
        }
        let stereo = wav(Array(repeating: 0, count: 32000), channels: 2)
        XCTAssertEqual(VoiceAudioPreparation.trimDigitalSilence(stereo), stereo)
        let malformed = Data("not a wav".utf8)
        XCTAssertEqual(VoiceAudioPreparation.trimDigitalSilence(malformed), malformed)
    }
}
