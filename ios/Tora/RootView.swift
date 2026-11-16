import SwiftUI
import ImagePlayground
import UIKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground
    @ObservedObject private var intentRouter = AppleIntentRouter.shared
    @State private var presentation = AppPresentationState()
    @State private var sidebar = AppSidebarState()
    @State private var historyNavigationBusy = false
    @State private var windowGeometry: AppWindowGeometry?
    @State private var voiceCancelling: Bool?
    @State private var sidebarSettleRequest = UUID()
    @State private var sidebarTransitioning = false
    @StateObject private var chatScroll = ChatScrollController()

    private var loginVisible: Bool {
        !model.isBootstrapping && (model.requiresAuthentication || model.sheet == .login)
    }
    private var contentDirection: LayoutDirection { model.language.isRTL ? .rightToLeft : .leftToRight }

    var body: some View {
        GeometryReader { geometry in
            let expandedPhone = windowGeometry?.isExpandedPhone == true
            let canvasWidth = windowGeometry?.canvasWidth(available: Double(geometry.size.width)) ?? Double(geometry.size.width)
            let layout = AppWindowLayout(
                width: canvasWidth,
                compactHeight: verticalSizeClass == .compact,
                accessibilityText: dynamicTypeSize.isAccessibilitySize,
                expandedHandset: expandedPhone,
                headerTrailingInset: windowGeometry?.headerTrailingInset ?? 0
            )
            let modalVisible = model.sheet?.isModalSheet == true
            let bottomExtension: CGFloat = geometry.safeAreaInsets.bottom > 60 ? 0 : min(12, max(0, geometry.safeAreaInsets.bottom - 8))
            let motionRequest = sidebarSettleRequest
            let historyContent = SessionsView(
                        onClose: { setHistoryOpen(false, in: layout) },
                        onNavigationBusyChange: { historyNavigationBusy = $0 },
                        isActive: sidebar.isOpen && sidebar.dragProgress == nil && model.canUseAccount && !loginVisible && !modalVisible,
                        headerLeadingInset: windowGeometry?.headerClearance(columnStart: 0, columnWidth: layout.historyWidth).leading ?? 0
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
                let chatClearance = windowGeometry?.headerClearance(
                    columnStart: layout.chatOffset(historyProgress: progress),
                    columnWidth: layout.chatWidth(historyProgress: progress)) ?? AppHeaderClearance()

                ZStack(alignment: .leading) {
                    historyContent
                    .environment(\.layoutDirection, contentDirection)
                    .frame(width: CGFloat(layout.historyWidth), height: geometry.size.height)
                    .background(ToraColor.paper.ignoresSafeArea())
                    .clipped()
                    .offset(x: -CGFloat(layout.historyWidth * (1 - progress)))
                    .allowsHitTesting(sidebar.isOpen && sidebar.dragProgress == nil && model.canUseAccount && !loginVisible && !modalVisible)
                    .accessibilityHidden(!sidebar.isOpen || loginVisible || !model.isAuthenticated)
                    .accessibilityAddTraits(overlayHistory ? .isModal : [])

                    Rectangle()
                        .fill(ToraColor.line.opacity(0.6))
                        .frame(width: 1, height: geometry.size.height)
                        .offset(x: CGFloat(layout.dockedSidebarWidth * progress))
                        .opacity(layout.usesDockedSidebar ? progress : 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                    ChatView(
                        onToggleHistory: { setHistoryOpen(!sidebar.isOpen, in: layout) },
                        usesOverlayHistory: !layout.usesDockedSidebar,
                        historyToggleLabel: sidebar.isOpen ? L10n.text("收起历史侧栏") : L10n.text("打开聊天历史"),
                        sidebarInteractionActive: sidebar.dragProgress != nil,
                        interactionAllowed: !overlayHistory && model.canUseAccount && !loginVisible && !modalVisible,
                        headerClearance: chatClearance,
                        messageLayoutWidth: textWidth,
                        layoutTransitionActive: sidebarTransitioning,
                        scrollController: chatScroll
                    )
                    .environment(\.layoutDirection, contentDirection)
                    .frame(width: CGFloat(layout.chatWidth(historyProgress: progress)), height: geometry.size.height + bottomExtension)
                    .disabled(historyNavigationBusy || !model.canUseAccount || loginVisible || modalVisible || sidebar.dragProgress != nil)
                    .allowsHitTesting(!overlayHistory && model.canUseAccount && !loginVisible)
                    .overlay {
                        if overlayHistory {
                            Button { setHistoryOpen(false, in: layout) } label: {
                                ToraColor.sheet.opacity(0.35 * progress)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(historyNavigationBusy)
                            .accessibilityLabel(L10n.text("关闭聊天历史"))
                            .accessibilityIdentifier("chat-history-dismiss")
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: overlayHistory ? 30 * progress : 0, style: .continuous))
                    .shadow(color: .black.opacity(overlayHistory ? 0.2 * progress : 0), radius: 24, x: -4)
                    .offset(x: CGFloat(layout.chatOffset(historyProgress: progress)), y: bottomExtension / 2)
                    .accessibilityHidden(overlayHistory || loginVisible || !model.isAuthenticated)

                    if layout.usesDockedSidebar && visible && model.canUseAccount && !loginVisible && !modalVisible {
                        Capsule()
                            .fill(ToraColor.stone.opacity(0.35))
                            .frame(width: 3, height: 36)
                            .frame(width: CGFloat(layout.dividerGestureWidth), height: geometry.size.height)
                            .offset(x: CGFloat(layout.chatOffset(historyProgress: progress) - layout.dividerGestureWidth / 2))
                            .allowsHitTesting(false)
                            .accessibilityElement()
                            .accessibilityLabel(L10n.text("拖动收起侧栏"))
                            .accessibilityAction { setHistoryOpen(false, in: layout) }
                    }

                    if model.isBootstrapping {
                        ProgressView(L10n.text("正在恢复登录…"))
                            .font(.subheadline)
                            .foregroundStyle(ToraColor.stone)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(ToraColor.paper)
                            .zIndex(3)
                    } else if loginVisible {
                        NavigationStack {
                            AuthenticationView()
                                .environmentObject(model)
                        }
                        .environment(\.layoutDirection, contentDirection)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ToraColor.paper.ignoresSafeArea())
                        .accessibilityAddTraits(.isModal)
                        .transition(.opacity)
                        .zIndex(2)
                    }
                }
                .frame(width: CGFloat(canvasWidth), height: geometry.size.height, alignment: .leading)
                .overlay(alignment: .bottomLeading) {
                    if let voiceCancelling {
                        ZStack {
                            ToraColor.voiceRecording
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
                isEnabled: model.canUseAccount && !model.isVoiceBusy && !historyNavigationBusy && !loginVisible && !modalVisible,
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
                    setHistoryOpen(false, in: layout)
                }
            }
            .sheet(item: modalBinding) { sheet in
                SheetHost(sheet: sheet)
                    .environmentObject(model)
                    .environment(\.appWindowLayout, layout)
                    .environment(\.layoutDirection, contentDirection)
            }
        }
        .ignoresSafeArea(.container, edges: windowGeometry?.isExpandedPhone == true ? .horizontal : [])
        .background(ToraColor.paper.ignoresSafeArea())
        .toraFeedback(isActive: model.sheet?.isModalSheet != true)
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
        .onChange(of: loginVisible) { _, visible in
            if visible {
                sidebar.setOpen(false)
                sidebarSettleRequest = UUID()

                sidebarTransitioning = false; chatScroll.cancelWidthReflow()
                clearTransientHistory()
                intentRouter.request = nil
            }
        }
        .onChange(of: model.requiresAuthentication) { _, required in
            if required && model.sheet != .login { model.sheet = .login }
        }
        .onChange(of: model.owner) { _, _ in
            sidebar.setOpen(false)
            sidebarSettleRequest = UUID()

            sidebarTransitioning = false; chatScroll.cancelWidthReflow()
            clearTransientHistory()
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
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.refreshAppleIntelligence()
                guard !Task.isCancelled else { return }
                model.supportsWritingTools = UIWritingToolsCoordinator.isWritingToolsAvailable
                model.supportsImageGeneration = supportsImagePlayground
                ToraAppleShortcuts.updateAppShortcutParameters()
                await handleAppleIntent()
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
            }
        }
        .onChange(of: supportsImagePlayground, initial: true) { _, supported in model.supportsImageGeneration = supported }
        .onChange(of: intentRouter.request?.id) { _, _ in Task { await handleAppleIntent() } }
        .onChange(of: model.canUseAccount) { _, ready in if ready { Task { await handleAppleIntent() } } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                sidebar.cancelDrag()
                sidebarSettleRequest = UUID()

                sidebarTransitioning = false; chatScroll.cancelWidthReflow()
                model.pauseAppleIntelligence()
                Task { await model.stopGeneration() }
            } else if phase == .active {
                if model.isBootstrapping { Task { await restoreLoginWhenAvailable() } }
                else if model.account != nil && !model.isSigningOut { Task { await model.refreshAccount() } }
            }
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

    private func setHistoryOpen(_ open: Bool, in layout: AppWindowLayout) {
        guard model.canUseAccount, !historyNavigationBusy else { return }
        let changed = sidebar.isOpen != open
        guard sidebar.isOpen != open || sidebar.dragProgress != nil else { return }
        sidebarSettleRequest = UUID()
        beginSidebarMotion(in: layout)
        sidebar.setOpen(open)
        if layout.usesDockedSidebar || !open { clearTransientHistory() }
        else { model.sheet = .history }
        if changed { ToraHaptics.selection() }
    }

    private func beginSidebarMotion(in layout: AppWindowLayout) {
        sidebarTransitioning = true
        if layout.usesDockedSidebar { chatScroll.beginWidthReflow() }
    }

    private func clearTransientHistory() {
        let resolved = presentation.clearTransientHistory(current: model.sheet)
        if resolved != model.sheet { model.sheet = resolved }
    }

    private func handleAppleIntent() async {
        if loginVisible || (!model.isBootstrapping && model.requiresAuthentication) {
            intentRouter.request = nil
            return
        }
        guard let request = intentRouter.request, !model.isBootstrapping, model.canUseAccount,
              model.appleCapabilities.localModel else { return }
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


