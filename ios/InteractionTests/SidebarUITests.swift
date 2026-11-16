import XCTest

@MainActor
final class SidebarUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 15))
    }

    func testExpandedPanFromWideOpeningAreaAndWholeSidebar() {
        let bounds = app.frame
        drag(from: CGPoint(x: 80, y: bounds.height * 0.45), to: CGPoint(x: 380, y: bounds.height * 0.45))
        XCTAssertTrue(app.buttons["收起历史侧栏"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textFields["搜索对话内容"].isHittable)
        capture("expanded-sidebar-open")

        // The row's body is well away from the old 22pt divider strip.
        drag(from: CGPoint(x: 190, y: bounds.height * 0.45), to: CGPoint(x: 5, y: bounds.height * 0.45))
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.textFields["搜索对话内容"].isHittable)
        capture("expanded-sidebar-closed")
    }

    func testCompactPhoneSidebarOpensFromScreenEdgeAndClosesByDragging() {
        app.terminate(); app.launchArguments = ["--sidebar-frame-metrics"]; app.launch()
        XCTAssertTrue(waitForHittable(app.buttons["chat-history-toggle"]))
        let bounds = app.frame
        drag(from: CGPoint(x: 20, y: bounds.height * 0.45), to: CGPoint(x: bounds.width * 0.8, y: bounds.height * 0.45))
        XCTAssertTrue(waitForHittable(app.textFields["history-search-field"]))
        capture("compact-phone-sidebar-edge-open")
        drag(from: CGPoint(x: 170, y: bounds.height * 0.45), to: CGPoint(x: 3, y: bounds.height * 0.45))
        XCTAssertTrue(waitForHittable(app.buttons["chat-history-toggle"]))
        XCTAssertFalse(app.textFields["history-search-field"].isHittable)
        capture("compact-phone-sidebar-drag-closed")
    }

    func testVerticalHistoryScrollAndTapStillWork() {
        app.buttons["打开聊天历史"].tap()
        let history = app.collectionViews.firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 3))
        let before = history.buttons.firstMatch.label
        drag(from: CGPoint(x: 150, y: 480), to: CGPoint(x: 152, y: 190))
        XCTAssertTrue(app.buttons["收起历史侧栏"].exists)
        XCTAssertNotEqual(before, history.buttons.firstMatch.label)
        history.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["复制回答"].waitForExistence(timeout: 3))
    }

    func testKeyboardDismissalCopyAndUnifiedModelPicker() {
        app.buttons["打开聊天历史"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "布局测试对话 1")).firstMatch.tap()
        let copy = app.buttons["复制回答"]
        XCTAssertTrue(waitForHittable(copy))
        let composer = app.textViews["消息"].firstMatch
        let multiline = app.textViews["消息"].firstMatch
        let input = composer.exists ? composer : multiline
        input.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        input.typeText("草稿应保留")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        // The header gutter stays visible even with a keyboard in a compact landscape window.
        let newChat = app.buttons["新对话"].frame
        let blankX = min(app.frame.width * 0.7, app.buttons["chat-auto-readout"].frame.minX - 16)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: blankX, dy: newChat.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(copy.waitForExistence(timeout: 3))
        app.buttons["复制回答"].tap()
        XCTAssertTrue(app.buttons["已复制回答"].waitForExistence(timeout: 2))
        XCTAssertTrue(input.value as? String == "草稿应保留")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["全部模型"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["官方"].exists)
        XCTAssertTrue(app.staticTexts["自定义"].exists)
        capture("all-models")
    }

    func testComposerOuterWhitespaceDismissesKeyboard() {
        let input = app.textViews["消息"].firstMatch
        input.tap()
        input.typeText("保留这段草稿")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width - 24, dy: input.frame.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(input.value as? String, "保留这段草稿")
    }

    func testSidebarSearchDismissesWithoutLosingQuery() {
        app.buttons["打开聊天历史"].tap()
        let search = app.textFields["搜索对话内容"]
        search.tap()
        search.typeText("布局")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width * 0.6, dy: 100)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(search.value as? String, "布局")
    }

    func testLoginFieldsCanSwitchFocusAndDismissFromPageWhitespace() {
        app.terminate()
        app.launchArguments = ["--show-login"]
        app.launch()
        XCTAssertTrue(app.buttons["密码登录"].waitForExistence(timeout: 10))
        app.buttons["已阅读并同意用户协议与隐私政策"].tap()
        app.buttons["密码登录"].tap()
        let account = app.textFields["邮箱或用户名"]
        account.tap()
        account.typeText("layout@fixture.invalid")
        let password = app.secureTextFields["密码"]
        password.tap()
        password.typeText("fixture-password")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 24, dy: account.frame.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(account.value as? String, "layout@fixture.invalid")
    }

    func testKeychainLoginSurvivesProcessRestartAndExplicitSignOut() {
        signInToPersistentFixture()
        app.terminate()
        app.launchArguments = ["--persistent-login-fixture"]
        app.launch()
        XCTAssertTrue(waitForHittable(app.buttons["打开聊天历史"]))
        XCTAssertFalse(app.buttons["密码登录"].exists)
        capture("saved-login-restored-after-restart")
        app.buttons["打开聊天历史"].tap()
        app.buttons["更多选项"].tap()
        app.buttons["设置"].tap()
        let signOut = app.buttons["退出登录"].firstMatch
        for _ in 0..<5 where !signOut.isHittable { app.swipeUp() }
        XCTAssertTrue(signOut.waitForExistence(timeout: 3))
        signOut.tap()
        let confirmation = app.sheets["退出登录？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["退出登录"].tap()
        XCTAssertTrue(app.buttons["密码登录"].waitForExistence(timeout: 5))
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["密码登录"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["打开聊天历史"].isHittable)
    }

    func testExpiredKeychainLoginReturnsToAuthenticationAndClearsSavedSession() {
        signInToPersistentFixture()
        app.terminate()
        app.launchArguments = ["--persistent-login-fixture", "--reject-saved-login"]
        app.launch()
        XCTAssertTrue(app.buttons["密码登录"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["打开聊天历史"].isHittable)
        app.terminate()
        app.launchArguments = ["--persistent-login-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["密码登录"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["打开聊天历史"].isHittable)
    }

    private func signInToPersistentFixture() {
        let passwordPrompt = addUIInterruptionMonitor(withDescription: "Dismiss optional system password saving") { alert in
            for title in ["以后", "Not Now"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        defer { removeUIInterruptionMonitor(passwordPrompt) }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--persistent-login-fixture", "--reset-saved-login"]
        app.launch()
        XCTAssertTrue(app.buttons["密码登录"].waitForExistence(timeout: 10))
        app.buttons["已阅读并同意用户协议与隐私政策"].tap()
        app.buttons["密码登录"].tap()
        app.textFields["邮箱或用户名"].tap()
        app.textFields["邮箱或用户名"].typeText("layout@fixture.invalid")
        app.secureTextFields["密码"].tap()
        app.secureTextFields["密码"].typeText("fixture-password-not-real")
        app.buttons["登录"].tap()
        // Prompt handling is triggered by an interaction, not by an accessibility query.
        app.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        _ = springboard.buttons["以后"].waitForExistence(timeout: 2)
        let promptHosts: [XCUIApplication] = [app, springboard, XCUIApplication(bundleIdentifier: "com.apple.AuthenticationServicesUI"), XCUIApplication(bundleIdentifier: "com.apple.AutoFillUI")]
        for host in promptHosts where host.state != .notRunning {
            for title in ["以后", "Not Now"] where host.buttons[title].exists && host.buttons[title].isHittable {
                host.buttons[title].tap()
            }
        }
        let ready = waitForHittable(app.buttons["打开聊天历史"])
        if !ready { add(XCTAttachment(string: app.debugDescription)) }
        XCTAssertTrue(ready)
    }

    private func waitForHittable(_ element: XCUIElement) -> Bool {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in element.isHittable }, object: nil)
        return XCTWaiter.wait(for: [condition], timeout: 10) == .completed
    }

    func testAllFifteenDesktopLanguagesRenderInTheApp() {
        let languages: [(String, String)] = [
            ("en-US", "New chat"), ("en-GB", "New chat"), ("zh", "新对话"), ("zh-HK", "新對話"), ("zh-TW", "新對話"),
            ("ja", "新しい会話"), ("ko", "새 대화"), ("fr", "Nouvelle conversation"), ("de", "Neue Unterhaltung"),
            ("it", "Nuova conversazione"), ("ar", "محادثة جديدة"), ("es", "Nueva conversación"), ("pt", "Nova Conversa"),
            ("ru", "Новый разговор"), ("hi", "नई बातचीत")
        ]
        XCUIDevice.shared.orientation = .portrait
        for (code, newChat) in languages {
            app.terminate()
            app.launchArguments = ["--ui-language", code, "--empty-history"]
            app.launch()
            let button = app.buttons["chat-new-conversation"]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertEqual(button.label, newChat)
            let input = app.textViews["chat-message-field"].firstMatch
            XCTAssertTrue(input.isHittable)
            for control in [button, app.buttons["chat-history-toggle"], app.buttons["chat-model-picker"]] {
                XCTAssertGreaterThanOrEqual(control.frame.minX, app.frame.minX - 0.1)
                XCTAssertLessThanOrEqual(control.frame.maxX, app.frame.maxX + 0.1)
            }
            capture("language-" + code)
        }
    }

    func testLanguageSwitchPreservesDraftAndSurvivesRelaunch() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--persistent-language-fixture", "--reset-language-fixture", "--empty-history"]
        app.launch()
        let editor = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap(); editor.typeText("Keep this draft 世界")
        app.buttons["chat-history-toggle"].tap()
        app.buttons["更多选项"].tap()
        app.buttons["设置"].tap()
        app.buttons["app-language-settings"].tap()
        XCTAssertTrue(app.buttons["app-language-system"].exists)
        app.buttons["app-language-en-US"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        capture("language-settings-live-switch")
        let close = app.buttons["panel-close"].firstMatch
        XCTAssertTrue(close.exists); close.tap()
        let historyDismiss = app.buttons["chat-history-dismiss"]
        if historyDismiss.exists { historyDismiss.tap() }
        XCTAssertEqual(editor.value as? String, "Keep this draft 世界")
        app.terminate()
        app.launchArguments = ["--persistent-language-fixture", "--empty-history"]
        app.launch()
        XCTAssertTrue(app.buttons["chat-new-conversation"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["chat-new-conversation"].label, "New chat")
    }

    func testArabicModelControlsAndPhysicalSidebarPlacement() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--ui-language", "ar", "--empty-history", "--dark"]
        app.launch()
        let history = app.buttons["chat-history-toggle"]
        let newChat = app.buttons["chat-new-conversation"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertLessThan(history.frame.maxX, newChat.frame.minX)
        app.buttons["chat-model-picker"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        app.buttons["chat-model-picker"].tap()
        XCTAssertTrue(app.navigationBars["جميع النماذج"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.switches["وضع التفكير"].exists)
        capture("arabic-model-controls")
        app.buttons["panel-close"].tap()
        history.tap()
        let search = app.textFields["history-search-field"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(search.frame.minX, app.frame.minX - 1)
        // Empty RTL fields can report non-hittable in AX; exercise real touch and typing.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        search.typeText("abc")
        XCTAssertEqual(search.value as? String, "abc")
        capture("arabic-sidebar-layout")
    }

    func testFeedbackToastIsUpperMiddleTransientAndDoesNotShiftTheHeader() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--feedback-fixture", "--dark"]; app.launch()
        let toast = app.otherElements["app-feedback-toast"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 6))
        XCTAssertEqual(app.otherElements.matching(identifier: "app-feedback-toast").count, 1)
        XCTAssertEqual(toast.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertGreaterThan(toast.frame.midY, app.frame.height * 0.18)
        XCTAssertLessThan(toast.frame.midY, app.frame.height * 0.48)
        let header = app.buttons["新对话"].frame
        capture("upper-feedback-chat")
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["新对话"].frame, header)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        XCTAssertTrue(toast.waitForExistence(timeout: 3))
        XCTAssertEqual(app.otherElements.matching(identifier: "app-feedback-toast").count, 1)
        XCTAssertEqual(toast.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertGreaterThan(toast.frame.midY, app.frame.height * 0.18)
        XCTAssertLessThan(toast.frame.midY, app.frame.height * 0.52)
        capture("upper-feedback-model-sheet")
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))
        app.buttons["关闭"].tap()
        XCTAssertFalse(toast.exists)
    }

    func testFeedbackToastAppearsUpperMiddleOverFullScreenLogin() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--feedback-fixture", "--show-login"]; app.launch()
        let toast = app.otherElements["app-feedback-toast"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 6))
        XCTAssertGreaterThan(toast.frame.midY, app.frame.height * 0.18)
        XCTAssertLessThan(toast.frame.midY, app.frame.height * 0.48)
        capture("upper-feedback-login")
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["密码登录"].isHittable)
    }

    func testStorageToastDisappearsButRetryRemainsInDataSettings() {
        app.terminate()
        app.launchArguments = ["--feedback-fixture", "--feedback-storage", "--dark"]; app.launch()
        let toast = app.otherElements["app-feedback-toast"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 6))
        capture("upper-feedback-storage")
        XCTAssertTrue(toast.waitForNonExistence(timeout: 5))
        let editor = app.textViews["消息"].firstMatch
        editor.tap(); editor.typeText("保留草稿")
        XCTAssertFalse(app.buttons["发送消息"].isEnabled)
        app.buttons["打开聊天历史"].tap()
        app.buttons["更多选项"].tap()
        app.buttons["设置"].tap()
        app.buttons["数据管理"].tap()
        let retry = app.buttons["重试保存"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 3))
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 3))
    }

    func testDeepThinkingMenuCanSelectAnEffort() {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        let effort = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "思考强度，")).firstMatch
        XCTAssertTrue(effort.waitForExistence(timeout: 3))
        effort.tap()
        app.buttons["低"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["思考强度，低"].waitForExistence(timeout: 3))
        let modeRow = app.otherElements["model-picker-thinking-mode"].firstMatch
        let effortRow = app.otherElements["model-picker-thinking-strength"].firstMatch
        XCTAssertEqual(modeRow.frame.height, effortRow.frame.height, accuracy: 1)
        XCTAssertEqual(modeRow.frame.minX, effortRow.frame.minX, accuracy: 1)
        capture("thinking-liquid-glass")
    }

    func testManualScrollPausesFollowingDuringStreamingUntilExplicitJump() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--stream-scroll-fixture", "--dark"]
        app.launch()
        let input = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap(); input.typeText("持续生成滚动测试")
        app.buttons["发送消息"].tap()
        let stop = app.buttons["停止生成"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        // Dismiss the keyboard from the toolbar gutter before exercising the chat scroll view.
        let newChat = app.buttons["chat-new-conversation"].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.buttons["chat-auto-readout"].frame.minX - 16, dy: newChat.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        let scroll = app.scrollViews["chat-message-scroll"].firstMatch
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)), withVelocity: 240, thenHoldForDuration: 0.5)
        let jump = app.buttons["回到最新消息"]
        XCTAssertTrue(jump.waitForExistence(timeout: 3))
        XCTAssertTrue(stop.exists, "The regression must run while output is still streaming")
        let composerTop = input.frame.minY
        let candidates = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "流式段落 ")).allElementsBoundByIndex
        let anchor = candidates.first { $0.frame.minY > newChat.maxY + 36 && $0.frame.maxY < composerTop - 12 }
        XCTAssertNotNil(anchor)
        guard let anchor else { return }
        let stableAnchor = app.staticTexts[anchor.label].firstMatch
        let initialY = stableAnchor.frame.minY
        let beforeCount = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "流式段落 ")).count
        // Several real transport chunks arrive while the user reads this same paragraph.
        RunLoop.current.run(until: Date().addingTimeInterval(1.8))
        XCTAssertTrue(stop.exists)
        XCTAssertEqual(stableAnchor.frame.minY, initialY, accuracy: 3)
        XCTAssertGreaterThan(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "流式段落 ")).count, beforeCount)
        XCTAssertTrue(jump.isHittable)
        capture("streaming-reading-position-paused")
        scroll.swipeDown(velocity: .fast)
        XCTAssertTrue(jump.isHittable)
        jump.tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 4))
        XCTAssertTrue(stop.exists)
        capture("streaming-explicit-jump-resumes-following")

        // A short drag inside the old 72pt near-bottom threshold must also pause following.
        let middle = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 42)), withVelocity: 80, thenHoldForDuration: 0.5)
        let nearBottomCandidates = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "流式段落 ")).allElementsBoundByIndex
        let nearAnchor = nearBottomCandidates.last { $0.frame.minY > newChat.maxY + 36 && $0.frame.maxY < input.frame.minY - 12 }
        XCTAssertNotNil(nearAnchor)
        guard let nearAnchor else { return }
        let stableNearAnchor = app.staticTexts[nearAnchor.label].firstMatch
        let nearY = stableNearAnchor.frame.minY
        capture("small-drag-before-stream-update")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(stop.exists)
        capture("small-drag-after-stream-update")
        XCTAssertEqual(stableNearAnchor.frame.minY, nearY, accuracy: 3)
        XCTAssertTrue(jump.isHittable)
        capture("small-drag-keeps-following-paused")
    }

    func testFloatingGlassInLightExpandedHistoryKeepsEditorInteractive() {
        app.terminate()
        app.launchArguments = ["--reasoning-scroll-fixture"]
        app.launch()
        let reasoning = app.buttons["reasoning-disclosure"].firstMatch
        XCTAssertTrue(waitForHittable(reasoning))
        app.buttons["chat-history-toggle"].tap()
        let scroll = app.scrollViews["chat-message-scroll"].firstMatch
        scroll.swipeDown(velocity: .slow)
        XCTAssertTrue(app.buttons["回到最新消息"].waitForExistence(timeout: 3))
        capture("light-expanded-floating-glass-and-top-blur")
        let input = app.textViews["chat-message-field"].firstMatch
        input.tap(); input.typeText("玻璃输入框测试")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        let newChat = app.buttons["chat-new-conversation"].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.buttons["chat-auto-readout"].frame.minX - 16, dy: newChat.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(input.value as? String, "玻璃输入框测试")
        capture("floating-glass-draft-preserved")
    }

    func testReasoningExpansionKeepsReadingPositionAndJumpWorksAfterFastScroll() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--reasoning-scroll-fixture", "--dark"]; app.launch()
        let reasoning = app.buttons["reasoning-disclosure"].firstMatch
        XCTAssertTrue(reasoning.waitForExistence(timeout: 10))
        let visible = waitForHittable(reasoning)
        if !visible { capture("reasoning-initial-position-failure"); add(XCTAttachment(string: app.debugDescription)) }
        XCTAssertTrue(visible)
        let initialY = reasoning.frame.minY
        reasoning.tap()
        XCTAssertTrue(reasoning.isHittable)
        XCTAssertEqual(reasoning.frame.minY, initialY, accuracy: 8)
        let jump = app.buttons["回到最新消息"]
        XCTAssertTrue(jump.waitForExistence(timeout: 3))
        capture("reasoning-expanded-without-bottom-jump")
        let messages = app.scrollViews["chat-message-scroll"].firstMatch
        messages.swipeDown(velocity: .fast)
        XCTAssertTrue(jump.isHittable)
        jump.tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["最后一条已完成回答。"].isHittable)
        capture("glass-jump-returned-to-bottom")
    }

    func testModelBrandSelectorInLightAndDarkAppearance() {
        for dark in [false, true] {
            app.terminate()
            app.launchArguments = dark ? ["--brand-models", "--dark"] : ["--brand-models"]
            app.launch()
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 10))
            picker.tap()
            XCTAssertTrue(app.navigationBars["全部模型"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Qwen 3 VL")).firstMatch.exists)
            capture(dark ? "model-brands-dark" : "model-brands-light")
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
            app.buttons["panel-close"].tap()
            XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "思考强度，")).firstMatch.exists)
            capture(dark ? "model-brand-composer-dark" : "model-brand-composer-light")
        }
    }

    func testComposerControlsFitWithAppleAndMedia() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--apple-supported"]
        app.launch()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        let search = app.buttons["联网搜索"]
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        XCTAssertLessThan(app.frame.width, app.frame.height)
        let voice = app.buttons["语音输入"]
        let upload = app.buttons["添加附件"]
        let controls = [picker, search, upload, voice, app.buttons["Apple 智能操作"], app.buttons["新对话"], app.buttons["打开聊天历史"]]
        for control in controls {
            XCTAssertTrue(control.exists)
            // Accessibility frames can represent 44pt as 43.99999999999997.
            XCTAssertGreaterThanOrEqual(control.frame.width, 44 - 0.01)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44 - 0.01)
            XCTAssertGreaterThanOrEqual(control.frame.minX, app.frame.minX - 0.01)
            XCTAssertLessThanOrEqual(control.frame.maxX, app.frame.maxX + 0.01)
        }
        XCTAssertFalse(app.buttons["设置"].exists)
        XCTAssertEqual(app.buttons["新对话"].frame.midY, app.buttons["打开聊天历史"].frame.midY, accuracy: 1)
        XCTAssertFalse(app.buttons["发送消息"].exists)
        XCTAssertEqual(picker.frame.midY, search.frame.midY, accuracy: 1)
        XCTAssertEqual(picker.frame.height, search.frame.height, accuracy: 1)
        XCTAssertLessThanOrEqual(picker.frame.maxX, search.frame.minX + 1)
        XCTAssertLessThanOrEqual(upload.frame.maxX, voice.frame.minX + 1)
        XCTAssertEqual(app.buttons["新对话"].frame.size.width, app.buttons["打开聊天历史"].frame.size.width, accuracy: 1)
        XCTAssertEqual(app.buttons["新对话"].frame.size.height, app.buttons["打开聊天历史"].frame.size.height, accuracy: 1)
        let voiceRight = voice.frame.maxX
        capture("composer-empty-voice-slot")
        let input = app.textViews["消息"].firstMatch
        input.tap(); input.typeText("draft")
        XCTAssertTrue(app.buttons["发送消息"].waitForExistence(timeout: 3))
        XCTAssertFalse(voice.exists)
        XCTAssertEqual(app.buttons["发送消息"].frame.maxX, voiceRight, accuracy: 1)
        XCTAssertLessThanOrEqual(upload.frame.maxX, app.buttons["发送消息"].frame.minX + 1)
        capture("composer-draft-send-slot")
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        XCTAssertTrue(voice.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["发送消息"].exists)
    }

    func testFirstVoicePressAfterClosingKeyboardStillSends() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--voice-fixture"]; app.launch()
        let editor = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10)); editor.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.buttons["语音输入"].tap()
        let hold = app.buttons["hold-to-speak-input"]
        XCTAssertTrue(hold.waitForExistence(timeout: 3))
        hold.press(forDuration: 0.3)
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture("first-voice-press-after-keyboard")
    }

    func testVoiceHoldReleaseSendsAndSwipeUpCancels() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--voice-fixture", "--dark"]; app.launch()
        XCTAssertTrue(app.buttons["语音输入"].waitForExistence(timeout: 10))
        app.buttons["语音输入"].tap()
        let hold = app.buttons["按住说话"]
        XCTAssertTrue(hold.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["切换键盘输入"].exists)
        capture("voice-hold-mode")
        hold.press(forDuration: 2)
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].exists)
        capture("voice-release-sent")
        app.buttons["新对话"].tap()
        app.buttons["语音输入"].tap()
        XCTAssertTrue(hold.waitForExistence(timeout: 3))
        let origin = hold.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let above = origin.withOffset(CGVector(dx: 0, dy: -150))
        origin.press(forDuration: 1, thenDragTo: above, withVelocity: 300, thenHoldForDuration: 0.5)
        XCTAssertTrue(hold.exists)
        XCTAssertFalse(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.staticTexts["附件测试回答"].exists)
        capture("voice-swipe-cancelled")
    }

    func testWholeComposerEdgesAndToolbarWhitespaceHoldToSpeak() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--voice-fixture"]; app.launch()
        let editor = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let surface = app.otherElements["chat-composer-surface"].firstMatch
        XCTAssertTrue(surface.exists)
        if app.frame.width < 600 { XCTAssertGreaterThanOrEqual(surface.frame.width, app.frame.width - 16) }
        // The padded outer edge lies outside the native text editor.
        let edge = surface.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.35)).withOffset(CGVector(dx: 5, dy: 0))
        edge.press(forDuration: 0.14)
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 5))
        app.buttons["新对话"].tap()
        let search = app.buttons["联网搜索"].firstMatch
        XCTAssertTrue(search.exists)
        let toolbarGap = search.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 12, dy: 0))
        toolbarGap.press(forDuration: 0.14)
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 5))
        app.buttons["新对话"].tap()
        let cancelOrigin = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.25))
        cancelOrigin.press(forDuration: 1, thenDragTo: cancelOrigin.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: 300, thenHoldForDuration: 0.4)
        XCTAssertFalse(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 2))
        // A blank area in the transcript does not belong to the input gesture.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: 1)
        XCTAssertFalse(app.staticTexts["你：语音手势测试"].exists)
        search.tap()
        let selector = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch
        selector.tap()
        XCTAssertTrue(app.navigationBars["全部模型"].waitForExistence(timeout: 3))
        app.buttons["panel-close"].tap()
        capture("wide-composer-full-surface-voice")
    }

    func testEditorLongPressRecordsAndUpwardReleaseCancelsWithoutErasingDraft() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--voice-fixture", "--voice-hold-metrics"]; app.launch()
        let editor = app.textViews["消息"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        // Trigger while the finger is still down, instead of recognizing on release.
        editor.press(forDuration: 0.14)
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        app.buttons["新对话"].tap()
        editor.tap(); editor.typeText("保留草稿")
        let origin = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        origin.press(forDuration: 1, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: 300, thenHoldForDuration: 0.5)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(editor.value as? String, "保留草稿")
        XCTAssertFalse(app.staticTexts["你：语音手势测试"].exists)
        editor.tap(); editor.typeText("继续编辑")
        XCTAssertTrue((editor.value as? String)?.contains("保留草稿") == true)
        XCTAssertTrue((editor.value as? String)?.contains("继续编辑") == true)
        capture("editor-hold-cancel-preserves-draft")
    }

    func testAutomaticReadoutSharesHeaderAndOnlyReadsNewReplies() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--dark"]; app.launch()
        let automatic = app.buttons["chat-auto-readout"]
        let newChat = app.buttons["chat-new-conversation"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 10))
        XCTAssertEqual(automatic.value as? String, "已关闭")
        XCTAssertEqual(automatic.frame.midY, newChat.frame.midY, accuracy: 1)
        XCTAssertEqual(automatic.frame.width, newChat.frame.width, accuracy: 1)
        XCTAssertEqual(automatic.frame.maxX, newChat.frame.minX, accuracy: 1)
        let group = app.otherElements["chat-header-actions"].firstMatch
        XCTAssertTrue(group.exists)
        XCTAssertTrue(group.buttons["chat-auto-readout"].exists)
        XCTAssertTrue(group.buttons["chat-new-conversation"].exists)
        app.buttons["chat-history-toggle"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "布局测试对话 1")).firstMatch.tap()
        XCTAssertTrue(app.buttons["朗读回答"].firstMatch.waitForExistence(timeout: 3))
        automatic.tap()
        XCTAssertEqual(automatic.value as? String, "已开启")
        XCTAssertFalse(app.buttons["停止朗读"].waitForExistence(timeout: 1), "Enabling auto-read must not replay historical messages")
        let input = app.textViews["chat-message-field"].firstMatch
        input.tap(); input.typeText("自动朗读测试")
        app.keyboards.buttons["发送"].tap()
        let playing = app.buttons["停止朗读"].firstMatch
        XCTAssertTrue(playing.waitForExistence(timeout: 4))
        let readingFrame = playing.frame
        let copy = app.buttons.matching(identifier: "复制回答").allElementsBoundByIndex.first { abs($0.frame.midY - readingFrame.midY) < 1 }
        XCTAssertNotNil(copy)
        if let copy {
            let helpful = app.buttons.matching(identifier: "有帮助").allElementsBoundByIndex.first { abs($0.frame.midY - readingFrame.midY) < 1 }
            let unhelpful = app.buttons.matching(identifier: "没帮助").allElementsBoundByIndex.first { abs($0.frame.midY - readingFrame.midY) < 1 }
            XCTAssertNotNil(helpful); XCTAssertNotNil(unhelpful)
            if let helpful, let unhelpful {
                XCTAssertEqual(copy.frame.maxX, helpful.frame.minX, accuracy: 1)
                XCTAssertEqual(helpful.frame.maxX, unhelpful.frame.minX, accuracy: 1)
                XCTAssertEqual(unhelpful.frame.maxX, readingFrame.minX, accuracy: 1)
            }
        }
        capture("automatic-readout-shared-header-and-compact-actions")
        automatic.tap()
        XCTAssertEqual(automatic.value as? String, "已关闭")
        XCTAssertTrue(playing.waitForNonExistence(timeout: 2))
        newChat.tap()
        input.typeText("关闭后保持安静")
        app.keyboards.buttons["发送"].tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["停止朗读"].waitForExistence(timeout: 1))
    }

    func testTransientSavedLoginRecoversWithoutManualSignIn() {
        app.terminate(); app.launchArguments = ["--transient-session-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["chat-history-toggle"].waitForExistence(timeout: 20))
        XCTAssertTrue(waitForHittable(app.buttons["chat-history-toggle"]))
        XCTAssertTrue(app.buttons["密码登录"].waitForNonExistence(timeout: 4))
        capture("saved-session-automatically-recovered")
    }

    func testModelChoiceKeepsPickerOpenAndCustomModelCanSearch() {
        app.buttons["chat-model-picker"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["全部模型"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.switches["思考模式"].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "同名模型")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["全部模型"].exists)
        capture("model-picker-stays-open-after-selection")
        app.buttons["panel-close"].tap()
        let search = app.buttons["联网搜索"]
        XCTAssertTrue(search.exists)
        search.tap()
        XCTAssertEqual(search.value as? String, "已开启")
        let input = app.textViews["chat-message-field"].firstMatch
        input.tap(); input.typeText("查询模型资讯")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.buttons["参考来源"].waitForExistence(timeout: 5))
        app.buttons["参考来源"].tap()
        XCTAssertTrue(app.links["联网测试来源"].waitForExistence(timeout: 3))
        capture("custom-model-uses-deepseek-search")
    }

    func testAttachmentVoiceButtonSendsAttachmentAndSwipeCancelPreservesIt() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--media-draft", "--voice-fixture", "--dark"]; app.launch()
        let hold = app.buttons["attachment-voice-hold"]
        XCTAssertTrue(hold.waitForExistence(timeout: 12))
        XCTAssertLessThanOrEqual(app.buttons["添加附件"].frame.maxX, hold.frame.minX + 1)
        XCTAssertLessThanOrEqual(hold.frame.maxX, app.buttons["发送消息"].frame.minX + 1)
        let origin = hold.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        print("VOICE_CANCEL_VISUAL_BEGIN")
        origin.press(forDuration: 1, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: 300, thenHoldForDuration: 3)
        XCTAssertTrue(app.buttons["移除附件 fixture-image.jpg"].exists)
        XCTAssertFalse(app.staticTexts["你：语音手势测试"].exists)
        capture("attachment-voice-cancel-preserves-upload")
        hold.press(forDuration: 2)
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["移除附件 fixture-image.jpg"].exists)
        capture("attachment-and-voice-sent-together")
    }

    func testReplyFeedbackAndRetainedAnswerVersionSwitcher() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--reply-versions-fixture", "--deepseek-chat-fixture", "--dark"]
        app.launch()
        let input = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap(); input.typeText("给一个说明")
        app.keyboards.buttons["发送"].tap()
        XCTAssertTrue(app.staticTexts["第1版回答"].waitForExistence(timeout: 5))
        let group = app.otherElements["chat-header-actions"].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: group.minX - 16, dy: group.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["分享回答"].exists)
        app.buttons["没帮助"].tap()
        XCTAssertTrue(app.navigationBars["反馈"].waitForExistence(timeout: 3))
        app.buttons["虚假信息"].tap()
        let comment = app.textViews["reply-feedback-comment"]
        comment.tap(); comment.typeText("需要更准确的说明")
        app.staticTexts["反馈将连同当前问题与回答文本发送给团队。"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        capture("reply-feedback-dialog")
        app.buttons["reply-feedback-submit"].tap()
        XCTAssertTrue(app.navigationBars["反馈"].waitForNonExistence(timeout: 5))
        app.buttons["重新生成"].tap()
        XCTAssertTrue(app.staticTexts["第2版回答"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["reply-version-position"].label, "2 / 2")
        capture("reply-second-version")
        app.buttons["上一个回答"].tap()
        XCTAssertTrue(app.staticTexts["第1版回答"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["reply-version-position"].label, "1 / 2")
        capture("reply-first-version-retained")
        app.buttons["下一个回答"].tap()
        XCTAssertTrue(app.staticTexts["第2版回答"].waitForExistence(timeout: 3))
    }

    func testCompactReplyControlsAndLongChatSidebarStayResponsive() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--reasoning-scroll-fixture", "--very-long-chat-fixture", "--compact-reply-fixture", "--sidebar-frame-metrics", "--dark"]
        app.launch()
        let reasoning = app.buttons["reasoning-disclosure"].firstMatch
        XCTAssertTrue(waitForHittable(reasoning))
        reasoning.tap()
        let searchPages = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "搜索到")).firstMatch
        XCTAssertTrue(searchPages.exists)
        XCTAssertGreaterThanOrEqual(searchPages.frame.minY, reasoning.frame.maxY - 1)
        XCTAssertLessThan(reasoning.frame.width, 260)
        XCTAssertTrue(app.staticTexts["chat-ai-disclaimer"].exists)
        capture("compact-search-thinking-controls")
        let started = Date()
        app.buttons["chat-history-toggle"].tap()
        let historySearch = app.textFields["history-search-field"]
        XCTAssertTrue(waitForHittable(historySearch))
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 3.0)
        print("LONG_CHAT_SIDEBAR_OPEN_SECONDS", elapsed)
        XCTAssertEqual(historySearch.frame.midY, app.buttons["chat-history-toggle"].frame.midY, accuracy: 1)
        capture("tora-sidebar-long-chat-layout")
        app.buttons["chat-history-toggle"].tap()
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 3))
    }

    func testDoubaoOfficialSelectionThinkingAndSend() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--dark"]; app.launch()
        let selector = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch
        XCTAssertTrue(selector.waitForExistence(timeout: 10)); selector.tap()
        let doubao = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Doubao Seed 2.1 Lite")).firstMatch
        XCTAssertTrue(doubao.waitForExistence(timeout: 3)); doubao.tap()
        XCTAssertTrue(app.navigationBars["全部模型"].exists)
        let toggle = app.switches["思考模式"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 3)); toggle.tap()
        XCTAssertFalse(app.descendants(matching: .any)["model-picker-thinking-strength"].exists)
        capture("doubao-official-thinking-off")
        app.buttons["panel-close"].tap()
        let input = app.textViews["chat-message-field"].firstMatch
        input.tap(); input.typeText("豆包连接测试")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Doubao Seed 2.1 Lite")).firstMatch.exists)
        capture("doubao-official-response")
    }

    func testSidebarWidthReflowKeepsVisibleParagraph() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--reasoning-scroll-fixture", "--very-long-chat-fixture", "--dark"]; app.launch()
        let reasoning = app.buttons["reasoning-disclosure"].firstMatch
        XCTAssertTrue(waitForHittable(reasoning))
        let scroll = app.scrollViews["chat-message-scroll"].firstMatch
        scroll.swipeDown()
        // Use the paragraph at the top of the viewport; lower paragraphs move naturally when lines wrap.
        let top = app.buttons["chat-history-toggle"].frame.maxY + 8
        var firstVisible: XCUIElement?
        for n in 300...350 {
            let p = app.staticTexts["较早的回复 \(n)：这是一段用于检查滚动与阅读位置的对话内容。"].firstMatch
            let frame = p.frame
            if frame.minY >= top && frame.minY < top + 100 && p.isHittable { firstVisible = p; break }
        }
        guard let paragraph = firstVisible else { XCTFail("No readable paragraph"); return }
        capture("sidebar-reflow-before")
        let initialY = paragraph.frame.minY
        for _ in 0..<2 {
            app.buttons["chat-history-toggle"].tap()
            XCTAssertTrue(waitForHittable(app.textFields["history-search-field"]))
            XCTAssertTrue(paragraph.isHittable)
            XCTAssertEqual(paragraph.frame.minY, initialY, accuracy: 30)
            capture("sidebar-reflow-open")
            app.buttons["chat-history-toggle"].tap()
            XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 3))
            XCTAssertTrue(paragraph.isHittable)
            XCTAssertEqual(paragraph.frame.minY, initialY, accuracy: 30)
        }
        XCTAssertTrue(app.buttons["回到最新消息"].exists)
        let surface = app.otherElements["chat-composer-surface"]
        XCTAssertEqual(app.buttons["回到最新消息"].frame.maxX, surface.frame.maxX, accuracy: 2)
        capture("sidebar-reflow-keeps-reading-paragraph")
    }

    func testStreamedReadoutStartsAndReusesTheCompletedAudioCache() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--tts-cache-fixture", "--dark"]; app.launch()
        app.buttons["chat-history-toggle"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "布局测试对话 1")).firstMatch.tap()
        let read = app.buttons["朗读回答"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 3)); read.tap()
        let playing = app.buttons["reply-audio-playing"].firstMatch
        XCTAssertTrue(playing.waitForExistence(timeout: 5))
        XCTAssertTrue(playing.waitForNonExistence(timeout: 8))
        read.tap()
        // The fixture rejects every second TTS request. Successful replay must use cached audio.
        XCTAssertTrue(playing.waitForExistence(timeout: 3))
        capture("streamed-speech-cached-replay")
        playing.tap()
        XCTAssertTrue(playing.waitForNonExistence(timeout: 3))
    }

    func testGenerationUsesThreeDotsInsteadOfVisibleStatusText() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--stream-scroll-fixture"]; app.launch()
        let input = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap(); input.typeText("持续生成测试")
        app.buttons["发送消息"].tap()
        let dots = app.descendants(matching: .any)["reply-generation-dots"].firstMatch
        XCTAssertTrue(dots.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["生成中…"].exists)
        capture("streaming-three-dot-indicator")
        app.buttons["停止生成"].tap()
    }

    func testDisclaimerStaysAtPageBottomWhenComposerGrows() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history"]; app.launch()
        let footer = app.staticTexts["chat-ai-disclaimer"]
        XCTAssertTrue(footer.waitForExistence(timeout: 10))
        let initial = footer.frame.midY
        let composer = app.otherElements["chat-input-composer"].firstMatch
        XCTAssertTrue(composer.exists)
        XCTAssertFalse(composer.staticTexts["chat-ai-disclaimer"].exists)
        let input = app.textViews["chat-message-field"].firstMatch
        input.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        input.typeText("a")
        XCTAssertTrue(footer.waitForNonExistence(timeout: 3))
        let oldHeight = input.frame.height
        input.typeText(String(repeating: "输入框增高时底部小字应保持固定位置。", count: 12))
        XCTAssertGreaterThan(input.frame.height, oldHeight + 20)
        XCTAssertFalse(footer.exists)
        let actions = app.otherElements["chat-header-actions"].frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: actions.minX - 16, dy: actions.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(footer.waitForExistence(timeout: 3))
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in abs(footer.frame.midY - initial) <= 1 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 3), .completed)
        capture("page-footer-independent-from-growing-composer")
    }

    func testDocumentIsParsedOnceAndReferencedInFollowupMessages() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--document-draft"]; app.launch()
        let send = app.buttons["发送消息"]
        XCTAssertTrue(send.waitForExistence(timeout: 10)); send.tap()
        let replies = app.staticTexts.matching(NSPredicate(format: "label == %@", "附件测试回答"))
        XCTAssertTrue(replies.firstMatch.waitForExistence(timeout: 5))
        let input = app.textViews["chat-message-field"].firstMatch
        input.tap(); input.typeText("再总结一遍")
        send.tap()
        let twoReplies = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in replies.count == 2 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [twoReplies], timeout: 5), .completed)
        capture("deepseek-document-parsed-and-reused")
    }

    func testAppleSignInAndAccountLinkEntriesExist() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login"]; app.launch()
        XCTAssertTrue(app.buttons["apple-sign-in"].waitForExistence(timeout: 10))
        capture("native-apple-sign-in-entry")
        app.terminate(); app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap(); app.buttons["更多选项"].tap(); app.buttons["设置"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "账号管理")).firstMatch.tap()
        XCTAssertTrue(app.buttons["apple-link-account"].waitForExistence(timeout: 3))
        capture("native-apple-account-link-entry")
    }

    func testOwnMessageContextMenuOffersEditCopyAndTextSelectionWithoutSharing() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap(); app.buttons["布局测试对话 1"].tap()
        let message = app.staticTexts["你：如何让展开态聊天更舒适？"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 3)); message.press(forDuration: 1)
        XCTAssertTrue(messageMenuItem("修改").waitForExistence(timeout: 3))
        XCTAssertTrue(messageMenuItem("复制").exists); XCTAssertTrue(messageMenuItem("选择文本").exists)
        XCTAssertFalse(app.buttons["分享"].exists)
        capture("own-message-three-action-menu")
        messageMenuItem("选择文本").tap()
        let selectable = app.textViews["user-message-selectable-text"]
        XCTAssertTrue(selectable.waitForExistence(timeout: 3))
        XCTAssertEqual(selectable.value as? String, "如何让展开态聊天更舒适？")
        XCTAssertFalse(app.buttons["分享"].exists)
        capture("own-message-text-selection")
    }

    func testOwnMessageEditRegeneratesAndKeepsOriginalConversation() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap(); app.buttons["布局测试对话 1"].tap()
        let message = app.staticTexts["你：如何让展开态聊天更舒适？"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 3)); message.press(forDuration: 1)
        messageMenuItem("修改").tap()
        let editor = app.textViews["chat-message-field"]
        XCTAssertTrue(editor.waitForExistence(timeout: 3))
        XCTAssertTrue(app.otherElements["user-message-edit-header"].exists)
        XCTAssertFalse(app.navigationBars["修改消息"].exists)
        capture("inline-edit-in-original-composer")
        editor.tap(); editor.typeText("请给出更详细的建议。")
        app.buttons["user-message-edit-send"].tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "请给出更详细的建议。")).firstMatch.exists)
        if app.buttons["打开聊天历史"].exists { app.buttons["打开聊天历史"].tap() }
        XCTAssertTrue(app.buttons["布局测试对话 1"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "布局测试对话 1").count, 2)
        XCTAssertFalse(app.buttons["布局测试对话 1（修改后）"].exists)
        capture("own-message-edited-branch-keeps-original")
    }

    func testInlineEditingCancelRestoresUnsentDraft() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap(); app.buttons["布局测试对话 1"].tap()
        let editor = app.textViews["chat-message-field"]
        editor.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        editor.typeText("保留的未发送草稿")
        app.scrollViews["chat-message-scroll"].swipeDown()
        let message = app.staticTexts["你：如何让展开态聊天更舒适？"].firstMatch
        message.press(forDuration: 1); messageMenuItem("修改").tap()
        XCTAssertEqual(editor.value as? String, "如何让展开态聊天更舒适？")
        app.buttons["取消修改"].tap()
        XCTAssertEqual(editor.value as? String, "保留的未发送草稿")
        XCTAssertFalse(app.otherElements["user-message-edit-header"].exists)
        capture("inline-edit-cancel-keeps-unsent-draft")
    }

    func testSendingMovesTheMessageAboveTheReplyAndDismissesKeyboard() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history"]; app.launch()
        let editor = app.textViews["chat-message-field"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        editor.tap(); if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        editor.typeText("你好，开始一段新对话")
        app.buttons["发送消息"].tap()
        let question = app.staticTexts["你：你好，开始一段新对话"]
        let answer = app.staticTexts["附件测试回答"]
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(question.isHittable)
        XCTAssertLessThan(question.frame.maxY, answer.frame.minY)
        XCTAssertLessThan(question.frame.minY - app.buttons["chat-history-toggle"].frame.maxY, 65)
        XCTAssertFalse(app.buttons["回到最新消息"].exists)
        capture("send-flight-settled-with-keyboard-dismissed")
    }

    func testSendingFromEarlierHistoryMovesSmoothlyToTheNewMessage() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--reasoning-scroll-fixture"]; app.launch()
        let scroll = app.scrollViews["chat-message-scroll"]
        XCTAssertTrue(app.staticTexts["最后一条已完成回答。"].waitForExistence(timeout: 5))
        scroll.swipeDown(); scroll.swipeDown()
        XCTAssertTrue(app.buttons["回到最新消息"].waitForExistence(timeout: 3))
        let editor = app.textViews["chat-message-field"]
        editor.tap(); editor.typeText("从正在阅读的位置继续聊")
        capture("before-sending-from-earlier-history")
        app.buttons["发送消息"].tap()
        let question = app.staticTexts["你：从正在阅读的位置继续聊"]
        XCTAssertTrue(question.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertTrue(question.isHittable)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["回到最新消息"].exists)
        capture("after-smooth-positioning-to-sent-message")
    }

    func testQuotaIsVisibleOnlyInSettingsAndRowsHaveMatchingHeights() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--dark"]; app.launch()
        app.segmentedControls["chat-input-mode"].buttons["生图"].tap()
        XCTAssertTrue(app.buttons["chat-model-picker"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.descendants(matching: .any)["image-generation-quota"].firstMatch.exists)
        capture("polished-image-composer-without-quota")
        app.buttons["打开聊天历史"].tap(); app.buttons["更多选项"].tap(); app.buttons["设置"].tap()
        let quota = app.descendants(matching: .any)["image-generation-quota"].firstMatch
        XCTAssertTrue(quota.waitForExistence(timeout: 5))
        XCTAssertTrue(quota.label.contains("可用生图额度"))
        XCTAssertEqual(app.otherElements["settings-picker-row-外观"].frame.height,
                       app.otherElements["settings-picker-row-朗读音色"].frame.height, accuracy: 1)
        capture("polished-settings-with-image-quota")
    }

    func testWelcomeModeSwitchPreservesDraftAndCurrentConversation() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history"]; app.launch()
        let mode = app.segmentedControls["chat-input-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 4))
        let editor = app.textViews["chat-message-field"]
        editor.tap(); if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        editor.typeText("保留当前草稿")
        mode.buttons["生图"].tap()
        XCTAssertTrue(app.buttons["chat-model-picker"].waitForExistence(timeout: 3))
        XCTAssertEqual(editor.value as? String, "保留当前草稿")
        mode.buttons["对话"].tap()
        XCTAssertTrue(app.buttons["chat-model-picker"].exists)
        XCTAssertEqual(editor.value as? String, "保留当前草稿")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 8))
        XCTAssertFalse(mode.exists)
        XCTAssertTrue(app.staticTexts["附件测试回答"].exists)
        capture("welcome-mode-switch-preserves-conversation")
    }

    func testNormalConversationCreatesImagesAndContinuesChatting() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history"]; app.launch()
        let mode = app.segmentedControls["chat-input-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5)); XCTAssertTrue(mode.buttons["对话"].isSelected)
        let selectedChatModel = app.buttons["chat-model-picker"].label
        let editor = app.textViews["chat-message-field"]
        editor.tap(); editor.typeText("你好，聊聊咖啡"); app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertFalse(mode.exists)
        editor.tap(); editor.typeText("做一张春日咖啡店海报"); app.buttons["发送消息"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "生成的图片").firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["chat-model-picker"].label, selectedChatModel)
        capture("normal-chat-generates-image-with-chat-model-selected")
        editor.tap(); editor.typeText("谢谢，继续聊咖啡豆"); app.buttons["发送消息"].tap()
        let replies = app.staticTexts.matching(identifier: "附件测试回答")
        expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: replies)
        waitForExpectations(timeout: 6)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "生成的图片").count, 1)
        editor.tap(); editor.typeText("把刚才那张海报改成黑白"); app.buttons["发送消息"].tap()
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: app.descendants(matching: .any).matching(identifier: "生成的图片"))
        waitForExpectations(timeout: 8)
        XCTAssertEqual(app.buttons["chat-model-picker"].label, selectedChatModel)
        XCTAssertFalse(mode.exists)
        capture("normal-chat-edits-earlier-image-after-text-turn")
    }

    func testImageModeStoresHistoryAndConversationModeCanAlsoGenerate() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history"]; app.launch()
        let mode = app.segmentedControls["chat-input-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 4)); mode.buttons["生图"].tap()
        XCTAssertTrue(app.buttons["chat-model-picker"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.descendants(matching: .any)["image-generation-quota"].firstMatch.exists)
        app.buttons["chat-model-picker"].tap()
        for name in ["Doubao-Seedream-5.0-flash", "Doubao-Seedream-5.5", "Doubao-Seedream-5.0-pro"] { XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch.exists) }
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Doubao-Seedream-5.0-flash")).firstMatch.tap()
        XCTAssertTrue(app.buttons["panel-close"].exists); app.buttons["panel-close"].tap()
        capture("image-mode-welcome-and-models")
        let editor = app.textViews["chat-message-field"]
        editor.tap(); if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        editor.typeText("森林中的小屋"); app.buttons["发送消息"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "生成的图片").firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(mode.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "生成的图片").firstMatch.exists)
        XCTAssertTrue(app.staticTexts["附件测试回答"].exists)
        editor.tap(); if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        editor.typeText("画一只可爱的橘猫"); app.buttons["发送消息"].tap()
        let twoImages = NSPredicate(format: "count == 2")
        expectation(for: twoImages, evaluatedWith: app.descendants(matching: .any).matching(identifier: "生成的图片"))
        waitForExpectations(timeout: 8)
        XCTAssertTrue(app.buttons["chat-model-picker"].exists)
        capture("conversation-mode-also-generates-images")
        app.buttons["打开聊天历史"].tap()
        XCTAssertFalse(app.buttons["AI 创作"].exists)
        app.buttons["更多选项"].tap(); XCTAssertFalse(app.buttons["AI浏览器"].exists)
        app.tap()
        let row = app.buttons["森林中的小屋"]
        XCTAssertTrue(row.waitForExistence(timeout: 3)); row.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "生成的图片").firstMatch.waitForExistence(timeout: 5))
        capture("mixed-image-history-restored")
    }

    func testImageNarrationPrecedesTheRenderingAnimation() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--image-stages-fixture"]; app.launch()
        let mode = app.segmentedControls["chat-input-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5)); mode.buttons["生图"].tap()
        let editor = app.textViews["chat-message-field"]
        editor.tap(); editor.typeText("画一片森林")
        app.buttons["发送消息"].tap()
        let waiting = app.descendants(matching: .any)["image-generation-waiting"].firstMatch
        XCTAssertTrue(app.staticTexts["我会先描绘构图，"].waitForExistence(timeout: 5))
        XCTAssertFalse(waiting.exists)
        capture("image-narration-without-rendering-animation")
        XCTAssertTrue(app.staticTexts["我会先描绘构图，再为你生成图片。"].waitForExistence(timeout: 6))
        XCTAssertTrue(waiting.waitForExistence(timeout: 3))
        capture("image-rendering-after-narration")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "生成的图片").firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(waiting.exists)
        capture("image-ready-after-staged-reply")
    }

    func testImageViewerZoomGalleryAndSystemShare() {
        openImageViewerFixture()
        XCTAssertFalse(app.buttons["image-viewer-edit"].exists)
        XCTAssertTrue(app.buttons["image-viewer-save"].isHittable)
        XCTAssertEqual(app.staticTexts["image-viewer-counter"].label, "2 / 2")
        capture("image-viewer-full-screen")
        let picture = app.images.matching(identifier: "image-viewer-image").allElementsBoundByIndex.first { $0.isHittable }!
        picture.doubleTap()
        XCTAssertTrue(waitForValue(picture, "250%"))
        capture("image-viewer-zoomed")
        picture.doubleTap(); XCTAssertTrue(waitForValue(picture, "100%"))
        picture.swipeRight()
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 3))
        app.buttons["image-viewer-more"].tap()
        XCTAssertTrue(app.buttons["存储到文件"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["复制图片"].exists)
        XCTAssertFalse(app.buttons["调整大小"].exists)
        XCTAssertFalse(app.buttons["标注"].exists)
        XCTAssertFalse(app.buttons["移除"].exists)
        app.buttons["复制图片"].tap()
        app.buttons["image-viewer-share"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Tora-image")).firstMatch.waitForExistence(timeout: 4))
        capture("image-viewer-system-share")
    }

    func testImageViewerOpensFilesExporter() {
        openImageViewerFixture()
        app.buttons["image-viewer-more"].tap()
        app.buttons["存储到文件"].tap()
        XCTAssertTrue(app.buttons["保存"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.textFields["DOCPicker.filenameTextField"].exists)
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts["已保存"].waitForExistence(timeout: 4))
        capture("image-viewer-files-export")
    }

    func testImageViewerSavesToSimulatorPhotos() {
        openImageViewerFixture()
        app.buttons["image-viewer-save"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 2) {
            let allow = alert.buttons.allElementsBoundByIndex.first { ["允许添加照片", "允许添加", "允许", "好", "Allow Photos to Be Added", "Allow Additions Only", "OK"].contains($0.label) }
            XCTAssertNotNil(allow); allow?.tap()
        }
        XCTAssertTrue(app.staticTexts["已保存到相册"].waitForExistence(timeout: 4))
        capture("image-viewer-photo-saved")
    }

    func testImageViewerRightAlignedControlsAndBottomShare() {
        openImageViewerFixture()
        if app.frame.width > 600 { XCUIDevice.shared.orientation = .landscapeLeft }
        let close = app.buttons["image-viewer-close"]
        let more = app.buttons["image-viewer-more"]
        let save = app.buttons["image-viewer-save"]
        let share = app.buttons["image-viewer-share"]
        XCTAssertEqual(more.frame.midY, save.frame.midY, accuracy: 1)
        XCTAssertLessThan(more.frame.maxX, save.frame.minX)
        XCTAssertGreaterThan(more.frame.midX, app.frame.width * 0.65)
        XCTAssertGreaterThan(more.frame.minY, app.frame.height * 0.7)
        XCTAssertGreaterThan(save.frame.minY, app.frame.height * 0.7)
        XCTAssertLessThan(close.frame.midX, app.frame.width * 0.2)
        XCTAssertLessThan(close.frame.maxY, more.frame.minY)
        XCTAssertTrue(close.isHittable && more.isHittable && save.isHittable)
        XCTAssertLessThan(share.frame.minX, app.frame.width * 0.2)
        XCTAssertGreaterThan(share.frame.minY, app.frame.height * 0.7)
        XCTAssertTrue(share.isHittable)
        XCTAssertFalse(app.buttons["image-viewer-edit"].exists)
        capture("image-bottom-horizontal-actions-and-share")
        close.tap()
        XCTAssertTrue(app.textViews["chat-message-field"].waitForExistence(timeout: 3))
    }

    private func openImageViewerFixture() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--image-viewer-fixture"]; app.launch()
        let images = app.descendants(matching: .any).matching(identifier: "生成的图片")
        XCTAssertTrue(images.element(boundBy: 1).waitForExistence(timeout: 6))
        images.element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["image-viewer-close"].waitForExistence(timeout: 4))
    }

    private func waitForValue(_ element: XCUIElement, _ value: String) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)], timeout: 3) == .completed
    }

    func testImageQuotaExhaustionKeepsDraftAndShowsTransientFeedback() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--image-quota-empty"]; app.launch()
        let mode = app.segmentedControls["chat-input-mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 4)); mode.buttons["生图"].tap()
        let editor = app.textViews["chat-message-field"]
        editor.tap(); if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        editor.typeText("画一只小猫"); app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["额度不足，请明日再来"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["你：画一只小猫"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "生成的图片").firstMatch.exists)
        capture("image-quota-exhausted-keeps-prompt")
    }

    func testThinkingAutoExpandsThenCollapsesAndSearchProgressIsVisible() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--thinking-search-progress-fixture"]; app.launch()
        let editor = app.textViews["chat-message-field"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5)); editor.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        editor.typeText("请核查资料"); app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正在检查这个问题")).firstMatch.waitForExistence(timeout: 5))
        capture("thinking-auto-expanded")
        XCTAssertTrue(app.descendants(matching: .any)["search-progress"].firstMatch.waitForExistence(timeout: 10))
        capture("live-search-progress")
        XCTAssertTrue(app.staticTexts["核查完成。"].waitForExistence(timeout: 18))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正在检查这个问题")).firstMatch.exists)
        capture("thinking-auto-collapsed")
    }

    func testThinkingTimelineIncludesSearchesBrowsingAndPerStepSources() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--thinking-search-progress-fixture", "--dark"]; app.launch()
        let editor = app.textViews["chat-message-field"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5)); editor.tap(); editor.typeText("请核查资料")
        app.buttons["发送消息"].tap()
        let firstSearch = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "搜索到 2 ")).firstMatch
        XCTAssertTrue(firstSearch.waitForExistence(timeout: 8))
        let browse = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "已浏览 2 ")).firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 8))
        let secondSearch = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "搜索到 3 ")).firstMatch
        XCTAssertTrue(secondSearch.waitForExistence(timeout: 8))
        XCTAssertLessThan(firstSearch.frame.minY, browse.frame.minY)
        XCTAssertLessThan(browse.frame.minY, secondSearch.frame.minY)
        capture("thinking-search-browse-timeline-dark")
        firstSearch.tap()
        XCTAssertTrue(app.navigationBars["参考来源"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["第一条资料"].exists)
        XCTAssertTrue(app.staticTexts["第二条资料"].exists)
        XCTAssertFalse(app.staticTexts["补充资料"].exists)
        capture("timeline-per-search-sources")
    }

    func testAssistantSelectionIncludesEveryParagraph() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait; app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap(); app.buttons["布局测试对话 1"].tap()
        let answer = app.staticTexts["正文与输入区保持合理宽度，历史记录使用独立侧栏。"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        let originalFrame = answer.frame
        answer.press(forDuration: 1)
        let selection = app.textViews["user-message-selectable-text"]
        XCTAssertTrue(messageMenuItem("选择文本").waitForExistence(timeout: 3))
        XCTAssertTrue(messageMenuItem("复制").exists)
        XCTAssertTrue(messageMenuItem("重新生成").exists)
        XCTAssertGreaterThan(messageMenuItem("选择文本").frame.minY, messageMenuItem("复制").frame.minY + 30)
        XCTAssertGreaterThan(messageMenuItem("重新生成").frame.minY, messageMenuItem("选择文本").frame.minY + 30)
        XCTAssertFalse(selection.exists)
        XCTAssertEqual(answer.frame.minY, originalFrame.minY, accuracy: 1)
        XCTAssertEqual(answer.frame.width, originalFrame.width, accuracy: 1)
        XCTAssertFalse(app.buttons["分享"].exists)
        capture("message-vertical-menu-without-lift")
        messageMenuItem("选择文本").tap()
        XCTAssertTrue(selection.waitForExistence(timeout: 3))
        let text = selection.value as? String ?? ""
        XCTAssertTrue(text.contains("正文与输入区")); XCTAssertTrue(text.contains("可以在大范围内拖动侧栏"))
        XCTAssertFalse(app.navigationBars["选择文本"].exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(app.buttons["打开聊天历史"].exists || app.buttons["收起历史侧栏"].exists)
        selection.press(forDuration: 1)
        XCTAssertTrue(app.menuItems["全选"].waitForExistence(timeout: 3))
        app.menuItems["全选"].tap()
        XCTAssertFalse(app.buttons["分享"].exists)
        capture("assistant-inline-full-answer-selection")
        app.scrollViews["chat-message-scroll"].coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.75)).tap()
        XCTAssertTrue(selection.waitForNonExistence(timeout: 3))
    }

    func testLoginAgreementLinksHaveNoLargeGap() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login"]; app.launch()
        let terms = app.buttons["用户协议"], privacy = app.buttons["隐私政策"]
        XCTAssertTrue(terms.waitForExistence(timeout: 10)); XCTAssertTrue(privacy.exists)
        XCTAssertLessThan(privacy.frame.minX - terms.frame.maxX, 24)
        XCTAssertEqual(terms.frame.midY, privacy.frame.midY, accuracy: 1)
        capture("compact-login-agreement-links")
    }

    func testThinkingControlsScrollWithTheModelList() {
        app.terminate()
        app.launchArguments = ["--long-model-list", "--dark"]; app.launch()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10)); picker.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        picker.tap()
        let thinking = app.switches["思考模式"]
        XCTAssertTrue(thinking.waitForExistence(timeout: 3))
        let list = app.collectionViews["model-selection-list"].firstMatch
        XCTAssertTrue(list.exists)
        list.swipeUp()
        XCTAssertFalse(thinking.isHittable)
        XCTAssertFalse(app.descendants(matching: .any)["model-picker-thinking-strength"].isHittable)
        capture("thinking-controls-scrolled-away")
        list.swipeDown()
        XCTAssertTrue(waitForHittable(thinking))
    }

    func testHoldVoiceInExpandedChatWithHistoryVisible() {
        app.terminate(); app.launchArguments = ["--voice-fixture", "--dark"]; app.launch()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        picker.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        app.buttons["打开聊天历史"].tap()
        XCTAssertTrue(app.textFields["搜索对话内容"].isHittable)
        app.buttons["语音输入"].tap()
        let hold = app.buttons["按住说话"]
        XCTAssertTrue(hold.waitForExistence(timeout: 3))
        capture("expanded-hold-voice-mode")
        hold.press(forDuration: 4)
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["搜索对话内容"].isHittable)
        capture("expanded-voice-sent")
    }

    func testThinkingSurfaceAfterRepeatedDismissalsAndKeyboardTransitions() {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        let effort = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "思考强度，")).firstMatch
        for level in ["低", "中", "高", "低", "高"] {
            effort.tap()
            app.buttons[level].tap()
            XCTAssertTrue(app.descendants(matching: .any)["思考强度，" + level].waitForExistence(timeout: 3))
            capture("thinking-after-" + level)
        }
        effort.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.25)).tap()
        XCTAssertTrue(app.buttons["低"].waitForNonExistence(timeout: 3))
        capture("thinking-after-cancel")
        app.buttons["关闭"].tap()
        let input = app.textViews["消息"].firstMatch
        input.tap()
        input.typeText("保留草稿")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width - 24, dy: input.frame.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(input.value as? String, "保留草稿")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        effort.tap()
        app.buttons["中"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["思考强度，中"].waitForExistence(timeout: 3))
        capture("thinking-after-keyboard")
    }

    func testThinkingSurfaceInDarkMode() {
        app.terminate()
        app.launchArguments = ["--dark"]
        app.launch()
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        let effort = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "思考强度，")).firstMatch
        let modeRow = app.otherElements["model-picker-thinking-mode"].firstMatch
        let strengthRow = app.otherElements["model-picker-thinking-strength"].firstMatch
        XCTAssertEqual(strengthRow.frame.width, modeRow.frame.width, accuracy: 1)
        XCTAssertEqual(strengthRow.frame.minX, modeRow.frame.minX, accuracy: 1)
        for level in ["低", "高", "中"] {
            effort.tap()
            app.buttons[level].tap()
            XCTAssertTrue(app.descendants(matching: .any)["思考强度，" + level].waitForExistence(timeout: 3))
        }
        capture("thinking-dark-after-selection")
        effort.tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.25)).tap()
        XCTAssertTrue(app.buttons["低"].waitForNonExistence(timeout: 3))
        capture("thinking-dark-after-cancel")
    }

    func testUnsupportedAppleFeaturesStayHidden() {
        XCTAssertFalse(app.buttons["Apple 智能操作"].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["全部模型"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Apple 本机模型"].exists)
        XCTAssertFalse(app.staticTexts["Apple 私有云模型"].exists)
        capture("apple-unsupported-hidden")
    }

    func testSupportedAppleModelAndSummaryFlow() {
        app.terminate()
        app.launchArguments = ["--apple-supported"]
        app.launch()
        XCTAssertTrue(app.buttons["Apple 智能操作"].waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Apple 本机模型")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        let input = app.textViews["消息"].firstMatch
        input.tap()
        input.typeText("给一个建议")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["Apple 本机测试回答"].waitForExistence(timeout: 5))
        app.buttons["使用 Apple 智能整理回答"].tap()
        app.buttons["总结这条回答"].tap()
        XCTAssertTrue(app.navigationBars["内容摘要"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["本机测试摘要"].exists)
        capture("apple-summary-fixture")
    }

    func testAppleRewriteRequiresExplicitAcceptance() {
        app.terminate()
        app.launchArguments = ["--apple-supported"]
        app.launch()
        XCTAssertTrue(app.buttons["Apple 智能操作"].waitForExistence(timeout: 10))
        let input = app.textViews["消息"].firstMatch
        input.tap()
        input.typeText("原始草稿")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width - 24, dy: input.frame.midY)).tap()
        app.buttons["Apple 智能操作"].tap()
        app.buttons["润色草稿"].tap()
        XCTAssertTrue(app.navigationBars["润色草稿"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["本机测试润色"].exists)
        app.buttons["替换草稿"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 3))
        XCTAssertEqual(input.value as? String, "本机测试润色")
    }

    func testAppleSemanticHistoryToggle() {
        app.terminate()
        app.launchArguments = ["--apple-supported"]
        app.launch()
        XCTAssertTrue(app.buttons["Apple 智能操作"].waitForExistence(timeout: 10))
        app.buttons["打开聊天历史"].tap()
        let search = app.textFields["搜索对话内容"]
        search.tap()
        search.typeText("排版")
        app.buttons["开启智能检索"].tap()
        XCTAssertTrue(app.staticTexts["智能检索结果"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["关闭智能检索"].exists)
        capture("apple-semantic-fixture")
    }

    func testTextModelHidesUploadButKeepsVoiceInput() {
        XCTAssertTrue(app.buttons["语音输入"].exists)
        XCTAssertFalse(app.buttons["添加附件"].exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        XCTAssertTrue(app.buttons["添加附件"].waitForExistence(timeout: 3))
        app.buttons["添加附件"].tap()
        XCTAssertTrue(app.buttons["拍照"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["相册"].exists)
        XCTAssertTrue(app.buttons["文件"].exists)
        capture("image-only-upload-menu")
    }

    func testVideoAndFileOptionsRequireAdvertisedSupport() {
        app.terminate(); app.launchArguments = ["--media-supported"]; app.launch()
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "多模态测试")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        app.buttons["添加附件"].tap()
        XCTAssertTrue(app.buttons["拍照"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["相册"].exists)
        XCTAssertTrue(app.buttons["文件"].exists)
        capture("video-file-upload-menu")
    }

    func testAttachmentOnlyDraftCanSendAndRenderInHistory() {
        app.terminate(); app.launchArguments = ["--media-draft"]; app.launch()
        XCTAssertTrue(app.buttons["移除附件 fixture-image.jpg"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["发送消息"].isEnabled)
        capture("draft-image-attachment")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["移除附件 fixture-image.jpg"].exists)
        XCTAssertTrue(app.staticTexts["fixture-image.jpg"].exists)
        let card = app.otherElements["attachment-card"].firstMatch
        XCTAssertTrue(card.exists)
        XCTAssertGreaterThan(card.frame.minX, app.frame.midX - 20)
        capture("uploaded-image-conversation")
    }

    func testDeepSeekComposerEmptyStateThinkingSearchReturnAndReadout() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--deepseek-chat-fixture", "--voice-fixture"]
        app.launch()
        XCTAssertTrue(app.staticTexts["chat-welcome-title"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["暂无对话"].isHittable)
        app.buttons["打开聊天历史"].tap()
        XCTAssertTrue(waitForHittable(app.staticTexts["empty-history-title"]))
        XCTAssertTrue(app.staticTexts["你与Covey的对话将展示在这里"].exists)
        capture("sidebar-empty-conversations")
        app.buttons["empty-history-start"].tap()
        let emptyInput = app.textViews["消息"].firstMatch
        XCTAssertTrue(waitForHittable(emptyInput))
        emptyInput.tap()
        emptyInput.typeText("a")
        emptyInput.typeText(XCUIKeyboardKey.delete.rawValue)
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "选择模型，当前为")).firstMatch
        picker.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "DeepSeek Flash")).firstMatch.tap()
        app.buttons["panel-close"].tap()
        let surface = app.otherElements["chat-composer-surface"].firstMatch
        XCTAssertTrue(surface.exists)
        let emptyTitle = app.staticTexts["chat-welcome-title"]
        let titleY = emptyTitle.frame.midY
        capture("deepseek-text-composer-height")
        app.buttons["语音输入"].tap()
        XCTAssertTrue(app.buttons["按住说话"].waitForExistence(timeout: 3))
        // AX containers union child hit frames; compare the viewport's visual baseline instead.
        XCTAssertEqual(emptyTitle.frame.midY, titleY, accuracy: 1)
        capture("deepseek-voice-composer-height")
        app.buttons["切换键盘输入"].tap()
        picker.tap()
        let thinking = app.switches["思考模式"]
        XCTAssertTrue(thinking.waitForExistence(timeout: 3))
        thinking.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let switchedOff = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in thinking.value as? String == "0" }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [switchedOff], timeout: 3), .completed)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "思考强度，")).firstMatch.exists)
        capture("deepseek-model-thinking-disabled")
        app.buttons["关闭"].tap()
        let search = app.buttons["联网搜索"]
        search.tap()
        XCTAssertEqual(search.value as? String, "已开启")
        capture("deepseek-composer-search-enabled")
        let input = app.textViews["消息"].firstMatch
        input.tap(); input.typeText("回车发送测试")
        app.keyboards.buttons["发送"].tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["你：回车发送测试"].exists)
        XCTAssertTrue(app.staticTexts["新会话标题"].exists)
        app.buttons["参考来源"].tap()
        XCTAssertTrue(app.links["测试资料"].waitForExistence(timeout: 3))
        app.buttons["关闭"].tap()
        let read = app.buttons["朗读回答"]
        XCTAssertTrue(read.exists); read.tap()
        XCTAssertTrue(app.buttons["停止朗读"].waitForExistence(timeout: 2))
        app.buttons["停止朗读"].tap()
        capture("deepseek-sources-title-and-readout")
    }

    func testProviderAddRespondsToFirstTapAndFormWhitespaceDismissesKeyboard() {
        app.buttons["打开聊天历史"].tap()
        app.buttons["更多选项"].tap()
        app.buttons["设置"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "模型管理")).firstMatch.tap()
        app.buttons["添加模型"].tap()
        app.buttons["火山引擎"].tap()
        let manual = app.textFields["手填模型 ID"]
        let modelForm = app.collectionViews["custom-model-editor-form"]
        XCTAssertTrue(modelForm.waitForExistence(timeout: 3))
        for _ in 0..<5 where !manual.isHittable { modelForm.swipeUp() }
        XCTAssertTrue(manual.waitForExistence(timeout: 3))
        manual.tap()
        manual.typeText("doubao-fixture-model")
        app.buttons["添加"].tap()
        XCTAssertTrue(app.alerts["无法保存模型"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "API Key")).firstMatch.exists)
        app.alerts.buttons["好"].tap()

        let key = app.secureTextFields["API Key，不会回显已保存的密钥"]
        for _ in 0..<5 where !key.isHittable { modelForm.swipeDown() }
        XCTAssertTrue(key.waitForExistence(timeout: 3))
        key.tap()
        key.typeText("fixture-key-not-real")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        let form = modelForm.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: form.minX + 6, dy: key.frame.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        key.tap()
        app.buttons["添加"].tap()
        XCTAssertTrue(app.buttons["火山引擎"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.textFields["手填模型 ID"].exists)
    }

    func testModelManagementRowsNavigateFromBlankEdges() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap()
        app.buttons["更多选项"].tap(); app.buttons["设置"].tap()
        let management = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "模型管理")).firstMatch
        XCTAssertTrue(management.waitForExistence(timeout: 3))
        management.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let add = app.buttons["model-management-add"]
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let provider = app.buttons["model-provider-volcengine"]
        XCTAssertTrue(provider.waitForExistence(timeout: 3))
        for _ in 0..<5 where !provider.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(provider.isHittable)
        provider.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(app.collectionViews["custom-model-editor-form"].waitForExistence(timeout: 3))
        app.navigationBars["火山引擎"].buttons.firstMatch.tap()
        XCTAssertTrue(provider.waitForExistence(timeout: 3))
        for _ in 0..<5 where !provider.isHittable { app.collectionViews.firstMatch.swipeUp() }
        provider.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
        XCTAssertTrue(app.collectionViews["custom-model-editor-form"].waitForExistence(timeout: 3))
        capture("model-management-full-width-taps")
    }

    func testReadoutVoiceMenuAppliesImmediatelyAndSelectedVoiceReachesPlayback() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--tts-voice-fixture"]; app.launch()
        app.buttons["打开聊天历史"].tap()
        app.buttons["更多选项"].tap(); app.buttons["设置"].tap()
        let picker = app.buttons["朗读音色"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        XCTAssertEqual(picker.value as? String, "海星")
        picker.tap()
        let tide = app.buttons["暗潮"].firstMatch
        XCTAssertTrue(tide.waitForExistence(timeout: 3))
        capture("readout-voice-native-menu")
        tide.tap()
        XCTAssertEqual(picker.value as? String, "暗潮")
        XCTAssertFalse(app.buttons["readout-voice-confirm"].exists)
        app.buttons["panel-close"].tap(); app.buttons["布局测试对话 1"].tap()
        let read = app.buttons["朗读回答"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 3)); read.tap()
        XCTAssertTrue(app.buttons["reply-audio-playing"].waitForExistence(timeout: 4))
        app.buttons["停止朗读"].firstMatch.tap()
    }

    func testSettingsVoiceMenuDarkAppearance() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--dark"]; app.launch()
        app.buttons["打开聊天历史"].tap()
        app.buttons["更多选项"].tap(); app.buttons["设置"].tap()
        let picker = app.buttons["朗读音色"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 3))
        capture("settings-native-voice-menu-dark")
        picker.tap()
        XCTAssertTrue(app.buttons["暗潮"].firstMatch.waitForExistence(timeout: 3))
        capture("readout-voice-menu-dark")
    }

    private func messageMenuItem(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND (elementType == %d OR elementType == %d)",
            title, XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.menuItem.rawValue)).firstMatch
    }

    private func drag(from start: CGPoint, to end: CGPoint) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: start.x, dy: start.y)).press(forDuration: 0.03,
            thenDragTo: origin.withOffset(CGVector(dx: end.x, dy: end.y)), withVelocity: 450, thenHoldForDuration: 0)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
