import XCTest
@testable import CoveyChatCore

final class WindowLayoutTests: XCTestCase {
    func testNarrowWindowsKeepThePhoneDrawer() {
        for width in [320.0, 375, 393, 430, 600, 719] {
            let layout = AppWindowLayout(width: width)
            XCTAssertFalse(layout.usesDockedSidebar)
            XCTAssertEqual(layout.chatWidth(sidebarCollapsed: false), width)
            XCTAssertEqual(layout.chatOffset(sidebarCollapsed: false, historyOpen: true), layout.drawerWidth)
            XCTAssertTrue(layout.hasOverlayHistory(open: true))
        }
    }

    func testTabletAndExpandedWindowsUseTwoColumns() {
        for width in [720.0, 744, 768, 834, 951, 1024, 1180, 1366] {
            let layout = AppWindowLayout(width: width)
            XCTAssertTrue(layout.usesDockedSidebar)
            XCTAssertTrue(layout.hasDockedSidebar(collapsed: false))
            XCTAssertFalse(layout.hasOverlayHistory(open: true))
            XCTAssertEqual(layout.dockedSidebarWidth / width, 960.0 / 2853.0, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(layout.chatWidth(sidebarCollapsed: false), 459)
            XCTAssertEqual(layout.chatWidth(sidebarCollapsed: false) + layout.dockedSidebarWidth + 1, width, accuracy: 0.001)
            XCTAssertEqual(layout.chatOffset(sidebarCollapsed: false, historyOpen: false), layout.dockedSidebarWidth + 1)
        }
    }

    func testCollapsingDockedSidebarRestoresTheChatColumn() {
        let layout = AppWindowLayout(width: 1024)
        XCTAssertFalse(layout.historyVisible(collapsed: true, open: true))
        XCTAssertEqual(layout.chatWidth(sidebarCollapsed: true), 1024)
        XCTAssertEqual(layout.chatOffset(sidebarCollapsed: true, historyOpen: true), 0)
        XCTAssertTrue(layout.historyVisible(collapsed: false, open: false))
    }

    func testResizingExpandedWindowFillsTheCurrentViewportAtEverySidebarPosition() {
        for width in [681.0, 765, 820, 853, 891, 951] {
            let layout = AppWindowLayout(width: width, expandedHandset: true)
            for progress in [0.0, 0.25, 0.5, 1.0] {
                let left = layout.chatOffset(historyProgress: progress)
                XCTAssertEqual(left + layout.chatWidth(historyProgress: progress), width, accuracy: 0.001)
            }
        }
    }

    func testCompactHeightDoesNotCreatePhoneLandscapeColumns() {
        for width in [720.0, 844, 932, 1024] {
            let layout = AppWindowLayout(width: width, compactHeight: true)
            XCTAssertFalse(layout.usesDockedSidebar)
            XCTAssertFalse(layout.usesFormPresentation)
            XCTAssertEqual(layout.chatWidth(sidebarCollapsed: false), width)
        }
    }

    func testAccessibilityTextUsesAMoreConservativeBreakpoint() {
        XCTAssertFalse(AppWindowLayout(width: 834, accessibilityText: true).usesDockedSidebar)
        XCTAssertFalse(AppWindowLayout(width: 999, accessibilityText: true).usesDockedSidebar)
        XCTAssertTrue(AppWindowLayout(width: 1000, accessibilityText: true).usesDockedSidebar)
        XCTAssertTrue(AppWindowLayout(width: 1024, accessibilityText: true).usesDockedSidebar)
    }

    func testPresentationUsesTheWindowNotTheNarrowChatColumn() {
        let layout = AppWindowLayout(width: 744)
        XCTAssertLessThan(layout.chatWidth(sidebarCollapsed: false), 600)
        XCTAssertTrue(layout.usesFormPresentation)
        XCTAssertFalse(AppWindowLayout(width: 599).usesFormPresentation)
        XCTAssertTrue(AppWindowLayout(width: 600).usesFormPresentation)
    }

    func testKeyboardHeightDoesNotChangeNavigationMode() {
        let layout = AppWindowLayout(width: 1024)
        XCTAssertEqual(layout.authenticationHeight(available: 1200), 860)
        XCTAssertEqual(layout.authenticationHeight(available: 420), 420)
        XCTAssertTrue(layout.usesDockedSidebar)
        XCTAssertEqual(layout.chatWidth(sidebarCollapsed: false), 678)
    }

    func testAuthenticationIsBoundedAndStillFitsSmallWindows() {
        XCTAssertEqual(AppWindowLayout(width: 320).authenticationWidth, 320)
        XCTAssertEqual(AppWindowLayout(width: 393).authenticationWidth, 393)
        XCTAssertEqual(AppWindowLayout(width: 1024).authenticationWidth, 652)
        XCTAssertEqual(AppWindowLayout(width: 1366).authenticationHeight(available: 1366), 860)
        XCTAssertEqual(AppWindowLayout(width: 844, compactHeight: true).authenticationHeight(available: 300), 300)
    }

    func testNarrowVerificationLeavesRoomForTheRealWidget() {
        for width in [300.0, 320, 340, 348, 393, 560, 1024] {
            let layout = AppWindowLayout(width: width)
            XCTAssertGreaterThanOrEqual(layout.verificationInset, 0)
            XCTAssertLessThanOrEqual(layout.verificationInset, 24)
            XCTAssertGreaterThanOrEqual(width - layout.verificationInset * 2, 300)
        }
        XCTAssertEqual(AppWindowLayout(width: 320).verificationInset, 10)
        XCTAssertEqual(AppWindowLayout(width: 393).verificationInset, 24)
    }

    func testInitialZeroAndVerySmallWidthsNeverCreateNegativeFrames() {
        for width in [0.0, 20, 44, 200, 320] {
            let layout = AppWindowLayout(width: width)
            XCTAssertGreaterThanOrEqual(layout.historyWidth, 0)
            XCTAssertLessThanOrEqual(layout.historyWidth, width)
            XCTAssertGreaterThanOrEqual(layout.chatWidth(sidebarCollapsed: false), 0)
            XCTAssertLessThanOrEqual(layout.authenticationWidth, width)
        }
    }

    func testWindowModeChangeClosesOnlyTransientHistory() {
        for route in [AppSheet.settings, .models, .verification, .login] {
            var presentation = AppPresentationState()
            _ = presentation.transition(from: nil, to: .history)
            XCTAssertEqual(presentation.clearTransientHistory(current: route), route)
            XCTAssertFalse(presentation.historyOpen)
        }
        var presentation = AppPresentationState()
        _ = presentation.transition(from: nil, to: .history)
        XCTAssertNil(presentation.clearTransientHistory(current: .history))
        XCTAssertFalse(presentation.historyOpen)
        XCTAssertNil(presentation.dismissing(.settings, current: nil))
    }
}
