import CoreGraphics
import XCTest
@testable import CoveyChatCore

final class SidebarInteractionTests: XCTestCase {
    func testEveryWindowStartsWithHistoryClosed() {
        for width in [393.0, 744, 853, 1024, 1366] {
            let state = AppSidebarState()
            let layout = AppWindowLayout(width: width)
            XCTAssertFalse(state.isOpen)
            XCTAssertEqual(state.progress, 0)
            XCTAssertEqual(layout.chatWidth(historyProgress: state.progress), width)
            XCTAssertEqual(layout.chatOffset(historyProgress: state.progress), 0)
        }
    }

    func testDraggingUpdatesContinuouslyAndCancelReturnsToInitialState() {
        var state = AppSidebarState()
        state.updateDrag(translation: 75, width: 300)
        XCTAssertEqual(state.progress, 0.25)
        state.updateDrag(translation: 150, width: 300)
        XCTAssertEqual(state.progress, 0.5)
        state.cancelDrag()
        XCTAssertEqual(state.progress, 0)
        state.setOpen(true)
        state.updateDrag(translation: -60, width: 300)
        XCTAssertEqual(state.progress, 0.8, accuracy: 0.001)
        state.cancelDrag()
        XCTAssertTrue(state.isOpen)
        XCTAssertEqual(state.progress, 1)
    }

    func testTranslationPredictionAndDirectionLock() {
        XCTAssertTrue(SidebarDragPolicy.shouldOpen(initiallyOpen: false, translation: 150, predictedTranslation: 210, width: 300))
        XCTAssertFalse(SidebarDragPolicy.shouldOpen(initiallyOpen: false, translation: 30, predictedTranslation: 50, width: 300))
        XCTAssertFalse(SidebarDragPolicy.shouldOpen(initiallyOpen: true, translation: -150, predictedTranslation: -240, width: 300))
        XCTAssertTrue(SidebarDragPolicy.shouldOpen(initiallyOpen: true, translation: -20, predictedTranslation: -40, width: 300))
        XCTAssertTrue(SidebarDragPolicy.isHorizontal(x: 40, y: 8))
        XCTAssertFalse(SidebarDragPolicy.isHorizontal(x: 8, y: 40))
        XCTAssertFalse(SidebarDragPolicy.isHorizontal(x: 10, y: 1))
    }

    func testDragClampsAndHandlesZeroWidth() {
        XCTAssertEqual(SidebarDragPolicy.progress(initiallyOpen: false, translation: 1000, width: 300), 1)
        XCTAssertEqual(SidebarDragPolicy.progress(initiallyOpen: true, translation: -1000, width: 300), 0)
        XCTAssertEqual(SidebarDragPolicy.progress(initiallyOpen: false, translation: 10, width: 0), 0)
        XCTAssertEqual(SidebarDragPolicy.progress(initiallyOpen: true, translation: -10, width: 0), 1)
    }

    func testWideProgressKeepsTheMainColumnInsideTheCanvas() {
        let layout = AppWindowLayout(width: 951, compactHeight: true, expandedHandset: true)
        for progress in [0.0, 0.1, 0.5, 0.8, 1] {
            let width = layout.chatWidth(historyProgress: progress)
            let offset = layout.chatOffset(historyProgress: progress)
            XCTAssertGreaterThanOrEqual(width, 0)
            XCTAssertEqual(width + offset, layout.width, accuracy: 0.001)
        }
        XCTAssertEqual(layout.dockedSidebarWidth, 320)
        XCTAssertEqual(layout.chatWidth(historyProgress: 1), 630)
    }

    func testCompactProgressPushesRatherThanShrinksTheConversation() {
        let layout = AppWindowLayout(width: 393)
        XCTAssertEqual(layout.chatWidth(historyProgress: 0.5), 393)
        XCTAssertEqual(layout.chatOffset(historyProgress: 0.5), layout.drawerWidth / 2)
    }

    func testExpandedPhoneUsesTheOriginalWindowNotKeyboardViewport() {
        let geometry = AppWindowGeometry(width: 853, height: 600, trailingInset: 88, isPhone: true,
                                         statusBarFrame: CGRect(x: 773, y: 0, width: 80, height: 100))
        XCTAssertTrue(geometry.isExpandedPhone)
        XCTAssertTrue(geometry.hasTrailingStatusRegion)
        XCTAssertEqual(geometry.headerTrailingInset, 88)
        let layout = AppWindowLayout(width: geometry.width, compactHeight: true, expandedHandset: geometry.isExpandedPhone,
                                     headerTrailingInset: geometry.headerTrailingInset)
        XCTAssertTrue(layout.usesDockedSidebar)
        XCTAssertEqual(layout.headerTrailingInset, 88)
        XCTAssertEqual(layout.authenticationHeight(available: 250), 250)
        XCTAssertTrue(layout.usesDockedSidebar)
    }

    func testOrdinaryPhoneLandscapeDoesNotBecomeDuo() {
        let geometry = AppWindowGeometry(width: 932, height: 430, trailingInset: 44, isPhone: true)
        XCTAssertFalse(geometry.isExpandedPhone)
        XCTAssertEqual(geometry.headerTrailingInset, 0)
        XCTAssertFalse(AppWindowLayout(width: 932, compactHeight: true, expandedHandset: geometry.isExpandedPhone).usesDockedSidebar)
    }

    func testFoldMarkerIdentifiesTheDuoInnerScreenInPortrait() {
        let geometry = AppWindowGeometry(width: 669, height: 951, hasDisplayFold: true)
        XCTAssertTrue(geometry.isExpandedPhone)
    }

    func testDuoHorizontalClearanceAppliesOnlyToColumnsAtTheWindowEdges() {
        let geometry = AppWindowGeometry(width: 951, height: 669, leadingInset: 28, trailingInset: 70,
                                         statusBarFrame: CGRect(x: 0, y: 0, width: 54, height: 126),
                                         hasDisplayFold: true)
        XCTAssertEqual(geometry.horizontalClearance(columnStart: 0, columnWidth: 249),
                       AppHeaderClearance(leading: 54))
        XCTAssertEqual(geometry.horizontalClearance(columnStart: 250, columnWidth: 701),
                       AppHeaderClearance(trailing: 70))
    }

    func testDuoHeaderKeepsSafeInsetsWhenOtherOcclusionsDoNotIntersectTheToolbar() {
        let geometry = AppWindowGeometry(width: 951, height: 669, leadingInset: 24, trailingInset: 67,
                                         occlusionFrames: [CGRect(x: 400, y: 120, width: 24, height: 60)],
                                         hasDisplayFold: true)
        XCTAssertEqual(geometry.headerClearance(columnStart: 0, columnWidth: geometry.width),
                       AppHeaderClearance(leading: 24, trailing: 67))
    }

    func testFullWidthTabletStatusBarDoesNotReserveARightRail() {
        let geometry = AppWindowGeometry(width: 1024, height: 768, topInset: 24, isPhone: false,
                                         statusBarFrame: CGRect(x: 0, y: 0, width: 1024, height: 24))
        XCTAssertFalse(geometry.hasTrailingStatusRegion)
        XCTAssertFalse(geometry.isExpandedPhone)
        XCTAssertEqual(geometry.headerTrailingInset, 0)
        XCTAssertEqual(AppWindowLayout(width: 1024).dockedSidebarWidth, 345)
    }

    func testOnlyRealTrailingCornerStatusFramesAreReserved() {
        let right = AppWindowGeometry(width: 853, height: 600, isPhone: false,
                                      statusBarFrame: CGRect(x: 773, y: 0, width: 80, height: 100))
        XCTAssertTrue(right.isExpandedPhone)
        XCTAssertEqual(right.headerTrailingInset, 80)
        let middle = AppWindowGeometry(width: 853, height: 600, isPhone: false,
                                       statusBarFrame: CGRect(x: 100, y: 0, width: 80, height: 100))
        XCTAssertFalse(middle.isExpandedPhone)
        XCTAssertEqual(middle.headerTrailingInset, 0)
    }

    func testExpandedOpeningWorksAwayFromTheVeryEdgeAndAcrossHeader() {
        let layout = AppWindowLayout(width: 853, compactHeight: true, expandedHandset: true)
        for x in [25.0, 44, 72, 95] {
            XCTAssertTrue(SidebarDragPolicy.canBegin(startX: x, startY: 240, velocityX: 180, velocityY: 20, isOpen: false, layout: layout))
        }
        XCTAssertTrue(SidebarDragPolicy.canBegin(startX: 400, startY: 32, velocityX: 180, velocityY: 20, isOpen: false, layout: layout))
        XCTAssertTrue(SidebarDragPolicy.canBegin(startX: 400, startY: 240, velocityX: 180, velocityY: 20, isOpen: false, layout: layout))
    }

    func testEntireExpandedHistoryCanCloseWithoutFindingTheDivider() {
        let layout = AppWindowLayout(width: 853, compactHeight: true, expandedHandset: true)
        for x in [10.0, 44, 100, 180, 250, 280] {
            XCTAssertTrue(SidebarDragPolicy.canBegin(startX: x, startY: 200, velocityX: -180, velocityY: 20, isOpen: true, layout: layout))
        }
        XCTAssertFalse(SidebarDragPolicy.canBegin(startX: 400, startY: 200, velocityX: -180, velocityY: 20, isOpen: true, layout: layout))
    }

    func testSidebarRejectsVerticalScrollAndWrongDirectionBeforeRecognition() {
        let layout = AppWindowLayout(width: 853, expandedHandset: true)
        XCTAssertFalse(SidebarDragPolicy.canBegin(startX: 40, startY: 200, velocityX: 20, velocityY: 180, isOpen: false, layout: layout))
        XCTAssertFalse(SidebarDragPolicy.canBegin(startX: 40, startY: 200, velocityX: -180, velocityY: 20, isOpen: false, layout: layout))
        XCTAssertFalse(SidebarDragPolicy.canBegin(startX: 100, startY: 200, velocityX: 180, velocityY: 20, isOpen: true, layout: layout))
        XCTAssertFalse(SidebarDragPolicy.canBegin(startX: -10, startY: 20, velocityX: 180, velocityY: 20, isOpen: false, layout: layout))
    }

    func testExpandedChatGetsMoreThanHalfTheCanvasWithHistoryOpen() {
        for width in [680.0, 744, 800, 853, 960] {
            let layout = AppWindowLayout(width: width, compactHeight: true, expandedHandset: true)
            XCTAssertTrue(layout.usesDockedSidebar)
            XCTAssertGreaterThan(layout.chatWidth(historyProgress: 1), width * 0.60)
            XCTAssertEqual(layout.chatWidth(historyProgress: 1) + layout.chatOffset(historyProgress: 1), width)
        }
    }
}
