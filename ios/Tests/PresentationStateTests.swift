import XCTest
@testable import CoveyChatCore

final class PresentationStateTests: XCTestCase {
    func testHistoryOpensAndSelectingAConversationClosesIt() {
        var state = AppPresentationState()
        XCTAssertEqual(state.transition(from: nil, to: .history), .history)
        XCTAssertTrue(state.historyOpen)
        XCTAssertNil(state.transition(from: .history, to: nil))
        XCTAssertFalse(state.historyOpen)
    }

    func testModalDismissalReturnsToTheOpenDrawer() {
        var state = AppPresentationState()
        _ = state.transition(from: nil, to: .history)
        XCTAssertEqual(state.transition(from: .history, to: .settings), .settings)
        XCTAssertTrue(state.historyOpen)
        XCTAssertEqual(state.transition(from: .settings, to: nil), .history)
        XCTAssertEqual(state.transition(from: nil, to: .history), .history)
        XCTAssertTrue(state.historyOpen)
        XCTAssertNil(state.transition(from: .history, to: nil))
        XCTAssertFalse(state.historyOpen)
    }

    func testModalOpenedFromChatDoesNotCreateADrawer() {
        for route in [AppSheet.models, .settings, .verification] {
            var state = AppPresentationState()
            XCTAssertEqual(state.transition(from: nil, to: route), route)
            XCTAssertNil(state.transition(from: route, to: nil))
            XCTAssertFalse(state.historyOpen)
        }
    }

    func testLoginIsAnOverlayAndClosesTheDrawerOnExit() {
        var state = AppPresentationState()
        _ = state.transition(from: nil, to: .history)
        XCTAssertEqual(state.transition(from: .history, to: .login), .login)
        XCTAssertTrue(state.historyOpen)
        XCTAssertNil(state.modal(for: .login))
        XCTAssertNil(state.transition(from: .login, to: nil))
        XCTAssertFalse(state.historyOpen)
    }

    func testMovingFromLoginToSettingsRetainsTheDrawerOrigin() {
        var state = AppPresentationState()
        _ = state.transition(from: nil, to: .history)
        _ = state.transition(from: .history, to: .login)
        XCTAssertEqual(state.transition(from: .login, to: .settings), .settings)
        XCTAssertEqual(state.dismissing(.settings, current: .settings), .history)
        XCTAssertTrue(state.historyOpen)
    }

    func testStaleDismissalCannotClearANewerDestination() {
        var state = AppPresentationState()
        XCTAssertEqual(state.dismissing(.settings, current: .login), .login)
        XCTAssertEqual(state.dismissing(.settings, current: .models), .models)
        XCTAssertEqual(state.dismissing(.models, current: .history), .history)
        XCTAssertEqual(state.dismissing(nil, current: .settings), .settings)
        XCTAssertNil(state.dismissing(.settings, current: .settings))
        _ = state.transition(from: nil, to: .history)
        XCTAssertEqual(state.dismissing(.verification, current: .verification), .history)
        XCTAssertNil(state.dismissing(.verification, current: nil))
    }

    func testOnlyStandardModalRoutesArePresentedAsSheets() {
        let state = AppPresentationState()
        XCTAssertNil(state.modal(for: nil))
        XCTAssertNil(state.modal(for: .history))
        XCTAssertNil(state.modal(for: .login))
        XCTAssertEqual(state.modal(for: .settings), .settings)
        XCTAssertEqual(state.modal(for: .models), .models)
        XCTAssertEqual(state.modal(for: .verification), .verification)
    }
}
