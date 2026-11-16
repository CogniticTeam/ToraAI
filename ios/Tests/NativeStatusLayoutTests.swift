import CoreGraphics
import XCTest
@testable import ToraChatCore

final class NativeStatusLayoutTests: XCTestCase {
    func testCanvasUsesTheTrailingSafeAreaWithoutReservingAWholeColumn() {
        let geometry = AppWindowGeometry(width: 853, height: 600, trailingInset: 88, isPhone: true,
                                         statusBarFrame: CGRect(x: 773, y: 0, width: 80, height: 100))
        XCTAssertEqual(geometry.canvasWidth(available: 765), 853)
        XCTAssertEqual(geometry.headerTrailingInset, 88)
        XCTAssertEqual(geometry.statusBarFrame, CGRect(x: 773, y: 0, width: 80, height: 100))
    }

    func testAlreadyFullWidthCanvasDoesNotDoubleCountTheInset() {
        let geometry = AppWindowGeometry(width: 853, height: 600, trailingInset: 88, isPhone: true)
        XCTAssertEqual(geometry.canvasWidth(available: 853), 853)
    }

    func testStaleWindowGeometryCannotExpandAFoldedViewport() {
        let geometry = AppWindowGeometry(width: 853, height: 600, trailingInset: 88, isPhone: true)
        XCTAssertEqual(geometry.canvasWidth(available: 393), 393)
        XCTAssertEqual(geometry.canvasWidth(available: 1024), 1024)
        XCTAssertEqual(geometry.canvasWidth(available: 0), 0)
    }

    func testTabletKeepsItsNormalSafeArea() {
        let geometry = AppWindowGeometry(width: 1024, height: 768, topInset: 24,
                                         statusBarFrame: CGRect(x: 0, y: 0, width: 1024, height: 24))
        XCTAssertFalse(geometry.isExpandedPhone)
        XCTAssertEqual(geometry.canvasWidth(available: 1000), 1000)
        XCTAssertEqual(geometry.headerTrailingInset, 0)
    }

    func testAsymmetricTrailingRailWorksWithoutPhoneTraits() {
        let geometry = AppWindowGeometry(width: 853, height: 600, trailingInset: 88,
                                         statusBarFrame: CGRect(x: 0, y: 0, width: 853, height: 24))
        XCTAssertTrue(geometry.isExpandedPhone)
        XCTAssertEqual(geometry.canvasWidth(available: 765), 853)
    }

    func testSymmetricInsetsDoNotTurnATabletIntoDuo() {
        XCTAssertFalse(AppWindowGeometry(width: 1024, height: 768, leadingInset: 44, trailingInset: 44).isExpandedPhone)
    }

    func testEditorConfirmationOwnsTheTrailingToolbar() {
        for sheet in [AppSheet.history, .models, .settings] {
            XCTAssertTrue(sheet.showsRootClose(confirmationOwnsTrailing: false))
            XCTAssertFalse(sheet.showsRootClose(confirmationOwnsTrailing: true))
        }
        XCTAssertFalse(AppSheet.login.showsRootClose(confirmationOwnsTrailing: false))
        XCTAssertFalse(AppSheet.verification.showsRootClose(confirmationOwnsTrailing: false))
    }

    func testUnifiedModelRowsHaveOnlyTheThreeRequestedSourceTags() {
        XCTAssertEqual(ModelSource.official.selectionLabel, "官方")
        XCTAssertEqual(ModelSource.custom.selectionLabel, "自定义")
        XCTAssertEqual(ModelSource.chatGPT.selectionLabel, "ChatGPT")
    }

    func testInactiveFoldIdentifiesAnExpandedInnerDisplayWithoutPhoneTraits() {
        let geometry = AppWindowGeometry(width: 951, height: 669, hasDisplayFold: true)
        XCTAssertTrue(geometry.isExpandedPhone)
        XCTAssertFalse(AppWindowGeometry(width: 393, height: 853, hasDisplayFold: true).isExpandedPhone)
    }

    func testNativeCapsuleIsAvoidedByChatToolbarOnly() {
        let geometry = AppWindowGeometry(width: 951, height: 669, trailingInset: 88,
            occlusionFrames: [CGRect(x: 863, y: 0, width: 88, height: 72)], hasDisplayFold: true)
        XCTAssertEqual(geometry.headerClearance(columnStart: 0, columnWidth: 285), AppHeaderClearance())
        XCTAssertEqual(geometry.headerClearance(columnStart: 286, columnWidth: 665), AppHeaderClearance(trailing: 88))
        XCTAssertEqual(geometry.canvasWidth(available: 863), 951)
    }

    func testRotatedSystemControlsOnLeftDoNotConsumeRightToolbarSpace() {
        let geometry = AppWindowGeometry(width: 951, height: 669, leadingInset: 60,
            occlusionFrames: [CGRect(x: 0, y: 0, width: 60, height: 72)], hasDisplayFold: true)
        XCTAssertEqual(geometry.headerClearance(columnStart: 0, columnWidth: 285), AppHeaderClearance(leading: 60))
        XCTAssertEqual(geometry.headerClearance(columnStart: 286, columnWidth: 665), AppHeaderClearance())
        XCTAssertEqual(geometry.canvasWidth(available: 891), 951)
    }

    func testLowerOcclusionDoesNotReserveAFullHeightRailOrShiftTheHeader() {
        let geometry = AppWindowGeometry(width: 951, height: 669, trailingInset: 88,
            occlusionFrames: [CGRect(x: 863, y: 400, width: 88, height: 100)], hasDisplayFold: true)
        XCTAssertEqual(geometry.headerClearance(columnStart: 0, columnWidth: 951), AppHeaderClearance())
    }

    func testOcclusionOutsideTheWindowIsClampedAtColumnBounds() {
        let geometry = AppWindowGeometry(width: 951, height: 669,
            occlusionFrames: [CGRect(x: 900, y: -5, width: 80, height: 80)], hasDisplayFold: true)
        XCTAssertEqual(geometry.headerClearance(columnStart: 286, columnWidth: 665), AppHeaderClearance(trailing: 51))
    }
}
