import CoreSpotlight
import SwiftUI
import ImagePlayground
import UIKit
import UserNotifications
import Darwin

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var push = PushNotifications.shared
    @ObservedObject private var updateGate = AppUpdateGate.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground
    @ObservedObject private var intentRouter = AppleIntentRouter.shared
    @State private var presentation = AppPresentationState()
    @State private var sidebar = AppSidebarState()
    @State private var sidebarSearch: SidebarSearchOrigin?
    @State private var pendingDuoEvent = false
    @State private var pendingSubscription = false
    @State private var pendingSearchItem: String?
    @State private var pendingConversationLink: UUID?
    @State private var receivingShare = false
    @State private var historyNavigationBusy = false
    @State private var windowGeometry: AppWindowGeometry?
    @State private var voiceCancelling: Bool?
    @State private var composerBottomInset = CoveyLayout.composerBottomInset
    @State private var sidebarSettleRequest = UUID()
    @State private var sidebarTransitioning = false
    @StateObject private var chatScroll = ChatScrollController()

    private var loginVisible: Bool {
        !model.isBootstrapping && model.regionConsentPage == nil && !model.networkRegionUnverified
            && (model.requiresAuthentication || model.sheet == .login)
    }
    private var contentDirection: LayoutDirection { model.language.isRTL ? .rightToLeft : .leftToRight }

    private func directionalClearance(_ physical: AppHeaderClearance?) -> AppHeaderClearance {
        guard let physical else { return AppHeaderClearance() }
        guard contentDirection == .rightToLeft else { return physical }
        return AppHeaderClearance(leading: physical.trailing, trailing: physical.leading)
    }

    private var duoLogin: Bool { Self.isDuoHardware || windowGeometry?.hasDisplayFold == true }
    private static let isDuoHardware: Bool = {
        #if targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
        #else
        var hardware = utsname()
        guard uname(&hardware) == 0 else { return false }
        return withUnsafeBytes(of: hardware.machine) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) == "iPhone19,4"
        }
        #endif
    }()

    var body: some View {
        ZStack {
            CoveyColor.paper.ignoresSafeArea()
            Group {
                if model.isBootstrapping {
                    CoveyMark(size: 58)
                        .foregroundStyle(CoveyColor.ink)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Covey")
                        .accessibilityIdentifier("startup-logo")
                } else if let page = model.regionConsentPage {
                    RegionConsentView(page: page)
                        .id(page)
                        .accessibilityAddTraits(.isModal)
                } else if model.networkRegionUnverified {
                    NetworkRegionVerificationView()
                } else if loginVisible && !model.isAuthenticated {
                    Color.clear.accessibilityHidden(true)
                } else {
                    chatViewport
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if loginVisible { authenticationViewport }
        }
        .ignoresSafeArea(.container, edges: loginVisible && duoLogin ? .all : [])
        .statusBarHidden(loginVisible && duoLogin)
        .persistentSystemOverlays(loginVisible && duoLogin ? .hidden : .automatic)
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            pendingSearchItem = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
            openPendingSearchItem()
        }
        .onOpenURL { url in
            if AppLink.opensSubscription(url) { pendingSubscription = true; return }
            if let id = AppLink.conversation(url) { pendingConversationLink = id; openPendingSearchItem(); return }
            if SharedInbox.id(from: url) != nil { Task { await receiveSharedItems() }; return }
            guard url.absoluteString == "cognitic-tora://event/iphone-duo" else { return }
            pendingDuoEvent = true
        }

        .coveyFeedback(isActive: !model.isBootstrapping && model.regionConsentPage == nil && !model.networkRegionUnverified && model.sheet?.isModalSheet != true)
        .background {
            CoveyErrorAlertPresenter(model: model)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .coveyAIConsentAlert(isActive: model.sheet?.isModalSheet != true)
        .coveyReviewPrompt(model: model)
        .background {
            KeyboardDismissRegion()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            WindowGeometryReader { snapshot in
                if windowGeometry != snapshot { windowGeometry = snapshot }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .task(id: model.owner + String(model.canUseAccount)) {
            guard model.canUseAccount else { return }
            model.restoreCloudPreference()
            async let devices: Void = model.registerDevice(name: UIDevice.current.model)
            await model.refreshMobileFeatures()
            await devices
            while !Task.isCancelled, model.canUseAccount {
                await model.refreshPromotionNotice()
                await model.synchronizeCloud()
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
        .task(id: model.owner + String(model.canUseAccount) + (push.registrationToken ?? "-")) {
            guard model.canUseAccount, let token = push.registrationToken else { return }
            await model.registerDevice(name: UIDevice.current.model, pushToken: token, pushEnvironment: PushNotifications.environment)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await push.refresh() } }
        }
        // Forced update: checked at launch and on every return to the foreground.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await updateGate.check(serviceBases: AppUpdateGate.serviceBases(active: model.activeServiceURL))
        }
        .background {
            AppUpdateWindowAnchor(requirement: updateGate.requirement)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .task(id: model.speechInputProvider.rawValue + model.speechLocale) {
            guard model.speechInputProvider == .onDevice else { model.localSpeechReady = false; return }
            await NativeSpeechAssets.shared.prepare(locale: model.speechLocale)
            model.localSpeechReady = NativeSpeechAssets.shared.readyLocale == model.speechLocale
        }
        .onChange(of: loginVisible) { _, visible in
            if visible {
                resetSidebar()
                intentRouter.request = nil
            }
        }
        .onChange(of: model.requiresAuthentication) { _, required in
            if required && model.sheet != .login { model.sheet = .login }
        }
        .onChange(of: model.owner) { _, _ in sidebarSearch = nil; resetSidebar() }
        .onChange(of: model.canUseAccount) { _, available in
            if !available { sidebarSearch = nil; resetSidebar() }
        }
        .task {
            await restoreLoginWhenAvailable()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            Task { await restoreLoginWhenAvailable() }
        }
        .task(id: LoginRecoveryTrigger(identity: model.identityGeneration, active: scenePhase == .active)) {
            guard scenePhase == .active else { return }
            var delay = 1.0
            while !Task.isCancelled {
                if !model.isBootstrapping, model.account != nil, !model.sessionVerified, !model.isSigningOut {
                    await model.refreshAccount()
                    delay = min(30, delay * 2)
                } else { delay = model.isBootstrapping ? 1 : 30 }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
        .task { await AppStoreSubscriptions.shared.observeTransactions(model: model) }
        // Live account events, so a ban takes effect while the app is open.
        .task(id: LoginRecoveryTrigger(identity: model.identityGeneration, active: scenePhase == .active && model.canUseAccount)) {
            guard scenePhase == .active, model.canUseAccount else { return }
            await model.watchAccountEvents()
        }
        .task(id: LoginRecoveryTrigger(identity: model.identityGeneration, active: scenePhase == .active && model.canUseAccount)) {
            guard scenePhase == .active, model.canUseAccount else { return }
            await AppStoreSubscriptions.shared.reconcile(model: model)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.refreshAppleIntelligence()
                guard !Task.isCancelled else { return }
                model.supportsWritingTools = UIWritingToolsCoordinator.isWritingToolsAvailable
                model.supportsImageGeneration = supportsImagePlayground
                CoveyAppleShortcuts.updateAppShortcutParameters()
                await handleAppleIntent()
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
            }
        }
        .onChange(of: supportsImagePlayground, initial: true) { _, supported in model.supportsImageGeneration = supported }
        .onChange(of: intentRouter.request?.id) { _, _ in Task { await handleAppleIntent() } }
        .onChange(of: model.canUseAccount) { _, ready in
            if ready { openPendingSearchItem(); Task { await handleAppleIntent(); await receiveSharedItems() } }
        }
        .onChange(of: model.isGenerating) { _, generating in if !generating { Task { await receiveSharedItems() } } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                sidebar.cancelDrag()
                sidebarSettleRequest = UUID()

                sidebarTransitioning = false; chatScroll.cancelWidthReflow()
                model.pauseAppleIntelligence()
            } else if phase == .active {
                Task { await receiveSharedItems() }
                if model.isBootstrapping { Task { await restoreLoginWhenAvailable() } }
                else if model.account != nil && !model.isSigningOut { Task { await model.refreshAccount() } }
            }
        }
    }

    private var authenticationViewport: some View {
        GeometryReader { geometry in
            let layout = AppWindowLayout(width: Double(geometry.size.width),
                                         compactHeight: verticalSizeClass == .compact,
                                         accessibilityText: dynamicTypeSize.isAccessibilitySize)
            let closedDuo = Self.isDuoHardware && windowGeometry?.hasDisplayFold == false
            AuthenticationView(closedDuo: closedDuo, hidesDuoChrome: duoLogin)
            .environment(\.appWindowLayout, layout)
            .environment(\.layoutDirection, contentDirection)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(CoveyColor.paper.ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }

    private var chatViewport: some View {
        GeometryReader { safeViewport in
            let topInset = max(safeViewport.safeAreaInsets.top, CGFloat(windowGeometry?.topInset ?? 0))
            chatCanvas(topInset: topInset)
                .ignoresSafeArea(.container, edges: windowGeometry?.isExpandedPhone == true ? [.top, .horizontal] : .top)
        }
        .background(CoveyColor.chatCanvas.ignoresSafeArea())
    }

    private func chatCanvas(topInset: CGFloat) -> some View {
        GeometryReader { geometry in
            let expandedPhone = windowGeometry?.isExpandedPhone == true
            let canvasWidth = Double(geometry.size.width)
            let layout = AppWindowLayout(
                width: canvasWidth,
                compactHeight: verticalSizeClass == .compact,
                accessibilityText: dynamicTypeSize.isAccessibilitySize,
                expandedHandset: expandedPhone,
                headerTrailingInset: windowGeometry?.headerTrailingInset ?? 0
            )
            let modalVisible = model.sheet?.isModalSheet == true || sidebarSearch != nil
            let historyBusy = sidebar.isOpen && historyNavigationBusy
            let canOpenDuoEvent = pendingDuoEvent && model.canUseAccount && !model.isBootstrapping
                && !loginVisible && !modalVisible && !historyBusy
            // Same wait as the Duo event: start-up and sign-in done, no other panel open.
            let canOpenSubscription = pendingSubscription && model.canUseAccount && !model.isBootstrapping
                && !loginVisible && !modalVisible
            let bottomExtension: CGFloat = geometry.safeAreaInsets.bottom > 60 ? 0 : min(12, max(0, geometry.safeAreaInsets.bottom - 8))
            let columnHeight = geometry.size.height + bottomExtension
            let motionRequest = sidebarSettleRequest
            let historyContent = SessionsView(
                        onClose: { setHistoryOpen(false, in: layout) },
                        onSearch: { origin in sidebarSearch = origin },
                        onNavigationBusyChange: { historyNavigationBusy = $0 },
                        isActive: sidebar.isOpen && sidebar.dragProgress == nil && model.canUseAccount && !loginVisible && !modalVisible,
                        footerBottomInset: composerBottomInset,
                        contentClearance: directionalClearance(windowGeometry?.horizontalClearance(
                            columnStart: 0, columnWidth: layout.historyWidth)),
                        headerClearance: directionalClearance(windowGeometry?.headerClearance(
                            columnStart: 0, columnWidth: layout.historyWidth))
                    )
            SidebarMotion(progress: sidebar.progress, isDragging: sidebar.dragProgress != nil,
                          isTransitioning: sidebarTransitioning, reduceMotion: reduceMotion,
                          maximumFrameRate: chatScroll.maximumFrameRate,
                          onSettled: {
                              guard sidebarSettleRequest == motionRequest, sidebar.dragProgress == nil else { return }
                              sidebarTransitioning = false
                              chatScroll.finishWidthReflow(at: CGFloat(layout.chatWidth(historyProgress: sidebar.progress)))
                          }) { progress in
                let textWidth = CGFloat(layout.chatWidth(historyProgress: progress))
                let overlayHistory = !layout.usesDockedSidebar && progress > 0
                let visible = progress > 0.001
                let chatStart = layout.chatOffset(historyProgress: progress)
                let chatWidth = layout.chatWidth(historyProgress: progress)
                let chatClearance = directionalClearance(windowGeometry?.headerClearance(
                    columnStart: chatStart, columnWidth: chatWidth))
                let contentClearance = directionalClearance(windowGeometry?.horizontalClearance(
                    columnStart: chatStart, columnWidth: chatWidth))

                ZStack(alignment: .topLeading) {
                    historyContent
                    .environment(\.layoutDirection, contentDirection)
                    .padding(.top, topInset)
                    .frame(width: CGFloat(layout.historyWidth), height: columnHeight)
                    .background(CoveyColor.paper.ignoresSafeArea())
                    .clipped()
                    .offset(x: -CGFloat(layout.historyWidth * (1 - progress)))
                    .allowsHitTesting(sidebar.isOpen && sidebar.dragProgress == nil && model.canUseAccount && !loginVisible && !modalVisible)
                    .accessibilityHidden(!sidebar.isOpen || loginVisible || modalVisible || !model.isAuthenticated)
                    .accessibilityAddTraits(overlayHistory ? .isModal : [])

                    Rectangle()
                        .fill(CoveyColor.line.opacity(0.6))
                        .frame(width: 1, height: columnHeight)
                        .offset(x: CGFloat(layout.dockedSidebarWidth * progress))
                        .opacity(layout.usesDockedSidebar ? progress : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                    ChatView(
                        onToggleHistory: { setHistoryOpen(!sidebar.isOpen, in: layout) },
                        usesOverlayHistory: !layout.usesDockedSidebar,
                        showsHistoryToggle: !(layout.expandedHandset && layout.usesDockedSidebar && sidebar.isOpen),
                        historyToggleLabel: sidebar.isOpen ? L10n.text("收起历史侧栏") : L10n.text("打开聊天历史"),
                        sidebarInteractionActive: sidebar.dragProgress != nil,
                        interactionAllowed: !overlayHistory && model.canUseAccount && !loginVisible && !modalVisible,
                        headerClearance: chatClearance,
                        contentClearance: contentClearance,
                        topSystemInset: topInset,
                        messageLayoutWidth: textWidth,
                        layoutTransitionActive: sidebarTransitioning,
                        onComposerBottomInsetChange: { composerBottomInset = $0 },
                        scrollController: chatScroll
                    )
                    .environment(\.layoutDirection, contentDirection)
                    .frame(width: CGFloat(layout.chatWidth(historyProgress: progress)), height: columnHeight)
                    .disabled(historyBusy || !model.canUseAccount || loginVisible || modalVisible || sidebar.dragProgress != nil)
                    .allowsHitTesting(!overlayHistory && model.canUseAccount && !loginVisible)
                    .overlay {
                        if overlayHistory {
                            Button { setHistoryOpen(false, in: layout) } label: {
                                CoveyColor.sheet.opacity(0.35 * progress)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(historyBusy)
                            .accessibilityLabel(L10n.text("关闭聊天历史"))
                            .accessibilityIdentifier("chat-history-dismiss")
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: overlayHistory ? 30 * progress : 0, style: .continuous))
                    .shadow(color: .black.opacity(overlayHistory ? 0.2 * progress : 0), radius: 24, x: -4)
                    .offset(x: CGFloat(layout.chatOffset(historyProgress: progress)))
                    .accessibilityHidden(overlayHistory || loginVisible || modalVisible
                        || (!model.isAuthenticated && !model.isBootstrapping))

                }
                .frame(width: CGFloat(canvasWidth), height: geometry.size.height, alignment: .topLeading)
                .overlay(alignment: .bottomLeading) {
                    if let voiceCancelling {
                        ZStack {
                            CoveyColor.voiceRecording
                            if voiceCancelling { Color.red.opacity(0.3) }
                        }
                        .frame(width: CGFloat(layout.chatWidth(historyProgress: progress)), height: geometry.safeAreaInsets.bottom)
                        .offset(x: CGFloat(layout.chatOffset(historyProgress: progress)), y: geometry.safeAreaInsets.bottom)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
            }
            .onPreferenceChange(VoiceRecordingAppearanceKey.self) { voiceCancelling = $0 }
            .coordinateSpace(name: "appCanvas")
            .contentShape(Rectangle())
            .gesture(SidebarPanGesture(
                layout: layout,
                isOpen: sidebar.isOpen,
                isEnabled: model.canUseAccount && !model.isVoiceBusy && !historyBusy && !loginVisible && !modalVisible,
                onChange: { x in
                    sidebarSettleRequest = UUID()
                    beginSidebarMotion(in: layout)
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        sidebar.updateDrag(translation: x, width: layout.historyWidth)
                    }
                },
                onEnd: { x, predicted in
                    setHistoryOpen(SidebarDragPolicy.shouldOpen(initiallyOpen: sidebar.isOpen,
                        translation: x, predictedTranslation: predicted, width: layout.historyWidth), in: layout)
                },
                onCancel: { setHistoryOpen(sidebar.isOpen, in: layout) }
            ))
            .environment(\.appWindowLayout, layout)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: loginVisible)
            .task(id: canOpenSubscription) {
                guard canOpenSubscription, !Task.isCancelled else { return }
                pendingSubscription = false
                model.sheet = .subscription
            }
            .task(id: canOpenDuoEvent) {
                guard canOpenDuoEvent, !Task.isCancelled else { return }
                setHistoryOpen(true, in: layout)
                pendingDuoEvent = false
            }
            .onChange(of: layout) { previous, next in
                sidebar.cancelDrag()
                if previous.usesDockedSidebar != next.usesDockedSidebar {
                    if !next.usesDockedSidebar { sidebar.setOpen(false) }
                    clearTransientHistory()
                }
                sidebarSettleRequest = UUID()

                sidebarTransitioning = false; chatScroll.cancelWidthReflow()
            }
            .onChange(of: model.sheet) { previous, destination in
                let resolved = presentation.transition(from: previous, to: destination)
                if resolved != destination { model.sheet = resolved }
                if resolved == .history {
                    setHistoryOpen(true, in: layout)
                } else if destination == nil && previous == .history && !layout.usesDockedSidebar {
                    setHistoryOpen(false, in: layout, afterNavigation: true)
                }
            }
            .fullScreenCover(item: modalBinding) { sheet in
                SheetHost(sheet: sheet)
                    .environmentObject(model)
                    .environment(\.workspaceSidebarAvailable, true)
                    .environment(\.appWindowLayout, layout)
                    .environment(\.layoutDirection, contentDirection)
            }
            .fullScreenCover(item: $sidebarSearch, onDismiss: model.finishSidebarSearchNavigation) { origin in
                SidebarSearchView(origin: origin, close: { sidebarSearch = nil }, openedConversation: {
                    sidebarSearch = nil
                    if !layout.usesDockedSidebar { setHistoryOpen(false, in: layout, afterNavigation: true) }
                })
                .workspaceSidebar()
                .environmentObject(model)
                .environment(\.workspaceSidebarAvailable, true)
                .environment(\.appWindowLayout, layout)
                .environment(\.layoutDirection, contentDirection)
                .id(model.owner)
            }
            .environment(\.workspaceSidebarAvailable, true)
        }
    }

    @MainActor
    private func restoreLoginWhenAvailable() async {
        // Do not mistake a locked device's unavailable Keychain for a missing login.
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        intentRouter.bind(model)
        await model.bootstrap()
        if model.requiresAuthentication { model.sheet = .login }
        await handleAppleIntent()
    }

    private var modalBinding: Binding<AppSheet?> {
        let presented = presentation.modal(for: model.sheet)
        return Binding {
            guard model.isAuthenticated else { return nil }
            return presentation.modal(for: model.sheet)
        } set: { destination in
            if let destination {
                guard model.sheet == presented, model.isAuthenticated else { return }
                model.sheet = destination
            } else {
                let resolved = presentation.dismissing(presented, current: model.sheet)
                if resolved != model.sheet { model.sheet = resolved }
            }
        }
    }

    private func setHistoryOpen(_ open: Bool, in layout: AppWindowLayout, afterNavigation: Bool = false) {
        guard model.canUseAccount, afterNavigation || !sidebar.isOpen || !historyNavigationBusy else { return }
        let changed = sidebar.isOpen != open
        guard sidebar.isOpen != open || sidebar.dragProgress != nil else { return }
        sidebarSettleRequest = UUID()
        beginSidebarMotion(in: layout)
        sidebar.setOpen(open)
        if layout.usesDockedSidebar || !open { clearTransientHistory() }
        else { model.sheet = .history }
        if changed { CoveyHaptics.selection() }
    }

    private func beginSidebarMotion(in layout: AppWindowLayout) {
        sidebarTransitioning = true
        if layout.usesDockedSidebar { chatScroll.beginWidthReflow() }
    }

    private func clearTransientHistory() {
        let resolved = presentation.clearTransientHistory(current: model.sheet)
        if resolved != model.sheet { model.sheet = resolved }
    }

    private func resetSidebar() {
        sidebar.setOpen(false)
        sidebarSettleRequest = UUID()
        sidebarTransitioning = false
        historyNavigationBusy = false
        chatScroll.cancelWidthReflow()
        clearTransientHistory()
    }

    /// A system search result opens its conversation once start-up and sign-in are done,
    /// and only when it belongs to the person signed in now.
    private func openPendingSearchItem() {
        guard !model.isBootstrapping, model.canUseAccount else { return }
        if let id = pendingConversationLink {
            // From the Live Activity: the conversation is looked up for the signed-in person only.
            pendingConversationLink = nil
            intentRouter.enqueue(.open(id), owner: model.owner, requiresAppleIntelligence: false)
        }
        guard let identifier = pendingSearchItem else { return }
        pendingSearchItem = nil
        guard let id = SystemSearch.conversation(from: identifier, scope: ChatPreferences.scope(model.owner)) else { return }
        intentRouter.enqueue(.open(id), owner: model.owner, requiresAppleIntelligence: false)
    }

    /// Picks up what the share extension left in the App Group whenever Covey becomes active.
    /// Only the newest share becomes a draft.
    private func receiveSharedItems() async {
        guard let root = SharedInbox.defaultRoot, !receivingShare, !model.isBootstrapping, model.canUseAccount,
              !loginVisible, !model.isGenerating else { return }
        let items = SharedInbox.pending(root: root)
        guard let newest = items.last else { return }
        receivingShare = true
        defer { receivingShare = false }
        for older in items.dropLast() { SharedInbox.remove(older.id, root: root) }
        UNUserNotificationCenter.current().removeDeliveredNotifications(
            withIdentifiers: items.map { SharedInbox.notificationIdentifier(for: $0.id) })
        await SharedInboxReceiver.receive(newest, root: root, model: model)
    }

    private func handleAppleIntent() async {
        if loginVisible || (!model.isBootstrapping && model.requiresAuthentication) {
            intentRouter.request = nil
            return
        }
        guard let request = intentRouter.request, !model.isBootstrapping, model.canUseAccount,
              !request.requiresAppleIntelligence || model.appleCapabilities.localModel else { return }
        intentRouter.request = nil
        guard Date().timeIntervalSince(request.createdAt) < 60,
              request.owner == nil || request.owner == model.owner else { return }
        switch request.action {
        case .newConversation: await model.newConversation()
        case .draft(let text):
            await model.newConversation()
            guard model.canUseAccount, request.owner == nil || request.owner == model.owner else { return }
            model.draft = text
        case .open(let id): await model.openConversation(id)
        }
    }
}

private struct LoginRecoveryTrigger: Equatable {
    let identity: Int
    let active: Bool
}

private struct NetworkRegionVerificationView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                CoveyMark(size: 44).foregroundStyle(CoveyColor.brand)
                Text(L10n.text("请检查网络连接，然后重新打开 Covey。"))
                    .foregroundStyle(CoveyColor.stone)
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .accessibilityIdentifier("network-region-verification")
        .accessibilityAddTraits(.isModal)
        .task { model.showError() }
    }
}

private struct RegionConsentView: View {
    @EnvironmentObject private var model: AppModel
    let page: RegionConsentPage

    private var title: String {
        switch page {
        case .cloudflareNotice: L10n.text("Covey 正在使用Cloudflare服务")
        case .mainlandTransfer: L10n.text("Covey 中国大陆数据跨境传输协议")
        case .globalTransfer: L10n.text("Covey 全球用户数据跨境传输协议")
        case .declined: L10n.text("已拒绝数据跨境传输")
        }
    }

    private var detail: String {
        switch page {
        case .cloudflareNotice: L10n.text("根据你当前地区的相关法律法规，我们不得在您的地区提供服务。为保障您在当前地区的访问体验，我们将为您切换到 Cloudflare 节点，节点数据与我们的数据库互通，以获得更快的访问体验。请注意，切换到 Cloudflare 节点并不意味着 Covey 在你的地区是受支持的。")
        case .mainlandTransfer: L10n.text("我们的系统检测到您当前地区位于中国大陆地区，当您位于中国大陆地区时，我们需要您同意我们将您的账号数据上传至 Cognitic 的海外数据库，请放心，您的信息将保密，不会用于其它途径。")
        case .globalTransfer: L10n.text("我们检测到您位于新加坡以外的地区进行访问 Covey，为了用户的数据安全，我们特此通知您，您的数据将会被 Cognitic 保存在位于新加坡的 Cognitic 服务器上，您需要同意才可以继续使用 Covey，否则您需要退出软件。")
        case .declined: L10n.text("请从系统退出 Covey。重新打开后，您可以再次查看协议。")
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 18) {
                    CoveyMark(size: 44)
                        .foregroundStyle(CoveyColor.brand)
                    Text(title)
                        .font(.title.weight(.semibold))
                        .foregroundStyle(CoveyColor.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(detail)
                        .font(.body)
                        .foregroundStyle(CoveyColor.stone)
                        .multilineTextAlignment(.leading)
                    actions
                        .frame(maxWidth: 340)
                        .padding(.top, 8)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder private var actions: some View {
        switch page {
        case .cloudflareNotice:
            Button(L10n.text("下一页并每次提醒")) {
                Task { await model.continueRegionConsent(page) }
            }
            .buttonStyle(InkButtonStyle())
            Button(L10n.text("下一页并不再提醒")) {
                Task { await model.continueRegionConsent(page, hideCloudflareNotice: true) }
            }
            .buttonStyle(MonochromeButtonStyle())
        case .mainlandTransfer, .globalTransfer:
            Button(L10n.text("同意并继续")) {
                Task { await model.continueRegionConsent(page) }
            }
            .buttonStyle(InkButtonStyle())
            Button(L10n.text("不同意并退出")) {
                model.declineRegionConsent()
            }
            .buttonStyle(MonochromeButtonStyle())
        case .declined:
            EmptyView()
        }
    }
}


