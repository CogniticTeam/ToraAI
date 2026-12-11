import Foundation
import XCTest
@testable import CoveyChatCore

final class VoiceHapticTests: XCTestCase {
    @MainActor
    func testColdPulseDoesNotWaitForStartupOrReplayWhenReady() {
        let hardware = FakeVoiceHaptics()
        let subject = VoiceHapticController(hardware: hardware)
        XCTAssertFalse(subject.pulse())
        subject.prepare()
        XCTAssertEqual(subject.state, .preparing)
        XCTAssertFalse(subject.pulse())
        XCTAssertEqual(hardware.plays, 0)
        hardware.finish(true)
        XCTAssertEqual(subject.state, .ready)
        XCTAssertEqual(hardware.plays, 0)
        XCTAssertTrue(subject.pulse())
        XCTAssertEqual(hardware.plays, 1)
    }

    @MainActor
    func testPreparedEngineStaysReadyAcrossModeSwitchAndRepeatedPreparation() {
        let hardware = FakeVoiceHaptics(), controller = VoiceHapticController(hardware: hardware)
        controller.prepare(); hardware.finish(true)
        for _ in 0..<20 { controller.prepare() }
        XCTAssertEqual(hardware.preparations, 1)
        XCTAssertTrue(controller.pulse()); XCTAssertTrue(controller.pulse())
        XCTAssertEqual(hardware.plays, 2)
    }

    @MainActor
    func testBackgroundDropsStaleStartupCompletion() {
        let hardware = FakeVoiceHaptics(), controller = VoiceHapticController(hardware: hardware)
        controller.prepare()
        controller.suspend()
        hardware.finish(true)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertFalse(controller.pulse())
        XCTAssertEqual(hardware.stops, 1)
        controller.prepare(); hardware.finish(true)
        XCTAssertTrue(controller.pulse())
    }

    @MainActor
    func testResetRebuildsReadinessWithoutReplayingAWaitingPulse() {
        let hardware = FakeVoiceHaptics(), controller = VoiceHapticController(hardware: hardware)
        controller.prepare(); hardware.finish(true)
        XCTAssertTrue(controller.pulse())
        hardware.invalidated?()
        XCTAssertEqual(controller.state, .preparing)
        XCTAssertFalse(controller.pulse())
        hardware.finish(true)
        XCTAssertEqual(hardware.plays, 1)
        XCTAssertTrue(controller.pulse())
        XCTAssertEqual(hardware.plays, 2)
    }

    @MainActor
    func testInterruptedWarmupCannotOverwriteItsReplacement() {
        let hardware = FakeVoiceHaptics(), controller = VoiceHapticController(hardware: hardware)
        controller.prepare(); hardware.invalidated?()
        hardware.finish(true)
        XCTAssertEqual(controller.state, .preparing)
        XCTAssertFalse(controller.pulse())
        hardware.finish(true)
        XCTAssertEqual(controller.state, .ready)
        XCTAssertEqual(hardware.plays, 0)
    }

    @MainActor
    func testPlaybackFailureImmediatelyRequestsFallbackAndOnlyFuturePulsesPlay() {
        let hardware = FakeVoiceHaptics(), controller = VoiceHapticController(hardware: hardware)
        controller.prepare(); hardware.finish(true); hardware.failPlay = true
        XCTAssertFalse(controller.pulse())
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(hardware.preparations, 1)
        hardware.failPlay = false
        controller.prepare(); hardware.finish(true)
        XCTAssertEqual(hardware.plays, 1)
        XCTAssertTrue(controller.pulse())
        XCTAssertEqual(hardware.plays, 2)
    }

    @MainActor
    func testFailedWarmupCanBeRetriedWithoutQueuedFeedback() {
        let hardware = FakeVoiceHaptics(), controller = VoiceHapticController(hardware: hardware)
        controller.prepare(); hardware.finish(false)
        XCTAssertFalse(controller.pulse())
        controller.prepare(); hardware.finish(true)
        XCTAssertEqual(hardware.preparations, 2)
        XCTAssertEqual(hardware.plays, 0)
        XCTAssertTrue(controller.pulse())
    }
}

@MainActor
private final class FakeVoiceHaptics: VoiceHapticHardware {
    var invalidated: (() -> Void)?
    var preparations = 0, plays = 0, stops = 0
    var failPlay = false
    private var completions: [@MainActor (Bool) -> Void] = []
    func prepare(completion: @escaping @MainActor (Bool) -> Void) { preparations += 1; completions.append(completion) }
    func finish(_ success: Bool) { completions.removeFirst()(success) }
    func play() throws { plays += 1; if failPlay { throw CocoaError(.featureUnsupported) } }
    func suspend() { stops += 1 }
}
