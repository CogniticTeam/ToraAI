import XCTest

@MainActor
final class SidebarUITests: XCTestCase {
    private var app: XCUIApplication!
    private var captureScreen: XCUIScreen?
    private var captureAspect: CGFloat = 0

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 15))
    }

    func testDuoEventLinkOpensHistoryOnlyForItsExactRoute() {
        app.open(URL(string: "cognitic-tora://event/other")!)
        XCTAssertTrue(app.buttons["打开聊天历史"].isHittable)

        app.open(URL(string: "cognitic-tora://event/iphone-duo")!)
        XCTAssertTrue(app.buttons["收起历史侧栏"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForHittable(app.buttons["sidebar-search"]))
    }

    func testSubscriptionCelebrationOpensQuota() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--subscription-celebration-fixture"]
        app.launch()
        let preview = app.buttons["subscription-celebration-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.tap()
        XCTAssertTrue(app.staticTexts["订阅已生效"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["ios-subscription-celebration-quota"].isHittable)
        let plan = app.staticTexts["ios-subscription-celebration-plan"]
        XCTAssertFalse(plan.exists)
        XCTAssertTrue(plan.waitForExistence(timeout: 18))
        XCTAssertEqual(plan.label, "Pro")
        capture("ios-subscription-celebration")
        app.buttons["ios-subscription-celebration-quota"].tap()
        XCTAssertTrue(app.navigationBars["订阅与额度"].waitForExistence(timeout: 5))
    }

    func testReducedMotionSubscriptionCelebrationIsDismissible() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--subscription-celebration-fixture", "--subscription-celebration-reduced"]
        app.launch()
        let preview = app.buttons["subscription-celebration-preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.tap()
        XCTAssertTrue(app.staticTexts["订阅已生效"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["ios-subscription-celebration-plan"].label, "Pro")
        let close = app.buttons["ios-subscription-celebration-close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
    }

    func testSubscriptionQuotaSettingsReadsAndRestoresAccountBalance() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let history = app.buttons["打开聊天历史"]
        XCTAssertTrue(waitForHittable(history))
        history.tap()
        let account = app.buttons["sidebar-account"]
        XCTAssertTrue(waitForHittable(account))
        account.tap()

        let entry = app.buttons["settings-subscription-quota"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()

        let screen = app.navigationBars["订阅与额度"]
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        let credits = app.staticTexts["可用 693 / 900 Credits"]
        XCTAssertTrue(credits.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["可用 154 / 200 Credits"].exists)
        XCTAssertFalse(app.staticTexts["30 天滚动额度"].exists)
        capture("ios-subscription-quota")

        let card = app.buttons["account-quota-reset-card"]
        for _ in 0..<3 where !card.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(card.isHittable)
        card.tap()
        app.buttons["确认使用"].tap()
        XCTAssertTrue(app.staticTexts["额度已重置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["可用 900 / 900 Credits"].exists)
        XCTAssertTrue(app.staticTexts["暂无可用重置卡"].exists)

        let offers = app.buttons["account-subscription-offers"]
        for _ in 0..<3 where !offers.isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertTrue(offers.isHittable)
        offers.tap()
        XCTAssertTrue(app.navigationBars["查看套餐"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["account-app-store-subscriptions"].exists)
        XCTAssertTrue(app.buttons["account-app-store-restore"].exists)
        let heading = app.staticTexts["subscription-plan-heading"]
        XCTAssertEqual(heading.label, "Covey Pro")
        XCTAssertFalse(app.buttons["subscription-plan-free"].exists)
        XCTAssertFalse(app.buttons["app-store-reload-products"].exists)
        XCTAssertFalse(app.staticTexts["美国区参考价格"].exists)

        let details = app.scrollViews["subscription-offers-scroll"]
        let creditAmounts = details.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Credits"))
        XCTAssertTrue(details.exists)
        XCTAssertTrue(details.staticTexts["5 小时滚动额度"].exists)
        XCTAssertTrue(details.staticTexts["7 天滚动额度"].exists)
        XCTAssertEqual(creditAmounts.count, 0)

        let purchaseButtons = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "purchase-com.cogniticteam.tora.subscription."))
        let pro = app.buttons["purchase-com.cogniticteam.tora.subscription.pro.monthly"]
        XCTAssertTrue(pro.waitForExistence(timeout: 5))
        XCTAssertTrue(pro.label.hasPrefix("订阅 Pro"))
        XCTAssertEqual(purchaseButtons.count, 1)
        let price = app.staticTexts["subscription-selected-price"]
        let failedPricing = app.alerts.containing(.staticText, identifier: "我们遇到了一些错误，请稍后再试").firstMatch
        let priceOrError = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            price.exists || failedPricing.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [priceOrError], timeout: 12), .completed)
        if failedPricing.exists { failedPricing.buttons.firstMatch.tap() }
        if price.exists {
            XCTAssertGreaterThanOrEqual(price.frame.minY, details.frame.minY)
            XCTAssertLessThan(price.frame.maxY, details.frame.maxY)
        }
        for id in ["plus", "pro", "max5", "max20", "ultra"] {
            XCTAssertTrue(app.buttons["subscription-plan-" + id].exists)
        }
        capture("ios-paywall-pro")
        details.swipeUp()
        XCTAssertTrue(pro.isHittable)

        app.buttons["subscription-plan-plus"].tap()
        XCTAssertEqual(heading.label, "Covey Chat+")
        let monthly = app.buttons["purchase-com.cogniticteam.tora.subscription.chatplus.monthly"]
        XCTAssertTrue(monthly.waitForExistence(timeout: 4))
        let yearlyCard = app.buttons["subscription-cycle-yearly"]
        XCTAssertTrue(waitForHittable(yearlyCard))
        XCTAssertGreaterThanOrEqual(yearlyCard.frame.minY, details.frame.minY)
        XCTAssertLessThanOrEqual(yearlyCard.frame.maxY, details.frame.maxY)
        XCTAssertTrue(yearlyCard.frame.maxX <= heading.frame.minX || yearlyCard.frame.maxY <= heading.frame.minY)
        yearlyCard.tap()
        XCTAssertTrue(yearlyCard.isSelected)
        let yearly = app.buttons["purchase-com.cogniticteam.tora.subscription.chatplus.yearly"]
        XCTAssertTrue(yearly.waitForExistence(timeout: 4))
        XCTAssertTrue(yearly.label.hasPrefix("订阅 Chat+"))
        XCTAssertFalse(monthly.exists)
        XCTAssertFalse(app.staticTexts["美国区参考价格"].exists)
        XCTAssertEqual(purchaseButtons.count, 1)
        capture("ios-paywall-chatplus-yearly")

        let rail = app.scrollViews["subscription-plan-picker"]
        let ultra = app.buttons["subscription-plan-ultra"]
        if !ultra.isHittable && rail.exists { rail.swipeLeft(velocity: .slow) }
        XCTAssertTrue(waitForHittable(ultra))
        ultra.tap()
        XCTAssertEqual(heading.label, "Covey Ultra")
        XCTAssertTrue(details.staticTexts["7 天滚动额度"].exists)
        XCTAssertEqual(creditAmounts.count, 0)
        XCTAssertTrue(app.buttons["purchase-com.cogniticteam.tora.subscription.ultra.monthly"].exists)
        XCTAssertFalse(app.buttons["subscription-cycle-yearly"].exists)
        app.buttons["subscription-offers-close"].tap()
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
    }

    func testAgentsOpenDirectlyFromSettingsAndCanStartAChat() {
        XCTAssertFalse(app.buttons["学习与创作"].exists)
        app.buttons["打开聊天历史"].tap()
        app.buttons["sidebar-account"].tap()

        let agents = app.buttons["settings-agents"]
        XCTAssertTrue(agents.waitForExistence(timeout: 5))
        if !agents.isHittable { app.scrollViews.firstMatch.swipeUp() }
        agents.tap()

        XCTAssertTrue(app.navigationBars["智能体"].waitForExistence(timeout: 5))
        let agent = app.buttons["测试智能体"]
        XCTAssertTrue(agent.waitForExistence(timeout: 5))
        agent.tap()
        XCTAssertTrue(app.staticTexts["chat-welcome-title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["chat-welcome-title"].label, "测试智能体")
    }

    func testChatExtendsToTheTopOfThePhoneWithoutCoveringTheHistoryButton() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history"]
        app.launch()
        let chat = app.scrollViews["chat-message-scroll"]
        let history = app.buttons["chat-history-toggle"]
        XCTAssertTrue(chat.waitForExistence(timeout: 6))
        XCTAssertTrue(history.isHittable)
        XCTAssertEqual(chat.frame.minY, app.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(history.frame.minY, app.frame.minY + 40)
        history.tap()
        XCTAssertTrue(waitForHittable(app.buttons["sidebar-search"]))
    }

    func testExpandedChatFillsTheCurrentWindowAfterOrientationChanges() {
        let chat = app.scrollViews["chat-message-scroll"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let expected = NSPredicate { _, _ in
                let window = self.app.frame
                let frame = chat.frame
                guard !window.isEmpty, !frame.isEmpty else { return false }
                return abs(frame.minX - window.minX) <= 2 && abs(frame.maxX - window.maxX) <= 2
            }
            let expectation = XCTNSPredicateExpectation(predicate: expected, object: nil)
            let result = XCTWaiter.wait(for: [expectation], timeout: 6)
            XCTAssertEqual(result, .completed, "Requested orientation \(orientation.rawValue), window \(app.frame), chat \(chat.frame)")
        }
    }

    func testExpandedPanFromWideOpeningAreaAndWholeSidebar() {
        let bounds = app.frame
        drag(from: CGPoint(x: 80, y: bounds.height * 0.45), to: CGPoint(x: 380, y: bounds.height * 0.45))
        XCTAssertTrue(app.buttons["收起历史侧栏"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["sidebar-search"].isHittable)
        capture("expanded-sidebar-open")

        // The row's body is well away from the old 22pt divider strip.
        drag(from: CGPoint(x: 190, y: bounds.height * 0.45), to: CGPoint(x: 5, y: bounds.height * 0.45))
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["sidebar-search"].isHittable)
        capture("expanded-sidebar-closed")
    }

    func testCompactPhoneSidebarOpensFromScreenEdgeAndClosesByDragging() {
        app.terminate(); app.launchArguments = ["--sidebar-frame-metrics"]; app.launch()
        XCTAssertTrue(waitForHittable(app.buttons["chat-history-toggle"]))
        let bounds = app.frame
        drag(from: CGPoint(x: 20, y: bounds.height * 0.45), to: CGPoint(x: bounds.width * 0.8, y: bounds.height * 0.45))
        XCTAssertTrue(waitForHittable(app.buttons["sidebar-search"]))
        capture("compact-phone-sidebar-edge-open")
        drag(from: CGPoint(x: 170, y: bounds.height * 0.45), to: CGPoint(x: 3, y: bounds.height * 0.45))
        XCTAssertTrue(waitForHittable(app.buttons["chat-history-toggle"]))
        XCTAssertFalse(app.buttons["sidebar-search"].isHittable)
        capture("compact-phone-sidebar-drag-closed")
    }

    func testRightSwipeFromInteriorShowsSidebarOverSettings() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(waitForHittable(app.buttons["chat-history-toggle"]))
        let bounds = app.frame
        let start = CGPoint(x: bounds.width * 0.36, y: bounds.height * 0.43)
        let end = CGPoint(x: bounds.width * 0.9, y: start.y)
        XCTAssertTrue(waitForHittable(app.buttons["chat-history-toggle"]))
        drag(from: start, to: end)
        let account = app.buttons["sidebar-account"]
        XCTAssertTrue(waitForHittable(account))
        account.tap()
        let closePanel = app.buttons["panel-close"]
        XCTAssertTrue(waitForHittable(closePanel))
        drag(from: start, to: end)
        capture("settings-after-inward-swipe")
        let modal = app.descendants(matching: .any).matching(identifier: "modal-sidebar").firstMatch
        let search = modal.buttons["sidebar-search"]
        let searchIsHittable = waitForHittable(search)
        if !searchIsHittable { add(XCTAttachment(string: app.debugDescription)) }
        XCTAssertTrue(searchIsHittable)
        let closeSidebar = modal.buttons.matching(identifier: "收起历史侧栏").firstMatch
        XCTAssertTrue(waitForHittable(closeSidebar))
        closeSidebar.tap()
        XCTAssertTrue(waitForHittable(closePanel))
        capture("settings-return-from-sidebar")
    }

    func testViewAllConversationsScrollsAndOpensOlderChat() {
        app.buttons["打开聊天历史"].tap()
        let history = app.collectionViews["sidebar-list"]
        let viewAll = app.buttons["sidebar-view-all"]
        XCTAssertTrue(history.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["布局测试对话 6"].exists)
        for _ in 0..<2 where !viewAll.isHittable { history.swipeUp() }
        XCTAssertTrue(viewAll.isHittable)
        viewAll.tap()

        let results = app.scrollViews["sidebar-search-results"]
        XCTAssertTrue(results.waitForExistence(timeout: 6))
        let olderChat = results.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "search-hit-", "布局测试对话 12")).firstMatch
        for _ in 0..<5 where !olderChat.isHittable { results.swipeUp() }
        XCTAssertTrue(olderChat.isHittable)
        olderChat.tap()
        XCTAssertTrue(app.staticTexts["布局测试对话 12"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["复制回答"].waitForExistence(timeout: 4))
    }

    func testDockedSidebarFooterTracksComposerBottom() throws {
        try XCTSkipUnless(app.frame.width >= 720, "This check requires a docked sidebar.")
        app.buttons["打开聊天历史"].tap()
        let account = app.buttons["sidebar-account"]
        XCTAssertTrue(waitForHittable(account))
        let dictation = app.buttons["composer-dictation"]
        XCTAssertTrue(dictation.exists)

        func assertAligned() {
            let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                account.isHittable && dictation.exists && abs(account.frame.midY - dictation.frame.midY) <= 1
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [aligned], timeout: 5), .completed,
                           "Account center \(account.frame.midY), composer control center \(dictation.frame.midY)")
        }

        assertAligned()
        app.buttons["布局测试对话 1"].tap()
        XCTAssertTrue(app.staticTexts["chat-ai-disclaimer"].waitForExistence(timeout: 5))
        assertAligned()
        capture("sidebar-and-composer-aligned")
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
        app.buttons["sidebar-search"].tap()
        let field = app.textFields["history-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText("布局\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertEqual(field.value as? String, "布局")
        app.buttons["search-close"].tap()
        XCTAssertTrue(app.buttons["sidebar-search"].isHittable)
    }

    func testSidebarStartsWithNewChatAndKeepsLabelsAboveItsToolbar() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--dark"]
        app.launch()

        let toggle = app.buttons["打开聊天历史"]
        XCTAssertTrue(waitForHittable(toggle))
        let toggleFrame = toggle.frame
        let openSidebar = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: toggleFrame.midX - app.frame.minX, dy: toggleFrame.midY - app.frame.minY))
        openSidebar.tap()

        let list = app.collectionViews.firstMatch
        let newChat = app.buttons["sidebar-new-chat"]
        let library = app.buttons["sidebar-library"]
        let agents = app.buttons["sidebar-agents"]
        let search = app.buttons["sidebar-search"]
        XCTAssertTrue(waitForHittable(newChat))
        XCTAssertTrue(library.isHittable && agents.isHittable && search.isHittable)
        XCTAssertEqual(newChat.label, "新对话")
        XCTAssertLessThanOrEqual(newChat.frame.maxY, library.frame.minY + 1)
        XCTAssertLessThanOrEqual(library.frame.maxY, agents.frame.minY + 1)
        XCTAssertTrue(list.exists)
        XCTAssertLessThanOrEqual(list.frame.maxY, search.frame.minY + 1)
        XCTAssertLessThanOrEqual(search.frame.width, 50)
        XCTAssertLessThanOrEqual(search.frame.maxX, app.buttons["sidebar-account"].frame.minX + 1)
        for id in ["sidebar-assistant", "sidebar-recents", "sidebar-customize", "sidebar-sync"] {
            XCTAssertFalse(app.buttons[id].exists)
        }

        let conversation = app.buttons["布局测试对话 1"].firstMatch
        XCTAssertTrue(waitForHittable(conversation))
        XCTAssertTrue(app.buttons["布局测试对话 5"].exists)
        XCTAssertTrue(app.buttons["sidebar-view-all"].exists)
        XCTAssertFalse(app.buttons["布局测试对话 6"].exists)
        capture("sidebar-labels-dark")
        conversation.press(forDuration: 0.7)
        let rename = app.buttons["重命名"]
        XCTAssertTrue(waitForHittable(rename))
        XCTAssertTrue(app.buttons["置顶"].isHittable)
        XCTAssertTrue(app.buttons["删除"].isHittable)
        capture("sidebar-conversation-actions")
        rename.tap()
        let renameDialog = app.alerts["重命名对话"]
        XCTAssertTrue(renameDialog.waitForExistence(timeout: 4))
        renameDialog.buttons["取消"].tap()
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()
        XCTAssertTrue(waitForHittable(toggle))
        XCTAssertTrue(app.staticTexts["布局测试对话 1"].waitForExistence(timeout: 4))
        openSidebar.tap()
        XCTAssertTrue(waitForHittable(newChat))
        newChat.tap()
        XCTAssertTrue(waitForHittable(toggle))
        XCTAssertTrue(app.staticTexts["chat-welcome-title"].waitForExistence(timeout: 4))
        XCTAssertFalse(search.isHittable)

        let editor = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(waitForHittable(editor))
        capture("glass-composer-dark")
        editor.tap()
        editor.typeText("检查输入框")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(editor.value as? String, "检查输入框")
        capture("glass-composer-focused-dark")
    }

    func testReferenceSidebarSearchAndMatchingSnippet() {
        app.terminate()
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launchArguments = ["--sidebar-reference-fixture"]; app.launch()
        let toggle = app.buttons["打开聊天历史"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10)); toggle.tap()
        XCTAssertTrue(app.buttons["sidebar-library"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["置顶"].exists)
        XCTAssertTrue(app.buttons["阅读清单"].exists)
        capture("sidebar")
        app.buttons["sidebar-search"].tap()
        let field = app.textFields["history-search-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["搜索聊天、文件和网页"].exists)
        capture("search-empty")
        field.typeText("你好\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        let greeting = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "search-hit-", "哈喽，你好")).firstMatch
        XCTAssertTrue(greeting.waitForExistence(timeout: 4))
        let results = app.scrollViews["sidebar-search-results"]
        XCTAssertTrue(results.exists)
        XCTAssertLessThanOrEqual(results.frame.maxY, field.frame.minY + 1)
        XCTAssertTrue(app.buttons["search-tab-chats"].exists)
        capture("search-results")
        let categories = app.scrollViews["search-categories"]
        if app.buttons["search-tab-documents"].frame.maxX > categories.frame.maxX {
            categories.swipeLeft()
        }
        app.buttons["search-tab-documents"].tap()
        XCTAssertTrue(app.staticTexts["没有找到匹配的内容"].waitForExistence(timeout: 4))
        if app.buttons["search-tab-all"].frame.minX < categories.frame.minX { categories.swipeRight() }
        app.buttons["search-tab-all"].tap()
        XCTAssertTrue(greeting.waitForExistence(timeout: 4)); greeting.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 4))
        let transcript = app.scrollViews["chat-message-scroll"].firstMatch
        let match = transcript.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "哈喽", "最近咋样啊")).firstMatch
        let editor = app.textViews["chat-message-field"].firstMatch
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard match.exists, transcript.exists, editor.exists else { return false }
            let text = match.frame
            let viewport = transcript.frame.intersection(self.app.frame)
            return !text.isEmpty && text.minY >= viewport.minY && text.maxY <= min(viewport.maxY, editor.frame.minY)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed)
        capture("search-matched-message")
    }

    func testSidebarLibraryFiltersAndPinActions() {
        app.terminate()
        XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
        app.launchArguments = ["--sidebar-reference-fixture"]; app.launch()
        app.buttons["打开聊天历史"].tap()
        XCTAssertTrue(waitForHittable(app.buttons["阅读清单"]))
        capture("sidebar-conversations-with-pins")
        app.buttons["sidebar-library"].tap()
        app.buttons["search-tab-documents"].tap()
        let doc = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "search-hit-", "行程清单.txt")).firstMatch
        XCTAssertTrue(doc.waitForExistence(timeout: 4))
        app.buttons["search-tab-images"].tap()
        let picture = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "search-hit-", "行程照片.png")).firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 4)); picture.tap()
        let imageClose = app.buttons["image-viewer-close"]
        XCTAssertTrue(imageClose.waitForExistence(timeout: 5)); imageClose.tap()
        app.buttons["search-tab-pages"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "行程参考网页")).firstMatch.waitForExistence(timeout: 4))
        app.buttons["search-close"].tap()
        let pin = app.buttons["阅读清单"]
        XCTAssertTrue(pin.waitForExistence(timeout: 4))
        pin.press(forDuration: 0.7)
        app.buttons["取消置顶"].tap()
        app.buttons["sidebar-search"].tap()
        let field = app.textFields["history-search-field"]
        field.typeText("阅读清单\n")
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "search-hit-")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 4))
        app.buttons["search-filters"].tap()
        app.buttons["仅置顶"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["没有找到匹配的内容"].waitForExistence(timeout: 4))
    }

    func testSidebarDoesNotShowRetiredPluginEntry() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = []
        app.launch()
        let toggle = app.buttons["chat-history-toggle"]
        XCTAssertTrue(waitForHittable(toggle))
        toggle.tap()
        XCTAssertTrue(waitForHittable(app.buttons["sidebar-new-chat"]))
        XCTAssertTrue(app.buttons["sidebar-library"].exists)
        XCTAssertFalse(app.buttons["sidebar-plugins"].exists)
    }

    func testLoginFieldsCanSwitchFocusAndDismissFromPageWhitespace() {
        app.terminate()
        app.launchArguments = ["--show-login"]
        app.launch()
        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 10))
        capture("redesigned-login-entry")
        openEmailForm("layout@fixture.invalid")
        let usePassword = app.buttons["use-password-login"]
        XCTAssertTrue(waitForHittable(usePassword))
        usePassword.tap()
        XCTAssertLessThan(app.buttons["返回登录方式"].frame.midX, app.frame.minX + app.frame.width * 0.25)
        XCTAssertGreaterThan(app.buttons["sign-in-close"].frame.midX, app.frame.minX + app.frame.width * 0.75)
        let account = app.textFields["邮箱或用户名"]
        let password = app.secureTextFields["密码"]
        XCTAssertTrue(waitForHittable(password))
        password.tap()
        password.typeText("fixture-password")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.buttons["显示密码"].tap()
        XCTAssertEqual(app.textFields["密码"].value as? String, "fixture-password")
        app.buttons["隐藏密码"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 16, dy: account.frame.midY - app.frame.minY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertEqual(account.value as? String, "layout@fixture.invalid")
        capture("redesigned-password-form")
    }

    func testRegisteredEmailStartsCodeLoginAndKeepsTheCodeWhenSwitchingToPassword() {
        app.terminate()
        app.launchArguments = ["--show-login", "--dark"]
        app.launch()
        let close = app.buttons["sign-in-close"]
        var originalCloseFrame = CGRect.zero
        openEmailForm("inbox@fixture.invalid") {
            XCTAssertTrue(self.waitForHittable(close))
            originalCloseFrame = close.frame
        }
        let inbox = app.staticTexts["请查收验证码"]
        XCTAssertTrue(inbox.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["验证码已发送至 inbox@fixture.invalid。"].exists)
        XCTAssertEqual(close.frame, originalCloseFrame)
        XCTAssertFalse(app.buttons["resend-login-code"].isEnabled)
        XCTAssertFalse(app.buttons["submit-authentication"].isEnabled)
        capture("fullscreen-email-code-login")

        let usePassword = app.buttons["use-password-login"]
        XCTAssertTrue(waitForHittable(usePassword))
        usePassword.tap()
        XCTAssertTrue(app.secureTextFields["密码"].waitForExistence(timeout: 5))
        XCTAssertEqual(close.frame, originalCloseFrame)
        XCTAssertEqual(app.textFields["邮箱或用户名"].value as? String, "inbox@fixture.invalid")
        capture("fullscreen-password-login")
        let useCode = app.buttons["use-email-code"]
        XCTAssertTrue(waitForHittable(useCode))
        useCode.tap()
        XCTAssertTrue(inbox.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForHittable(usePassword))
        usePassword.tap()
        app.buttons["返回登录方式"].tap()
        XCTAssertTrue(inbox.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.buttons["resend-login-code"].isEnabled)

        let code = app.textFields["邮箱验证码"]
        XCTAssertTrue(waitForHittable(code))
        code.tap()
        code.typeText("123456")
        let submit = app.buttons["submit-authentication"]
        XCTAssertTrue(waitForHittable(submit))
        submit.tap()
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 8))
    }

    func testEmailLoginCanUseARecentCodeDuringResendCooldown() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login", "--dark", "--login-email-cooldown"]
        app.launch()
        openEmailForm("inbox@fixture.invalid")
        XCTAssertTrue(app.staticTexts["如已收到验证码，可直接使用。"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.buttons["resend-login-code"].isEnabled)

        app.buttons["帮助"].tap()
        let closeHelp = app.buttons["close-authentication-help"]
        XCTAssertTrue(waitForHittable(closeHelp))
        XCTAssertTrue(app.navigationBars["帮助与反馈"].exists)
        closeHelp.tap()
        let code = app.textFields["邮箱验证码"]
        XCTAssertTrue(waitForHittable(code))
        code.tap()
        code.typeText("123456")
        app.buttons["submit-authentication"].tap()
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 8))
    }

    func testAppleProviderRemainsReadableWhileAnotherSignInIsPending() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login", "--dark", "--hold-google-sign-in"]
        app.launch()
        let entry = app.buttons["login-or-register"]
        XCTAssertTrue(waitForHittable(entry))
        entry.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        let apple = app.buttons["apple-sign-in"].firstMatch
        XCTAssertTrue(apple.waitForExistence(timeout: 5))
        if !apple.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(waitForHittable(apple))
        capture("centered-login-methods")

        let google = app.buttons["google-sign-in"]
        XCTAssertTrue(waitForHittable(google))
        google.tap()
        let consent = app.buttons["同意并继续"]
        XCTAssertTrue(waitForHittable(consent))
        consent.tap()
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == false"), object: apple)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 5), .completed)
        let attachment = XCTAttachment(screenshot: apple.screenshot())
        attachment.name = "apple-provider-while-disabled"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testKeychainLoginSurvivesProcessRestartAndExplicitSignOut() {
        signInToPersistentFixture()
        app.terminate()
        app.launchArguments = ["--persistent-login-fixture"]
        app.launch()
        XCTAssertTrue(waitForHittable(app.buttons["打开聊天历史"]))
        XCTAssertFalse(app.buttons["login-or-register"].exists)
        capture("saved-login-restored-after-restart")
        app.buttons["打开聊天历史"].tap()
        app.buttons["sidebar-account"].tap()
        let signOut = app.buttons["退出登录"].firstMatch
        for _ in 0..<5 where !signOut.isHittable { app.swipeUp() }
        XCTAssertTrue(signOut.waitForExistence(timeout: 3))
        signOut.tap()
        let confirmation = app.sheets["退出登录？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["退出登录"].tap()
        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 5))
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["打开聊天历史"].isHittable)
        let recent = app.buttons["recent-password-account"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        recent.tap()
        XCTAssertTrue(app.secureTextFields["密码"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["邮箱或用户名"].exists)
    }

    func testExpiredKeychainLoginReturnsToAuthenticationAndClearsSavedSession() {
        signInToPersistentFixture()
        app.terminate()
        app.launchArguments = ["--persistent-login-fixture", "--reject-saved-login"]
        app.launch()
        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["打开聊天历史"].isHittable)
        app.terminate()
        app.launchArguments = ["--persistent-login-fixture"]
        app.launch()
        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["打开聊天历史"].isHittable)
    }

    private func openEmailForm(_ address: String, inspectMethods: (() -> Void)? = nil) {
        let entry = app.buttons["login-or-register"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        let proceed = app.buttons["continue-with-account"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 5))
        inspectMethods?()
        let field = app.textFields["邮箱或用户名"]
        field.tap()
        field.typeText(address)
        XCTAssertEqual(field.value as? String, address)
        proceed.tap()
        let consent = app.buttons["同意并继续"]
        if consent.waitForExistence(timeout: 3) { consent.tap() }
        XCTAssertTrue(app.buttons["返回登录方式"].waitForExistence(timeout: 8))
    }

    func testSignInFlowHasNoSkipAndGoogleFailureUsesAnAlert() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login", "--dark", "--google-route-missing"]
        app.launch()
        let entry = app.buttons["login-or-register"]
        XCTAssertTrue(waitForHittable(entry))
        XCTAssertFalse(app.buttons["guest-skip"].exists)
        let openMethods = entry.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
        openMethods.tap()
        let close = app.buttons["sign-in-close"]
        let google = app.buttons["google-sign-in"]
        capture("methods-entry-after-tap")
        XCTAssertTrue(waitForHittable(google))
        XCTAssertTrue(waitForHittable(close))
        if ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4", app.frame.width < 500 {
            XCTAssertGreaterThan(close.frame.maxX, app.frame.maxX - 44)
        }
        close.tap()
        XCTAssertTrue(waitForHittable(entry))
        openMethods.tap()
        XCTAssertTrue(waitForHittable(google))
        capture("dark-sign-in-methods")
        google.tap()
        let consent = app.buttons["同意并继续"]
        XCTAssertTrue(waitForHittable(consent))
        app.buttons["取消"].tap()
        XCTAssertTrue(waitForHittable(google))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        capture("dark-sign-in-after-cancel")
        google.tap()
        XCTAssertTrue(waitForHittable(consent))
        consent.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["我们遇到了一些错误，请稍后再试"].exists)
        XCTAssertFalse(alert.staticTexts["Google 登录暂不可用，请稍后重试。"].exists)
        alert.buttons["关闭"].tap()
        XCTAssertTrue(waitForHittable(google))
        XCTAssertTrue(app.buttons["github-sign-in"].isHittable)
        capture("dark-sign-in-after-google-error")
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
        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 10))
        openEmailForm("layout@fixture.invalid")
        let usePassword = app.buttons["use-password-login"]
        XCTAssertTrue(waitForHittable(usePassword))
        usePassword.tap()
        let password = app.secureTextFields["密码"]
        XCTAssertTrue(waitForHittable(password))
        password.tap()
        password.typeText("fixture-password-not-real")
        app.buttons["submit-authentication"].tap()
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
        app.buttons["sidebar-account"].tap()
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
        app.buttons["sidebar-search"].tap()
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
        toast.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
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
        XCTAssertTrue(app.buttons["login-or-register"].isHittable)
    }

    func testStorageAlertCanBeClosedAndRetriedFromDataSettings() {
        app.terminate()
        app.launchArguments = ["--feedback-fixture", "--feedback-storage", "--dark"]; app.launch()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        XCTAssertTrue(alert.staticTexts["我们遇到了一些错误，请稍后再试"].exists)
        XCTAssertTrue(alert.buttons["重试"].exists)
        XCTAssertFalse(app.otherElements["app-feedback-toast"].exists)
        alert.buttons["关闭"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        let editor = app.textViews["消息"].firstMatch
        editor.tap(); editor.typeText("保留草稿")
        XCTAssertFalse(app.buttons["发送消息"].isEnabled)
        app.buttons["打开聊天历史"].tap()
        app.buttons["sidebar-account"].tap()
        app.buttons["数据管理"].tap()
        let retry = app.buttons["重试保存"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 3))
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 3))
    }

    func testChatRequestFailureShowsTheGenericAlertWithoutAnInlineError() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--chat-error-fixture"]
        app.launch()
        let editor = app.textViews["消息"].firstMatch
        XCTAssertTrue(waitForHittable(editor))
        editor.tap()
        editor.typeText("测试请求失败")
        let send = app.buttons["发送消息"]
        XCTAssertTrue(waitForHittable(send))
        send.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts["我们遇到了一些错误，请稍后再试"].exists)
        XCTAssertFalse(app.staticTexts["fixture upstream error detail"].exists)
        alert.buttons["关闭"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["回答未完成，请重试。"].exists)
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

    func testOpeningAnotherHistoryRowKeepsTheOriginalReplyStreaming() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--stream-scroll-fixture"]
        app.launch()

        let input = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Switch while streaming")
        app.buttons["发送消息"].tap()
        let stop = app.buttons["停止生成"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        let history = app.buttons["chat-history-toggle"]
        history.tap()
        let older = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "布局测试对话 1")).firstMatch
        XCTAssertTrue(waitForHittable(older))
        older.tap()
        XCTAssertTrue(app.buttons["复制回答"].waitForExistence(timeout: 5))
        XCTAssertFalse(stop.exists)

        history.tap()
        let live = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Switch while streaming")).firstMatch
        XCTAssertTrue(waitForHittable(live))
        live.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "流式段落 41")).firstMatch.exists)
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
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

    func testTapDictationDismissesKeyboardAndFillsDraftWithoutSending() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--voice-fixture"]; app.launch()
        let editor = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        if min(app.frame.width, app.frame.height) >= 600 {
            app.buttons["打开聊天历史"].tap()
            XCTAssertTrue(app.buttons["sidebar-search"].waitForExistence(timeout: 4))
        }
        editor.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.buttons["composer-dictation"].tap()
        let finish = app.buttons["composer-finish-dictation"]
        XCTAssertTrue(finish.waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        capture("composer-dictating")
        finish.tap()
        let send = app.buttons["chat-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "语音手势测试")
        XCTAssertFalse(app.staticTexts["你：语音手势测试"].exists)
        capture("composer-dictation-draft")
    }

    func testSidebarOpensDesktopQRScanner() {
        XCTAssertTrue(app.buttons["打开聊天历史"].waitForExistence(timeout: 10))
        app.buttons["打开聊天历史"].tap()
        let scan = app.buttons["sidebar-desktop-qr"]
        XCTAssertTrue(waitForHittable(scan))
        XCTAssertTrue(app.buttons["sidebar-search"].exists)
        XCTAssertTrue(app.buttons["sidebar-account"].exists)
        scan.tap()
        XCTAssertTrue(app.navigationBars["扫码登录"].waitForExistence(timeout: 5))
    }

    func testDictationWithNoTextShowsRerecordPrompt() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--voice-fixture", "--empty-asr-fixture"]
        app.launch()

        let dictation = app.buttons["composer-dictation"]
        XCTAssertTrue(waitForHittable(dictation))
        dictation.tap()
        let finish = app.buttons["composer-finish-dictation"]
        XCTAssertTrue(waitForHittable(finish))
        finish.tap()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts["未识别到文字，请重新录制"].waitForExistence(timeout: 5))
        alert.buttons["关闭"].tap()
        XCTAssertFalse(app.buttons["chat-send"].exists)
    }

    func testCompactDictationKeepsComposerBottomAnchored() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--voice-fixture"]
        app.launch()

        let history = app.buttons["chat-history-toggle"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        let conversation = app.buttons.matching(NSPredicate(format: "label == %@", "布局测试对话 1")).firstMatch
        XCTAssertTrue(waitForHittable(conversation))
        conversation.tap()

        let footer = app.staticTexts["chat-ai-disclaimer"]
        let composer = app.otherElements["chat-input-composer"].firstMatch
        let dictation = app.buttons["composer-dictation"]
        XCTAssertTrue(footer.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForHittable(dictation))
        XCTAssertTrue(composer.exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let originalBottom = composer.frame.maxY

        dictation.tap()
        let cancel = app.buttons["composer-cancel-dictation"]
        XCTAssertTrue(waitForHittable(cancel))
        XCTAssertTrue(footer.waitForNonExistence(timeout: 3))
        XCTAssertEqual(composer.frame.maxY, originalBottom, accuracy: 1)
        capture("compact-dictation-anchored")

        cancel.tap()
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForHittable(dictation))
        XCTAssertEqual(composer.frame.maxY, originalBottom, accuracy: 1)
    }

    func testComposerThinkingAppearsAboveKeyboardAndKeepsTheEditor() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--official-model-fixture"]; app.launch()
        let editor = app.textViews["chat-message-field"].firstMatch
        let thinking = app.buttons["composer-thinking"]
        let microphone = app.buttons["composer-dictation"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        if min(app.frame.width, app.frame.height) >= 600 {
            app.buttons["chat-history-toggle"].tap()
            XCTAssertTrue(app.buttons["sidebar-search"].waitForExistence(timeout: 4))
        }
        XCTAssertFalse(app.buttons["composer-live-voice"].exists)
        XCTAssertFalse(thinking.exists)
        XCTAssertTrue(microphone.isHittable)
        XCTAssertLessThanOrEqual(editor.frame.maxX, microphone.frame.minX + 1)
        XCTAssertFalse(app.buttons["chat-model-picker"].exists)
        capture("composer-compact")
        editor.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(waitForHittable(thinking))
        XCTAssertLessThan(editor.frame.maxY, microphone.frame.minY + 1)
        XCTAssertFalse(thinking.frame.intersects(microphone.frame))
        XCTAssertEqual(thinking.frame.midY, microphone.frame.midY, accuracy: 1)
        XCTAssertEqual(thinking.frame.height, microphone.frame.height, accuracy: 1)
        capture("composer-expanded")
        thinking.tap()
        for index in 0..<5 {
            let tick = app.buttons["thinking-step-" + String(index)]
            XCTAssertTrue(tick.waitForExistence(timeout: 4))
            tick.tap()
            let title = ["关闭", "轻度", "中", "高", "最高"][index]
            XCTAssertTrue(app.staticTexts[title].exists)
            capture("thinking-" + String(index))
        }
        app.buttons["dismiss-composer-thinking"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(app.buttons["thinking-step-4"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(thinking.waitForExistence(timeout: 3))
        XCTAssertEqual(thinking.value as? String, "最高")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.23)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 4))
        XCTAssertTrue(thinking.waitForNonExistence(timeout: 4))
    }

    func testReferenceReturningAccountUsesPassword() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login", "--recent-welcome-fixture"]; app.launch()
        let recent = app.buttons["recent-password-account"]
        XCTAssertTrue(recent.waitForExistence(timeout: 10))
        capture("welcome-recent")
        let page = app.scrollViews.firstMatch
        XCTAssertTrue(page.exists)
        XCTAssertEqual(recent.frame.midX, page.frame.midX, accuracy: 2)
        XCTAssertEqual(recent.frame.width, min(600, page.frame.width - 40), accuracy: 2)
        recent.tap()
        XCTAssertTrue(app.secureTextFields["密码"].waitForExistence(timeout: 3))
    }

    func testThinkingPreservesTheDraftAndKeyboard() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--official-model-fixture"]; app.launch()
        let editor = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("keep")
        app.buttons["composer-thinking"].tap()
        let light = app.buttons["thinking-step-1"]
        XCTAssertTrue(light.waitForExistence(timeout: 3))
        light.tap()
        app.buttons["dismiss-composer-thinking"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(light.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(editor.value as? String, "keep")
    }

    func testMemorySettingsAreSavedAndShownAgain() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--reset-language-fixture"]
        app.launch()
        app.buttons["打开聊天历史"].tap()
        app.buttons["sidebar-account"].tap()
        let memory = app.buttons["settings-memory"]
        XCTAssertTrue(memory.waitForExistence(timeout: 5))
        if !memory.isHittable { app.scrollViews.firstMatch.swipeUp() }
        memory.tap()
        XCTAssertTrue(app.navigationBars["记忆与偏好"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["memory-enabled"].value as? String, "1")

        let about = app.textViews["memory-about"].exists ? app.textViews["memory-about"] : app.textFields["memory-about"]
        about.tap(); about.typeText("iOS developer")
        let item = app.textViews["memory-new-item"].exists ? app.textViews["memory-new-item"] : app.textFields["memory-new-item"]
        item.tap(); item.typeText("Prefers Swift")
        app.buttons["添加"].tap()
        XCTAssertTrue(app.staticTexts["Prefers Swift"].waitForExistence(timeout: 3))
        attach("memory-settings")

        app.navigationBars["记忆与偏好"].buttons.firstMatch.tap()
        XCTAssertTrue(waitForHittable(memory))
        memory.tap()
        XCTAssertTrue(app.staticTexts["Prefers Swift"].waitForExistence(timeout: 5), "保存后再次打开仍在")
        let reopened = app.textViews["memory-about"].exists ? app.textViews["memory-about"] : app.textFields["memory-about"]
        XCTAssertEqual(reopened.value as? String, "iOS developer")
    }

    func testNotificationSettingsShowPermissionState() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        app.buttons["打开聊天历史"].tap()
        app.buttons["sidebar-account"].tap()
        let notifications = app.buttons["settings-notifications"]
        XCTAssertTrue(notifications.waitForExistence(timeout: 5))
        if !notifications.isHittable { app.scrollViews.firstMatch.swipeUp() }
        notifications.tap()
        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["settings-notification-status"].exists || app.otherElements["settings-notification-status"].exists)
        attach("notification-settings")
    }

    func testHolidayPromotionNoticeOpensPlansAndCanBeClosed() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--holiday-promotion", "--persistent-language-fixture", "--reset-language-fixture"]
        app.launch()
        let notice = app.otherElements["promotion-notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["免费 Pro 将在 20 小时后结束"].exists)
        attach("promotion-notice")
        app.buttons["promotion-notice-subscribe"].tap()
        XCTAssertTrue(app.buttons["subscription-offers-close"].waitForExistence(timeout: 5))
        app.buttons["subscription-offers-close"].tap()
        XCTAssertTrue(waitForHittable(app.buttons["promotion-notice-dismiss"]))
        app.buttons["promotion-notice-dismiss"].tap()
        XCTAssertTrue(notice.waitForNonExistence(timeout: 3))

        app.terminate(); app.launchArguments = ["--holiday-promotion", "--persistent-language-fixture"]; app.launch()
        XCTAssertTrue(app.buttons["chat-history-toggle"].waitForExistence(timeout: 10))
        XCTAssertFalse(notice.waitForExistence(timeout: 3), "关闭后同一活动不再提示")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    func testVoiceSettingsContainRecognitionAndReadout() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--dark"]; app.launch()
        app.buttons["打开聊天历史"].tap()
        app.buttons["sidebar-account"].tap()
        let voice = app.buttons["语音设置"]
        XCTAssertTrue(waitForHittable(voice))
        voice.tap()
        XCTAssertTrue(app.navigationBars["语音设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["语音识别"].exists)
        XCTAssertTrue(app.staticTexts["朗读"].exists)
        XCTAssertFalse(app.staticTexts["实时语音"].exists)
        XCTAssertFalse(app.buttons["settings-live-voice"].exists)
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
        let history = app.buttons["chat-history-toggle"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 10))
        XCTAssertEqual(automatic.value as? String, "已关闭")
        XCTAssertEqual(automatic.frame.midY, newChat.frame.midY, accuracy: 1)
        XCTAssertEqual(automatic.frame.width, newChat.frame.width, accuracy: 1)
        XCTAssertEqual(automatic.frame.maxX, newChat.frame.minX, accuracy: 1)
        XCTAssertEqual(automatic.frame.midY, history.frame.midY, accuracy: 1)
        XCTAssertEqual(automatic.frame.width, history.frame.width, accuracy: 0.5)
        XCTAssertEqual(automatic.frame.height, history.frame.height, accuracy: 0.5)
        let group = app.otherElements["chat-header-actions"].firstMatch
        XCTAssertTrue(group.exists)
        XCTAssertTrue(group.buttons["chat-auto-readout"].exists)
        XCTAssertTrue(group.buttons["chat-new-conversation"].exists)
        let outsideFrame = history.frame
        history.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let inside = app.buttons["sidebar-close"]
        XCTAssertTrue(waitForHittable(inside))
        XCTAssertEqual(outsideFrame.minY, inside.frame.minY, accuracy: 1)
        XCTAssertEqual(outsideFrame.width, inside.frame.width, accuracy: 0.5)
        XCTAssertEqual(outsideFrame.height, inside.frame.height, accuracy: 0.5)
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
        XCTAssertTrue(app.buttons["login-or-register"].waitForNonExistence(timeout: 4))
        capture("saved-session-automatically-recovered")
    }

    func testStartupShowsOnlyLogoThenNormalSignInWhenVerificationFails() {
        app.terminate()
        app.launchArguments = ["--offline-saved-login-fixture", "--dark"]
        app.launch()

        let logo = app.descendants(matching: .any)["startup-logo"].firstMatch
        XCTAssertTrue(logo.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["chat-welcome-title"].exists)
        XCTAssertFalse(app.staticTexts["正在恢复登录…"].exists)
        XCTAssertFalse(app.buttons["chat-history-toggle"].exists)
        XCTAssertFalse(app.buttons["login-or-register"].exists)

        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 15))
        XCTAssertFalse(logo.exists)
        XCTAssertFalse(app.staticTexts["登录尚未确认"].exists)
        XCTAssertFalse(app.buttons["重试恢复登录"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "temporary network failure")).firstMatch.exists)
        capture("normal-sign-in-after-failed-verification")
    }

    func testMainlandConsentOpensLoginOnlyAfterBothAgreements() {
        app.terminate()
        app.launchArguments = ["--mainland-geo-fixture", "--show-login", "--dark"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Covey 正在使用Cloudflare服务"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["login-or-register"].exists)
        app.buttons["下一页并不再提醒"].tap()

        XCTAssertTrue(app.staticTexts["Covey 中国大陆数据跨境传输协议"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["login-or-register"].exists)
        app.buttons["同意并继续"].tap()

        XCTAssertTrue(app.staticTexts["Covey 全球用户数据跨境传输协议"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["login-or-register"].exists)
        app.buttons["同意并继续"].tap()

        XCTAssertTrue(app.buttons["login-or-register"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["chat-history-toggle"].isHittable)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Covey")).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "特供版")).firstMatch.exists)
    }

    func testUnverifiedStartupOffersRelaunchWithoutOpeningChatOrLogin() {
        app.terminate()
        app.launchArguments = ["--unavailable-geo-fixture", "--dark"]
        app.launch()

        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertTrue(alert.staticTexts["我们遇到了一些错误，请稍后再试"].exists)
        alert.buttons["关闭"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["请检查网络连接，然后重新打开 Covey。"].exists)
        XCTAssertFalse(app.buttons["重试"].exists)
        XCTAssertFalse(app.buttons["chat-history-toggle"].exists)
        XCTAssertFalse(app.buttons["login-or-register"].exists)
        XCTAssertFalse(app.buttons["我是海外用户"].exists)
    }

    func testThirdPartyAIConsentPromptsEveryTimeUntilAllowed() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--ai-consent-fixture"]
        app.launch()

        let input = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(waitForHittable(input))
        XCTAssertFalse(app.staticTexts["ai-data-sharing-title"].exists)
        input.tap()
        input.typeText("Keep this draft")
        let send = app.buttons["发送消息"]
        send.tap()
        let alert = app.alerts["允许与第三方 AI 共享数据？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["不授权"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "Keep this draft")
        XCTAssertFalse(app.staticTexts["附件测试回答"].exists)

        XCTAssertTrue(waitForHittable(send))
        send.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 6))
        alert.buttons["允许共享"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "Keep this draft")
        send.tap()
        XCTAssertTrue(app.staticTexts["附件测试回答"].waitForExistence(timeout: 6))
    }

    func testSettingsConsentPageCanGrantAndWithdrawAuthorization() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--ai-consent-fixture"]
        app.launch()
        openSettingsPanelForPrivacyTests()

        let sharing = app.buttons["settings-ai-data-sharing"]
        let settings = app.scrollViews.containing(.button, identifier: "settings-ai-data-sharing").firstMatch
        for _ in 0..<4 where !sharing.isHittable { settings.swipeUp() }
        XCTAssertTrue(waitForHittable(sharing))
        XCTAssertFalse(app.buttons["撤回第三方 AI 授权"].exists)
        sharing.tap()

        let title = app.staticTexts["ai-data-sharing-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertFalse(sharing.isHittable)
        XCTAssertTrue(app.staticTexts["DeepSeek"].exists)
        capture("settings-fullscreen-ai-consent")
        app.buttons["ai-data-sharing-allow"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForHittable(sharing))
        sharing.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.buttons["ai-data-sharing-decline"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitForHittable(sharing))
        let closeSettings = app.buttons["panel-close"]
        XCTAssertTrue(waitForHittable(closeSettings))
        closeSettings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(closeSettings.waitForNonExistence(timeout: 5))
        let overlay = app.buttons["chat-history-dismiss"]
        if overlay.exists { overlay.tap() }
        let input = app.textViews["chat-message-field"].firstMatch
        XCTAssertTrue(waitForHittable(input))
        input.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        input.typeText("Request after revocation")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.alerts["允许与第三方 AI 共享数据？"].waitForExistence(timeout: 6))
    }

    func testSettingsDeviceManagementShowsCurrentAndOtherSessions() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--device-settings-fixture"]
        app.launch()
        openSettingsPanelForPrivacyTests()
        XCTAssertFalse(app.buttons["消息中心"].exists)
        XCTAssertFalse(app.buttons["同步与草稿"].exists)

        app.buttons["settings-devices"].tap()
        let other = app.buttons["device-session-fixture-mac"]
        XCTAssertTrue(other.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["此设备"].exists)
        XCTAssertTrue(app.staticTexts["其他设备"].exists)
        capture("settings-fullscreen-devices")
        other.tap()
        let confirmation = app.alerts["退出此设备？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 4))
        confirmation.buttons["退出登录"].tap()
        XCTAssertTrue(other.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["没有其他登录设备"].exists)
        XCTAssertTrue(app.buttons["device-logout-all"].exists)
    }

    private func openSettingsPanelForPrivacyTests() {
        let history = app.buttons["打开聊天历史"]
        XCTAssertTrue(waitForHittable(history))
        history.tap()
        let profile = app.buttons["sidebar-account"]
        XCTAssertTrue(waitForHittable(profile))
        profile.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["panel-close"].isHittable)
        capture("settings-overview")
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
        XCTAssertFalse(app.staticTexts["reply-token-usage"].exists)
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
        let toolbar = app.otherElements["reply-action-toolbar"].firstMatch
        XCTAssertTrue(toolbar.exists)
        let copy = toolbar.buttons["复制回答"]
        let nextVersion = toolbar.buttons["下一个回答"]
        XCTAssertTrue(copy.isHittable)
        let copyFrame = copy.frame
        let versionFrame = nextVersion.frame
        toolbar.swipeLeft()
        XCTAssertEqual(copy.frame.minX, copyFrame.minX, accuracy: 1)
        XCTAssertEqual(nextVersion.frame.minX, versionFrame.minX, accuracy: 1)
        XCTAssertTrue(copy.isHittable)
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
        let historySearch = app.buttons["sidebar-search"]
        XCTAssertTrue(waitForHittable(historySearch))
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 3.0)
        print("LONG_CHAT_SIDEBAR_OPEN_SECONDS", elapsed)
        XCTAssertGreaterThan(historySearch.frame.midY, app.buttons["chat-history-toggle"].frame.midY)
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
            XCTAssertTrue(waitForHittable(app.buttons["sidebar-search"]))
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
        app.launchArguments = []; app.launch()
        let footer = app.staticTexts["chat-ai-disclaimer"]
        let history = app.buttons["打开聊天历史"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertFalse(footer.exists)
        history.tap()
        app.buttons.matching(NSPredicate(format: "label == %@", "布局测试对话 1")).firstMatch.tap()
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
        let actions = app.otherElements["chat-header-actions"]
        actions.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -16, dy: 0)).tap()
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
        XCTAssertFalse(app.buttons["google-sign-in"].exists)
        XCTAssertFalse(app.buttons["github-sign-in"].exists)
        XCTAssertFalse(app.buttons["guest-skip"].exists)
        capture("tora-welcome")
        openEmailForm("signup@fixture.invalid") { [self] in
            XCTAssertTrue(app.buttons["google-sign-in"].exists)
            XCTAssertTrue(app.buttons["github-sign-in"].exists)
            capture("tora-sign-in-methods")
        }
        let username = app.textFields["registration-username"]
        XCTAssertTrue(username.waitForExistence(timeout: 4))
        app.buttons["显示密码"].tap()
        let password = app.textFields["新密码"]
        password.tap()
        password.typeText("fixturepassword")
        XCTAssertEqual(password.value as? String, "fixturepassword")
        let sendCode = app.buttons["获取验证码"]
        XCTAssertFalse(sendCode.isEnabled)
        username.tap()
        username.typeText("newtorauser")
        XCTAssertEqual(username.value as? String, "newtorauser")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: sendCode)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 3), .completed)
        capture("native-signup-username")
        app.terminate(); app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap(); app.buttons["sidebar-account"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "账号管理")).firstMatch.tap()
        let link = app.buttons["apple-link-account"]
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        XCTAssertEqual(link.label, "绑定Apple账户")
        capture("native-apple-account-link-entry")
    }

    func testOwnMessageContextMenuOffersCopyEditSelectionAndPromptSharing() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = []; app.launch()
        app.buttons["打开聊天历史"].tap(); app.buttons["布局测试对话 1"].tap()
        let message = app.staticTexts["你：如何让展开态聊天更舒适？"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 3)); message.press(forDuration: 1)
        XCTAssertTrue(messageMenuItem("编辑").waitForExistence(timeout: 3))
        XCTAssertTrue(messageMenuItem("复制").exists)
        XCTAssertTrue(messageMenuItem("选择文本").exists)
        XCTAssertTrue(messageMenuItem("分享提示").exists)
        capture("own-message-context-menu")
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
        messageMenuItem("编辑").tap()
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
        message.press(forDuration: 1); messageMenuItem("编辑").tap()
        XCTAssertEqual(editor.value as? String, "如何让展开态聊天更舒适？")
        app.buttons["取消修改"].tap()
        XCTAssertEqual(editor.value as? String, "保留的未发送草稿")
        XCTAssertFalse(app.otherElements["user-message-edit-header"].exists)
        capture("inline-edit-cancel-keeps-unsent-draft")
    }

    func testAnswerContinuesWhileTheAppIsInTheBackground() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--generation-lifecycle-fixture", "--background-reply-fixture"]
        app.launch()
        let editor = app.textViews["chat-message-field"]
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { editor.tap() }
        editor.typeText("测试后台回答")
        app.buttons["发送消息"].tap()
        XCTAssertTrue(app.staticTexts["回答已开始。"].waitForExistence(timeout: 6))
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        let answer = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "后台已继续回答。")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 6))
    }

    func testSendingMovesTheMessageAboveTheReplyAndDismissesKeyboard() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--empty-history", "--generation-lifecycle-fixture"]; app.launch()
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
        app.buttons["打开聊天历史"].tap(); app.buttons["sidebar-account"].tap()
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
        app.buttons["sidebar-account"].tap(); XCTAssertFalse(app.buttons["AI浏览器"].exists)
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
        let sharedFile = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Covey-image")).firstMatch
        XCTAssertTrue(sharedFile.waitForExistence(timeout: 20))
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
        answer.press(forDuration: 1)
        let selection = app.textViews["user-message-selectable-text"]
        XCTAssertTrue(messageMenuItem("选择文本").waitForExistence(timeout: 3))
        XCTAssertTrue(messageMenuItem("复制").exists)
        XCTAssertTrue(messageMenuItem("重新生成").exists)
        XCTAssertGreaterThan(messageMenuItem("选择文本").frame.minY, messageMenuItem("复制").frame.minY + 30)
        XCTAssertGreaterThan(messageMenuItem("重新生成").frame.minY, messageMenuItem("选择文本").frame.minY + 30)
        XCTAssertFalse(selection.exists)
        XCTAssertTrue(messageMenuItem("分享").exists)
        capture("reply-native-context-menu")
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

    func testQQLoginShowsProviderPrivacyBeforeAuthorization() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login", "--dark"]
        app.launch()
        let entry = app.buttons["login-or-register"]
        XCTAssertTrue(waitForHittable(entry))
        entry.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        let qq = app.buttons["qq-sign-in"]
        XCTAssertTrue(qq.waitForExistence(timeout: 6))
        if !qq.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(waitForHittable(qq))
        qq.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).tap()
        let privacy = app.descendants(matching: .any)["agreement-qq-privacy"].firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["同意并继续"].isHittable)
        capture("qq-privacy-consent")
        app.buttons["取消"].tap()
        XCTAssertTrue(waitForHittable(qq))
        capture("qq-login-entry")
    }

    func testLoginAgreementShowsBothDocumentsAndActions() {
        app.terminate(); XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--show-login"]; app.launch()
        let apple = app.buttons["apple-sign-in"]
        XCTAssertTrue(waitForHittable(apple))
        apple.tap()
        let terms = app.descendants(matching: .any)["agreement-terms"].firstMatch
        let privacy = app.descendants(matching: .any)["agreement-privacy"].firstMatch
        XCTAssertTrue(waitForHittable(terms))
        XCTAssertTrue(privacy.isHittable)
        XCTAssertEqual(terms.frame.minX, privacy.frame.minX, accuracy: 1)
        XCTAssertGreaterThan(privacy.frame.midY, terms.frame.midY)
        XCTAssertTrue(app.buttons["同意并继续"].isHittable)
        XCTAssertTrue(app.buttons["取消"].isHittable)
        capture("login-agreement")
        app.buttons["取消"].tap()
        XCTAssertTrue(waitForHittable(apple))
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
        XCTAssertTrue(app.buttons["sidebar-search"].isHittable)
        app.buttons["语音输入"].tap()
        let hold = app.buttons["按住说话"]
        XCTAssertTrue(hold.waitForExistence(timeout: 3))
        capture("expanded-hold-voice-mode")
        hold.press(forDuration: 4)
        XCTAssertTrue(app.staticTexts["你：语音手势测试"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sidebar-search"].isHittable)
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
        app.buttons["sidebar-search"].tap()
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
        app.buttons["sidebar-account"].tap()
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
        app.buttons["sidebar-account"].tap()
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
        app.buttons["sidebar-account"].tap()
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
        app.buttons["sidebar-account"].tap()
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
        // Duo's outer screen can remain the "main" screen while the app is on its inner screen.
        let viewport = app.frame.size
        let targetRatio = max(viewport.width, viewport.height) / max(1, min(viewport.width, viewport.height))
        func ratioError(_ shot: XCUIScreenshot) -> CGFloat {
            let size = shot.image.size
            return abs(max(size.width, size.height) / max(1, min(size.width, size.height)) - targetRatio)
        }
        let screenshot: XCUIScreenshot
        if let captureScreen, abs(captureAspect - targetRatio) < 0.001 {
            screenshot = captureScreen.screenshot()
        } else {
            let candidates = XCUIScreen.screens.map { ($0, $0.screenshot()) }
            let closest = candidates.min { ratioError($0.1) < ratioError($1.1) }
            captureAspect = targetRatio
            captureScreen = closest?.0
            screenshot = closest?.1 ?? app.screenshot()
        }
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
