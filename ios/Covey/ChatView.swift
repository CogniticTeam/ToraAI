import SwiftUI
import UIKit
import ImagePlayground
import AVFoundation
import GameController

struct ChatView: View {
    var onToggleHistory: (() -> Void)? = nil
    var usesOverlayHistory = true
    var showsHistoryToggle = true
    var historyToggleLabel = L10n.text("聊天历史")
    var sidebarInteractionActive = false
    var interactionAllowed = true
    var headerClearance: AppHeaderClearance? = nil
    var contentClearance = AppHeaderClearance()
    var topSystemInset: CGFloat = 0
    var messageLayoutWidth: CGFloat? = nil
    var layoutTransitionActive = false
    var onComposerBottomInsetChange: (CGFloat) -> Void = { _ in }
    @ObservedObject var scrollController = ChatScrollController()

    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var historyJumpThreshold: CGFloat = 64
    @Environment(\.appWindowLayout) private var windowLayout
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.mobileRecorderFactory) private var recorderFactory
    @StateObject private var voice = MobileVoiceController()
    @StateObject private var readout = ChatReadoutController()
    @State private var composerFocus = ChatTextFocus(focused: false)
    @State private var expandedReasoning: Set<UUID> = []
    @State private var followsBottom = true
    @State private var animateNextMessagePosition = false
    @State private var positionedConversation: UUID?
    @State private var geometryNearBottom = true
    @State private var bottomMarkerVisible = false
    @State private var isUserScrolling = false
    @State private var isJumpingToBottom = false
    @State private var scrollRequest = 0
    @State private var headerHeight: CGFloat = 64
    @State private var composerHeight: CGFloat = 130
    @State private var pageFooterHeight: CGFloat = 15
    @State private var keyboardWindowFrame: CGRect?
    @State private var editorFocused = false
    @State private var showsThinking = false
    @State private var gaugeProgressBeforePicker = 0.0
    private var reservesReplyDisclaimerSpace: Bool { !messages.isEmpty && !composerExpanded }
    private var reservedFooterHeight: CGFloat { reservesReplyDisclaimerSpace ? pageFooterHeight : 0 }
    @State private var isStartingConversation = false
    @State private var showsImagePlayground = false
    @State private var editingMessage: ChatMessage?
    @State private var editedText = ""
    @State private var submittingEdit = false
    @State private var editTask: Task<Void, Never>?
    @State private var enteringMessage: UUID?
    @State private var conversationVisible = true
    @State private var selectingMessageID: UUID?
    @State private var historyTransition = UUID()

    private var composerText: Binding<String> {
        editingMessage == nil ? $model.draft : $editedText
    }
    private var composerAttachments: [ChatAttachment] {
        if let editingMessage { return editingMessage.attachments ?? [] }
        return model.draftAttachments
    }

    private let bottomID = "chat-bottom"
    private var isNearBottom: Bool { geometryNearBottom || bottomMarkerVisible }
    private var defersOffscreenParagraphs: Bool {
        layoutTransitionActive && !voiceOverEnabled && !reduceMotion && scrollController.reflowLayout?.hasDeferredParagraphs == true
    }
    private var visibleSearchDestination: SidebarMessageDestination? {
        guard interactionAllowed, !layoutTransitionActive, let target = model.sidebarDestination,
              target.conversation == model.conversation?.id else { return nil }
        return target
    }

    private var canFollowBottom: Bool {
        followsBottom && !scrollController.isAnimatingMessageJump && !layoutTransitionActive && !voiceOverEnabled && !isUserScrolling && !scrollController.isUserInteracting && !messages.isEmpty
    }

    var body: some View {
        chatLifecycle
            .imagePlaygroundSheet(isPresented: $showsImagePlayground) { url in
                Task { await model.addGeneratedImage(from: url) }
            }
            .onChange(of: model.canUseAccount) { _, allowed in
                if !allowed {
                    cancelEditing()
                    showsImagePlayground = false
                    readout.invalidate()
                    MarkdownRenderCache.clear()
                }
            }
            .onChange(of: model.supportsImageGeneration) { _, supported in if !supported { showsImagePlayground = false } }
    }

    private var chatCanvas: some View {
        GeometryReader { container in
            let readingHeight = max(0, container.size.height - headerHeight - composerHeight - reservedFooterHeight)
            ScrollViewReader { proxy in
                ZStack(alignment: .top) {
                    ScrollView {
                        Group {
                            if messages.isEmpty || !model.canUseAccount {
                                NowView().frame(minHeight: readingHeight)
                                    .opacity(composerExpanded ? 0 : 1)
                                    .accessibilityHidden(composerExpanded)
                            } else {
                                VStack(alignment: .leading, spacing: CoveyLayout.messageSpacing) {
                                    if model.conversation?.isDesktopTask == true {
                                        Label(L10n.text("这是 Covey 桌面版上的任务。你发送的消息会交给 Mac 执行，结果同步回来。"), systemImage: "laptopcomputer")
                                            .font(.footnote).foregroundStyle(CoveyColor.stone)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(12)
                                            .background(CoveyColor.card, in: RoundedRectangle(cornerRadius: 14))
                                            .accessibilityIdentifier("desktop-task-note")
                                    }
                                    // Measure long Markdown rows directly; lazy estimates can recycle visible text mid-stream.
                                    ForEach(messages) { message in messageRow(message) }
                                    Color.clear
                                        .frame(height: 1)
                                        .onScrollVisibilityChange(threshold: 0.01) { visible in
                                            bottomMarkerVisible = visible
                                            if visible && isJumpingToBottom { isJumpingToBottom = false }
                                        }
                                        // Keep the bottom target identity outside its visibility observer.
                                        .id(bottomID)
                                        .accessibilityHidden(true)
                                }
                                .frame(maxWidth: CoveyLayout.contentWidth)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, CoveyLayout.pageInset)
                                .padding(.top, 20)
                                .padding(.bottom, 24)
                            }
                        }
                        .padding(.leading, CGFloat(contentClearance.leading))
                        .padding(.trailing, CGFloat(contentClearance.trailing))
                        .frame(width: messageLayoutWidth ?? container.size.width, alignment: .topLeading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { scrollController.contentDidMeasureWidth($0) }
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: readingHeight, alignment: .topLeading)
                        .background(ChatScrollProbe(controller: scrollController).frame(width: 0, height: 0))
                        .overlayPreferenceValue(ChatParagraphAnchors.self) { anchors in
                            GeometryReader { geometry in
                                ChatParagraphGeometryProbe(controller: scrollController,
                                    rectangles: anchors.mapValues { geometry[$0] },
                                    contentHeight: geometry.size.height, fullLayout: !defersOffscreenParagraphs)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityIdentifier("chat-message-scroll")
                    // Insets reserve readable space, while messages still pass behind both glass surfaces.
                    .contentMargins(.bottom, composerHeight + reservedFooterHeight, for: .scrollContent)
                    .contentMargins(.bottom, composerHeight + reservedFooterHeight, for: .scrollIndicators)
                    .safeAreaBar(edge: .top, spacing: 0) {
                        header
                            .padding(.top, topSystemInset)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .scrollDismissesKeyboard(.interactively)
                    .defaultScrollAnchor(messages.isEmpty ? .top : .bottom, for: .initialOffset)
                    .defaultScrollAnchor(.top, for: .alignment)
                    .defaultScrollAnchor(.top, for: .sizeChanges)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY < historyJumpThreshold
                    } action: { _, nearBottom in
                        geometryNearBottom = nearBottom
                    }
                    .onScrollPhaseChange { _, phase in
                        isUserScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                        if phase == .tracking || phase == .interacting { pauseFollowing() }
                    }
                    .onChange(of: scrollController.interactionGeneration) { _, _ in pauseFollowing() }
                    .task(id: model.conversation?.id) {
                        guard positionedConversation != model.conversation?.id else { return }
                        positionedConversation = model.conversation?.id
                        scrollController.cancelMessageJump()
                        animateNextMessagePosition = false
                        expandedReasoning.removeAll()
                        isJumpingToBottom = false
                        followsBottom = true
                        isUserScrolling = false
                        let interaction = scrollController.interactionGeneration
                        await Task.yield()
                        guard !Task.isCancelled, followsBottom, !messages.isEmpty,
                              model.sidebarDestination?.conversation != model.conversation?.id,
                              !isUserScrolling, !scrollController.isUserInteracting,
                              interaction == scrollController.interactionGeneration else { return }
                        proxy.scrollTo(bottomID, anchor: .bottom)
                    }
                    .task(id: visibleSearchDestination?.id) {
                        guard let target = visibleSearchDestination else { return }
                        // Closing the phone drawer changes the scroll view's viewport.
                        // Apply this jump after its final layout rather than during the slide.
                        await Task.yield()
                        guard !Task.isCancelled, target == visibleSearchDestination else { return }
                        scrollController.stopMomentum()
                        pauseFollowing()
                        proxy.scrollTo(target.message, anchor: .center)
                        model.consumedSidebarDestination(target.id)
                    }
                    .task(id: scrollRequest) {
                        guard canFollowBottom else { return }
                        let interaction = scrollController.interactionGeneration
                        // Coalesce streaming updates and let the new text lay out before following once.
                        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                        guard !Task.isCancelled, canFollowBottom,
                              interaction == scrollController.interactionGeneration else { return }
                        if animateNextMessagePosition {
                            animateNextMessagePosition = false
                            if !scrollController.moveToLatestMessage(animated: !reduceMotion) {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                            }
                        } else { proxy.scrollTo(bottomID, anchor: .bottom) }
                    }
                    .erasedChatView()
                    .onChange(of: scrollController.isAnimatingMessageJump) { _, active in
                        if !active && canFollowBottom { scrollRequest += 1 }
                    }
                    .onChange(of: messages.last) { _, _ in
                        if canFollowBottom { scrollRequest += 1 }
                    }
                    .onChange(of: layoutTransitionActive) { _, active in
                        if active { scrollRequest += 1; scrollController.stopMomentum() }
                    }
                    .onChange(of: container.size) { _, _ in
                        if canFollowBottom { scrollRequest += 1 }
                    }
                    .onChange(of: composerHeight) { _, _ in
                        if canFollowBottom { scrollRequest += 1 }
                    }
                    .onChange(of: reservedFooterHeight) { _, _ in
                        if canFollowBottom { scrollRequest += 1 }
                    }
                    .onChange(of: messages.last?.activityTrace?.items.count) { _, _ in
                        if canFollowBottom { scrollRequest += 1 }
                    }
                    .onChange(of: messages.last(where: { $0.role == .user })?.id) { previous, current in
                        // Voice release also sends a message, without going through the editor's send action.
                        if previous != current, current != nil, !scrollController.isUserInteracting {
                            followsBottom = true
                            if let last = messages.last(where: { $0.role == .user }), Date().timeIntervalSince(last.createdAt) < 2 {
                                scrollController.stopMomentum()
                                isUserScrolling = false
                                animateNextMessagePosition = true
                                enteringMessage = last.id; setComposerFocus(false)
                            }
                            scrollRequest += 1
                        }
                    }
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [CoveyColor.paper.opacity(0), CoveyColor.paper.opacity(0.64)], startPoint: .top, endPoint: .bottom)
                            .frame(height: composerHeight + reservedFooterHeight)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }

                }
                .overlay(alignment: .bottom) {
                    composer(canvasHeight: container.size.height)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                        .padding(.bottom, reservedFooterHeight)
                }
                .overlay(alignment: .bottomTrailing) {
                    // A sibling of the scroll view stays tappable while its pan is decelerating.
                    if !isNearBottom && !messages.isEmpty {
                        let safeWidth = container.size.width - CGFloat(contentClearance.leading + contentClearance.trailing)
                        Button {
                            CoveyHaptics.tap()
                            scrollController.stopMomentum()
                            isUserScrolling = false
                            isJumpingToBottom = true
                            followsBottom = true
                            if !scrollController.moveToLatestMessage(animated: !reduceMotion) {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.body.weight(.semibold))
                        }
                        .buttonStyle(ChromeButtonStyle())
                        .accessibilityLabel(L10n.text("回到最新消息"))
                        .accessibilityValue(isUserScrolling ? L10n.text("滚动中") : L10n.text("已暂停"))
                        .padding(.trailing, max(0, (safeWidth - CoveyLayout.composerWidth) / 2) + 6 + CGFloat(contentClearance.trailing))
                        .padding(.bottom, composerHeight + reservedFooterHeight + 12)
                    }
                }
            }
        }
        .coordinateSpace(name: "chat-composer-canvas")
        .background(CoveyColor.chatCanvas)
    }

    private var keyboardAwareChat: some View {
        chatCanvas
        .overlay(alignment: .bottom) {
            if reservesReplyDisclaimerSpace && !dictationVisible {
                Text(L10n.text("AI可能会出错 请注意辨别"))
                    .font(.caption2).foregroundStyle(CoveyColor.stone)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .background(CoveyColor.chatCanvas.ignoresSafeArea(edges: .bottom))
                    .accessibilityIdentifier("chat-ai-disclaimer")
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageFooterHeight = $0 }
                    .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification), perform: updateKeyboard)
        .onReceive(NotificationCenter.default.publisher(for: .coveyDismissInlineSelection)) { notification in
            guard let window = notification.object as? UIWindow, window === scrollController.scrollView?.window else { return }
            selectingMessageID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification), perform: updateKeyboard)
        .onChange(of: composerExpanded) { _, expanded in
            if !expanded { showsThinking = false }
        }
        .onChange(of: model.isSpecialEdition) { _, _ in showsThinking = false }
    }

    private func updateKeyboard(_ notification: Notification) {
        guard notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false,
              let window = scrollController.scrollView?.window,
              let screen = window.windowScene?.screen else { return }
        if let eventScreen = notification.object as? UIScreen, eventScreen !== screen { return }

        let hiding = notification.name == UIResponder.keyboardWillHideNotification
        let coverage: CGRect?
        if hiding {
            coverage = nil
        } else {
            guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let covered = window.bounds.intersection(window.convert(frame, from: screen.coordinateSpace))
            coverage = covered.isEmpty ? nil : covered
        }

        let closesThinking = coverage == nil && showsThinking && (keyboardVisible || hiding)
        guard coverage != keyboardWindowFrame || closesThinking else { return }
        guard (coverage != nil) != keyboardVisible || closesThinking else {
            keyboardWindowFrame = coverage
            return
        }

        var transaction = Transaction(animation: keyboardAnimation(from: notification))
        // Keep the composer and its bottom spacing on the keyboard timing,
        // even when the thinking picker or dictation changes in the same update.
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            keyboardWindowFrame = coverage
            if closesThinking { showsThinking = false }
        }
    }

    private func keyboardAnimation(from notification: Notification) -> Animation? {
        guard !reduceMotion,
              let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue,
              duration.isFinite, duration > 0 else { return nil }
        let curve = (notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue
        switch curve {
        case UIView.AnimationCurve.linear.rawValue: return .linear(duration: duration)
        case UIView.AnimationCurve.easeIn.rawValue: return .easeIn(duration: duration)
        case UIView.AnimationCurve.easeOut.rawValue: return .easeOut(duration: duration)
        default: return .easeInOut(duration: duration)
        }
    }

    private var chatLifecycle: some View {
        keyboardAwareChat
        .onAppear { configureVoiceRecorder() }
        .onChange(of: model.speechInputProvider) { _, _ in voice.cancel(model: model, leaveMode: true); configureVoiceRecorder(replace: true) }
        .onChange(of: model.speechLocale) { _, _ in voice.cancel(model: model, leaveMode: true); configureVoiceRecorder(replace: true) }
        .onDisappear { scrollController.cancelMessageJump(); cancelEditing(); voice.cancel(model: model, leaveMode: true); readout.invalidate(); MarkdownRenderCache.clear(); CoveyHaptics.suspendVoice() }
        .onChange(of: model.voiceRequestID) { _, id in voice.synchronize(requestID: id); if id != nil { readout.stop() } }
        .onChange(of: model.composerFocusRequest) { _, _ in setComposerFocus(true) }
        .onChange(of: model.conversation?.id) { _, _ in
            cancelEditing(); readout.stop()
            selectingMessageID = nil
            conversationVisible = reduceMotion
            historyTransition = UUID()
        }
        .task(id: historyTransition) {
            guard !conversationVisible else { return }
            // Present the new cached conversation immediately, then fade it in on
            // the following display frame, rather than coalescing both states.
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            withAnimation(.easeOut(duration: 0.16)) { conversationVisible = true }
        }
        .task(id: enteringMessage) {
            guard enteringMessage != nil else { return }
            await Task.yield()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { enteringMessage = nil }
        }
        .onChange(of: model.identityGeneration) { _, _ in
            readout.invalidate()
            MarkdownRenderCache.clear()
        }
        .onChange(of: model.aiDataAuthorizationRevision) { _, _ in
            readout.invalidate()
        }
        .onChange(of: model.generationID) { _, id in if id != nil { readout.stop() } }
        .onChange(of: model.autoReadReplies) { _, enabled in if !enabled { readout.stop() } }
        .onChange(of: model.readoutVoice) { _, _ in readout.invalidate() }
        .onChange(of: model.replyCompletion) { _, completion in
            guard model.autoReadReplies, scenePhase == .active, model.canUseAccount,
                  !model.isGenerating, !model.isVoiceBusy, !voice.isCapturing,
                  let message = completion?.message(in: model.conversation, identity: model.identityGeneration) else { return }
            readout.play(message, model: model)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            readout.stop()
            showsThinking = false
            voice.cancel(model: model)
            CoveyHaptics.suspendVoice()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in CoveyHaptics.prepareVoice() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { _ in
            readout.stop()
            if voice.isCapturing { voice.cancel(model: model); model.showError() }
        }
        .onChange(of: model.sheet) { _, destination in
            if destination != nil { setComposerFocus(false); voice.cancel(model: model) }
        }
        .onChange(of: sidebarInteractionActive) { _, active in
            if active { setComposerFocus(false); voice.cancel(model: model) }
        }
    }

    private func messageRow(_ message: ChatMessage) -> some View {
        MessageRow(
            message: message,
            reflowLayout: defersOffscreenParagraphs ? scrollController.reflowLayout : nil,
            readout: readout,
            reasoningExpanded: reasoningBinding(for: message.id),
            selectingText: Binding(get: { selectingMessageID == message.id }, set: { active in
                if active { pauseFollowing(); selectingMessageID = message.id }
                else if selectingMessageID == message.id { selectingMessageID = nil }
            }),
            isStopping: model.isStopping && message.id == model.generatingMessageID,
            showsRetry: message.id == messages.last?.id && message.role == .assistant &&
                (message.status == .failed || message.status == .stopped),
            canRetry: model.canRegenerateReply(message.id),
            edit: { beginEditing(message) }
        ) {
            CoveyHaptics.tap(); readout.stop()
            if message.id == messages.last?.id { followsBottom = true; scrollRequest += 1 }
            else { pauseFollowing() }
            model.regenerateReply(message.id)
        }
        .transition(reduceMotion ? AnyTransition.opacity : .asymmetric(insertion: .identity, removal: AnyTransition(SandDissolve())))
        .opacity(enteringMessage == message.id ? 0 : 1)
        .offset(y: enteringMessage == message.id && !reduceMotion ? 10 : 0)
        .opacity(conversationVisible ? 1 : 0)
        .opacity(editingMessage == nil || editingMessage?.id == message.id ? 1 : 0.22)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: editingMessage?.id)
        .id(message.id)
    }

    private var header: some View {
        VStack(spacing: 0) {
            primaryHeader
            if let notice = model.promotionNotice {
                PromotionNoticeBar(notice: notice, subscribe: {
                    CoveyHaptics.tap(); setComposerFocus(false); model.sheet = .subscription
                }, dismiss: {
                    CoveyHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.dismissPromotionNotice() }
                })
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.leading, CGFloat(contentClearance.leading))
                .padding(.trailing, CGFloat(contentClearance.trailing))
                .transition(.opacity)
            }
        }
    }

    private var primaryHeader: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if showsHistoryToggle {
                    SidebarHeaderButton(usesOverlay: usesOverlayHistory, title: historyToggleLabel,
                                        identifier: "chat-history-toggle") {
                        if usesOverlayHistory { setComposerFocus(false) }
                        voice.cancel(model: model)
                        if let onToggleHistory { onToggleHistory() }
                        else { CoveyHaptics.selection(); model.sheet = .history }
                    }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .disabled(model.isBootstrapping || model.isStopping || isStartingConversation)
                }

                Spacer(minLength: 0)
                if let title = model.conversation?.title {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(CoveyColor.stone)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)

                headerActions
            }
            .frame(height: CoveyLayout.headerControlSize)
        }
        .padding(.leading, 22 + CGFloat(headerClearance?.leading ?? 0))
        .padding(.trailing, 16 + CGFloat(headerClearance?.trailing ?? windowLayout.headerTrailingInset))
        .padding(.top, CoveyLayout.headerTopInset)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, .leftToRight)
    }

    private var headerActions: some View {
        HStack(spacing: 0) {
            Button {
                CoveyHaptics.selection()
                model.autoReadReplies.toggle()
            } label: {
                Image(systemName: model.autoReadReplies ? "speaker.wave.2" : "speaker.slash")
                    .frame(width: CoveyLayout.headerControlSize, height: CoveyLayout.headerControlSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("自动朗读"))
            .accessibilityValue(model.autoReadReplies ? L10n.text("已开启") : L10n.text("已关闭"))
            .accessibilityHint(L10n.text("自动朗读新完成的回答"))
            .accessibilityIdentifier("chat-auto-readout")
            .accessibilityAddTraits(model.autoReadReplies ? .isSelected : [])
            .disabled(!model.canUseAccount || model.isBootstrapping)

            Button(action: startNewConversation) {
                Image(systemName: "square.and.pencil")
                    .frame(width: CoveyLayout.headerControlSize, height: CoveyLayout.headerControlSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("新对话"))
            .accessibilityIdentifier("chat-new-conversation")
            .keyboardShortcut("n", modifiers: .command)
            .accessibilityHint(L10n.text("开始一段新的聊天"))
            .disabled(model.isBootstrapping || model.isStopping || isStartingConversation)
        }
        .buttonStyle(.plain)
        .font(.system(size: 18, weight: .regular))
        .foregroundStyle(CoveyColor.ink)
        .padding(.horizontal, 2)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-header-actions")
    }

    private var messages: [ChatMessage] { model.conversation?.messages ?? [] }

    private func composer(canvasHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                if editingMessage != nil {
                    HStack {
                        Text(L10n.text("修改输入")).font(.subheadline.weight(.medium))
                        Spacer()
                        Button {
                            CoveyHaptics.tap(); cancelEditing()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .background(CoveyColor.mist, in: Circle())
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(submittingEdit)
                        .accessibilityLabel(L10n.text("取消修改"))
                    }
                    .foregroundStyle(CoveyColor.stone)
                    .padding(.leading, 14).padding(.trailing, 4)
                    .background(CoveyColor.mist.opacity(0.6), in: UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
                    .padding(6)
                    .accessibilityIdentifier("user-message-edit-header")
                }
                if !composerAttachments.isEmpty {
                    MobileAttachmentStrip(attachments: composerAttachments, removable: editingMessage == nil)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                let showsPrimaryAction = model.isGeneratingInOpenConversation || hasDraftContent || editingMessage != nil
                ComposerControlsLayout(expansion: composerExpanded ? 1 : 0, showsPrimaryAction: showsPrimaryAction) {
                    MobileUploadButton {
                        setComposerFocus(false)
                        showsImagePlayground = true
                    }
                    .disabled(editingMessage != nil)
                    .opacity(dictationVisible ? 0 : 1)
                    .allowsHitTesting(!dictationVisible)
                    .accessibilityHidden(dictationVisible)
                    .layoutValue(key: ComposerSlot.self, value: .leading)

                    composerEditor
                        .opacity(dictationVisible ? 0 : 1)
                        .allowsHitTesting(!dictationVisible)
                        .accessibilityHidden(dictationVisible)
                        .layoutValue(key: ComposerSlot.self, value: .editor)

                    if !model.composerThinkingSteps.isEmpty {
                        ComposerControlSlot(isVisible: composerExpanded && !dictationVisible) {
                            thinkingButton
                        }
                        .layoutValue(key: ComposerSlot.self, value: .thinking)
                    }

                    ComposerControlSlot(isVisible: !dictationVisible) {
                        dictationButton
                    }
                    .layoutValue(key: ComposerSlot.self, value: .dictation)

                    if showsPrimaryAction {
                        composerAction
                            .opacity(dictationVisible ? 0 : 1)
                            .allowsHitTesting(!dictationVisible)
                            .accessibilityHidden(dictationVisible)
                            .layoutValue(key: ComposerSlot.self, value: .action)
                    }
                }
                .overlay {
                    if dictationVisible { dictationControls.transition(.opacity) }
                }
                .background(KeyboardDismissExclusion())
                .animation(composerMotion, value: dictationVisible)
            }
            .modifier(ComposerSurface(expanded: composerExpanded))
            .onGeometryChange(for: CGFloat.self) { geometry in
                max(0, canvasHeight - geometry.frame(in: .named("chat-composer-canvas")).maxY)
            } action: { onComposerBottomInsetChange($0) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat-composer-surface")

            if let notice = composerNotice {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let message = notice.message {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(CoveyColor.stone)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else { Spacer(minLength: 0) }
                    if let title = notice.actionTitle, let action = notice.action, !model.isSpecialEdition || action != .models {
                        Button(title) { perform(action) }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(CoveyColor.accentText)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: 44, minHeight: 44)
                            .disabled(model.isGenerating || model.isRefreshingModels)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .frame(maxWidth: CoveyLayout.composerWidth)
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, keyboardVisible ? 8 : CoveyLayout.composerBottomInset)
        .frame(maxWidth: .infinity)
        .padding(.leading, CGFloat(contentClearance.leading))
        .padding(.trailing, CGFloat(contentClearance.trailing))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-input-composer")
        .onChange(of: model.mediaValidationError != nil || composerNotice?.isError == true, initial: true) { _, failed in
            if failed { model.showError() }
        }
        .animation(composerMotion, value: expandsWithoutKeyboard)
    }

    private var keyboardVisible: Bool { keyboardWindowFrame != nil }

    private var composerExpanded: Bool { keyboardVisible || expandsWithoutKeyboard }

    private var expandsWithoutKeyboard: Bool {
        !dictationVisible && (showsThinking || editingMessage != nil || (editorFocused && GCKeyboard.coalesced != nil))
    }

    private var composerMotion: Animation? {
        reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.06)
    }

    private var dictationVisible: Bool { voice.phase != .idle }

    private var composerEditor: some View {
        ChatTextInput(text: composerText,
                      placeholder: composerExpanded ? L10n.text("询问 Covey") : L10n.text("与 Covey 协作"),
                      focus: composerFocus,
                      isEnabled: !submittingEdit && interactionAllowed && model.canUseAccount && !model.isBootstrapping && !isStartingConversation && !model.isVoiceBusy,
                      writingTools: model.supportsWritingTools,
                      maximumLines: composerExpanded ? (dynamicTypeSize.isAccessibilitySize ? 2 : 5) : 1,
                      send: send, allowsVoiceHold: false,
                      focusChanged: { editorFocused = $0 })
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var thinkingButton: some View {
        let progress = Double(model.composerThinkingIndex) / Double(max(1, model.composerThinkingSteps.count - 1))
        // Keep the old reading under the picker so the sweep is visible as it closes.
        let displayedProgress = showsThinking ? gaugeProgressBeforePicker : progress
        return Button {
            CoveyHaptics.tap()
            if !showsThinking { gaugeProgressBeforePicker = progress }
            showsThinking.toggle()
        } label: {
            ThinkingGauge(progress: displayedProgress)
                .animation(reduceMotion ? nil : .spring(duration: 0.48, bounce: 0.20).delay(0.09), value: displayedProgress)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isGenerating || model.isVoiceBusy || !interactionAllowed)
        .accessibilityLabel(L10n.text("思考强度"))
        .accessibilityValue(model.composerThinkingSteps.dropFirst(model.composerThinkingIndex).first?.title ?? "")
        .accessibilityIdentifier("composer-thinking")
        .background {
            ThinkingPresentation(presented: showsThinking, keyboardBounds: keyboardWindowFrame, steps: model.composerThinkingSteps,
                                 selected: model.composerThinkingIndex, choose: { index in
                let steps = model.composerThinkingSteps
                guard steps.indices.contains(index) else { return }
                Task { await model.chooseComposerThinking(steps[index]) }
            }, dismiss: { showsThinking = false })
            .allowsHitTesting(false)
        }
    }

    private var dictationButton: some View {
        Button {
            voice.begin(model: model, fromEditor: true, sendWhenReady: false) {
                showsThinking = false
                readout.stop()
                setComposerFocus(false)
            }
        } label: {
            MicrophoneIcon().stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                .frame(width: 24, height: 24)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(editingMessage != nil || !interactionAllowed || !model.canBeginVoiceInput)
        .accessibilityLabel(L10n.text("语音转文字"))
        .accessibilityIdentifier("composer-dictation")
    }

    private var dictationControls: some View {
        HStack(spacing: 4) {
            Button { voice.cancel(model: model) } label: {
                composerGlyph("xmark", emphasized: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("取消"))
            .accessibilityIdentifier("composer-cancel-dictation")

            DictationMeter(samples: voice.waveformSamples, sampleTime: voice.waveformTime, listening: voice.isCapturing)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(L10n.text("语音转文字"))
                .accessibilityValue(model.voicePartialTranscript)

            if voice.isCapturing {
                Button { voice.release(model: model, sendWhenReady: false) } label: {
                    composerGlyph("stop.fill", emphasized: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("完成听写"))
                .accessibilityIdentifier("composer-finish-dictation")
            } else {
                ProgressView().controlSize(.small).frame(width: 44, height: 44)
                    .accessibilityLabel(L10n.text("正在处理…"))
            }
            Button { voice.release(model: model, sendWhenReady: true) } label: {
                composerGlyph("arrow.up")
            }
            .buttonStyle(.plain)
            .disabled(!voice.isCapturing)
            .accessibilityLabel(L10n.text("发送消息"))
            .accessibilityIdentifier("composer-send-dictation")
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var composerAction: some View {
        if model.isGeneratingInOpenConversation {
            Button {
                CoveyHaptics.tap()
                Task { await model.stopGeneration() }
            } label: {
                if model.isStopping {
                    ProgressView().controlSize(.small).frame(width: 44, height: 44)
                } else {
                    composerGlyph("stop.fill", emphasized: false)
                }
            }
            .buttonStyle(.plain)
            .disabled(model.isStopping)
            .accessibilityLabel(model.isStopping ? L10n.text("正在停止回答") : L10n.text("停止生成"))
        } else {
            Button(action: send) { composerGlyph("arrow.up", emphasized: canSubmit) }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(L10n.text("发送消息"))
                .accessibilityIdentifier(editingMessage == nil ? "chat-send" : "user-message-edit-send")
        }
    }

    private func composerGlyph(_ name: String, emphasized: Bool = true) -> some View {
        ZStack {
            Circle().fill(emphasized ? CoveyColor.controlInk : CoveyColor.controlInk.opacity(0.06))
            Image(systemName: name)
                .font(.system(size: name == "stop.fill" ? 12 : 17, weight: .semibold))
                .foregroundStyle(emphasized ? CoveyColor.controlFace : CoveyColor.controlInk)
        }
        .frame(width: 32, height: 32)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }

    private var canSubmit: Bool {
        if let editingMessage {
            return !submittingEdit && model.canEditUserMessage(editingMessage.id) && hasDraftContent
        }
        return model.canSend
    }

    private var hasDraftContent: Bool {
        !composerText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !composerAttachments.isEmpty
    }


    private var canRegenerate: Bool {
        guard model.canRetry, let selected = model.selectedModel, selected.allowed else { return false }
        if let effort = model.reasoningEffort, !selected.efforts.contains(effort) { return false }
        if selected.source == .official {
            return model.account != nil && model.sessionVerified && model.account?.banned != true && !model.needsVerification
        }
        return true
    }

    private var composerNotice: ComposerNotice? {
        guard !model.isBootstrapping else { return nil }
        guard let selected = model.selectedModel else {
            guard model.conversation != nil else { return nil }
            return ComposerNotice(
                message: nil,
                actionTitle: L10n.text("选择模型"), action: .models
            )
        }
        if !selected.allowed {
            return ComposerNotice(message: nil, actionTitle: L10n.text("选择模型"), action: .models)
        }
        if selected.source == .official {
            if model.account == nil {
                return ComposerNotice(message: L10n.text("使用官方模型需要登录 Covey。"), actionTitle: L10n.text("登录 Covey"), action: .login)
            }
            if model.account?.banned == true {
                return ComposerNotice(message: nil, actionTitle: L10n.text("选择其他模型"), action: .models)
            }
            if !model.sessionVerified {
                return ComposerNotice(
                    message: model.isRefreshingModels ? L10n.text("正在确认账号连接…") : nil,
                    actionTitle: model.isRefreshingModels ? nil : L10n.text("重试连接"), action: .refreshAccount
                )
            }
            if model.needsVerification {
                return ComposerNotice(message: L10n.text("使用官方模型前需要完成账号验证。"), actionTitle: L10n.text("完成验证"), action: .verification)
            }
        }
        if let effort = model.reasoningEffort, !selected.efforts.contains(effort) {
            return ComposerNotice(message: nil, actionTitle: L10n.text("选择模型"), action: .models)
        }
        return nil
    }

    private func configureVoiceRecorder(replace: Bool = false) {
        if model.speechInputProvider == .onDevice {
            let locale = model.speechLocale
            voice.configure(MobileRecorderFactory(make: { NativeSpeechRecorder(locale: locale) }), replace: replace)
        } else { voice.configure(recorderFactory, replace: replace) }
    }

    private func setComposerFocus(_ focused: Bool) { composerFocus = ChatTextFocus(focused: focused) }

    private func startNewConversation() {
        guard !isStartingConversation else { return }
        CoveyHaptics.tap()
        voice.cancel(model: model, leaveMode: true)
        readout.stop()
        isStartingConversation = true
        Task {
            await model.newConversation()
            isStartingConversation = false
            await Task.yield()
            setComposerFocus(model.canUseAccount)
        }
    }

    private func send() {
        guard canSubmit else { return }
        CoveyHaptics.tap()
        if let message = editingMessage {
            submittingEdit = true
            let text = editedText
            editTask = Task { @MainActor in
                defer { submittingEdit = false }
                do {
                    try await model.editUserMessage(message.id, text: text)
                    if editingMessage?.id == message.id { cancelEditing() }
                } catch {
                    if !(error is CancellationError) { model.show(error) }
                }
            }
            return
        }
        scrollController.stopMomentum()
        isUserScrolling = false; followsBottom = true; animateNextMessagePosition = true
        scrollRequest += 1
        model.sendDraft()
    }

    private func beginEditing(_ message: ChatMessage) {
        guard model.canEditUserMessage(message.id) else { return }
        voice.cancel(model: model, leaveMode: true); readout.stop(); pauseFollowing()
        editedText = message.text; editingMessage = message
        setComposerFocus(true)
    }

    private func cancelEditing() {
        editTask?.cancel(); editTask = nil
        editingMessage = nil; editedText = ""; submittingEdit = false
    }

    private func perform(_ action: ComposerNotice.Action) {
        CoveyHaptics.tap()
        setComposerFocus(false)
        switch action {
        case .models: model.sheet = .settings
        case .login: model.sheet = .login
        case .verification: model.sheet = .verification
        case .refreshAccount: Task { await model.refreshAccount(reportConnectionFailure: true) }
        }
    }

    private func pauseFollowing() {
        scrollController.cancelMessageJump()
        animateNextMessagePosition = false
        // Reading intent is sticky: visibility and idle callbacks must never resume auto-follow.
        followsBottom = false
        isJumpingToBottom = false
    }

    private func reasoningBinding(for id: UUID) -> Binding<Bool> {
        Binding {
            expandedReasoning.contains(id)
        } set: { expanded in
            if expanded != expandedReasoning.contains(id) {
                CoveyHaptics.selection()
                followsBottom = false
                isJumpingToBottom = false
                scrollController.stopMomentum()
            }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
                if expanded { expandedReasoning.insert(id) }
                else { expandedReasoning.remove(id) }
            }
        }
    }

    private func effortTitle(_ value: String) -> String {
        switch value {
        case "minimal": L10n.text("最低")
        case "low": L10n.text("低")
        case "medium": L10n.text("中")
        case "high": L10n.text("高")
        case "xhigh": L10n.text("更高")
        case "max": L10n.text("最高")
        default: value
        }
    }
}

/// Shown under the header in the last 48 hours of free promotional access.
private struct PromotionNoticeBar: View {
    let notice: PromotionNotice
    let subscribe: () -> Void
    let dismiss: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 600)) { context in
            HStack(spacing: 12) {
                Image(systemName: "gift")
                    .font(.body.weight(.medium))
                    .foregroundStyle(CoveyColor.accentText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.message(now: context.date))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(CoveyColor.ink)
                    Text(L10n.text("结束后恢复原有套餐，订阅可继续使用。"))
                        .font(.caption)
                        .foregroundStyle(CoveyColor.stone)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(L10n.text("订阅"), action: subscribe)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .accessibilityIdentifier("promotion-notice-subscribe")
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(CoveyColor.stone)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("关闭"))
                .accessibilityIdentifier("promotion-notice-dismiss")
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: CoveyLayout.composerWidth)
            .background(CoveyColor.userBubble, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("promotion-notice")
        }
    }
}

private struct ComposerNotice {
    enum Action { case models, login, verification, refreshAccount }
    var message: String?
    var actionTitle: String?
    var action: Action?
    var isError: Bool { message == nil && action == .models }
}

private struct MessageRow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var message: ChatMessage
    var reflowLayout: ChatReflowLayout? = nil
    @ObservedObject var readout: ChatReadoutController
    @Binding var reasoningExpanded: Bool
    @Binding var selectingText: Bool
    var isStopping: Bool
    var showsRetry: Bool
    var canRetry: Bool
    var edit: () -> Void
    var retry: () -> Void
    @State private var copied = false
    @State private var feedbackPresented = false
    @State private var reporting = false
    @State private var sharePresented = false
    @State private var sourcesPresented = false
    @State private var selectedSources: [ChatCitation]?
    @State private var feedbackBusy = false
    @State private var selectedText: NSAttributedString?

    var body: some View {
        Group {
            if message.role == .user {
                VStack(alignment: .trailing, spacing: 8) {
                    if !message.text.isEmpty {
                        HStack(alignment: .top, spacing: 0) {
                            Spacer(minLength: 44)
                            Group {
                                if selectingText, let selectedText {
                                    InlineMessageTextSelection(text: selectedText, isSelecting: $selectingText)
                                } else {
                                    Text(verbatim: message.text)
                                        .font(.body).lineSpacing(4).foregroundStyle(CoveyColor.ink)
                                        .textSelection(.disabled)
                                }
                            }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(CoveyColor.userBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .contentShape([.interaction, .contextMenuPreview], RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .accessibilityLabel(L10n.text("你：\(message.text)"))
                                .modifier(MessageLongPressMenu(isEnabled: !selectingText, timestamp: message.createdAt, actions: { ownMessageMenuItems }))
                        }
                    }
                    if let attached = message.attachments, !attached.isEmpty {
                        MobileAttachmentStrip(attachments: attached)
                            .frame(maxWidth: 400, alignment: .trailing)
                    }
                    if message.syncPending == true {
                        Label(L10n.text("已发送到 Mac，等待执行…"), systemImage: "laptopcomputer.and.arrow.down")
                            .font(.caption).foregroundStyle(CoveyColor.stone)
                            .accessibilityIdentifier("desktop-task-pending")
                    }
                }.frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                assistant
            }
        }
        .onChange(of: message.text) { _, _ in copied = false }
        .onChange(of: thinkingActive) { _, active in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { reasoningExpanded = active }
        }
        .onAppear { if thinkingActive { reasoningExpanded = true } }
        .onChange(of: model.canUseAccount) { _, allowed in
            if !allowed { feedbackPresented = false; sourcesPresented = false; selectingText = false }
        }
        .fullScreenCover(isPresented: $feedbackPresented) {
            ReplyFeedbackView(messageID: message.id, initial: message.feedback, reporting: reporting)
                .workspaceSidebar()
                .environmentObject(model)
        }
        .sheet(isPresented: $sharePresented) { ActivityShareView(items: [message.text]) }
        .fullScreenCover(isPresented: $sourcesPresented) {
            ReplySourcesView(citations: selectedSources ?? sources).workspaceSidebar()
        }
        .onChange(of: message.replyVersionID) { _, _ in selectingText = false; selectedText = nil }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .milliseconds(1600)) }
            catch { return }
            copied = false
        }
    }

    private func beginTextSelection() {
        CoveyHaptics.tap(); readout.stop()
        selectedText = message.role == .user
            ? NSAttributedString(string: message.text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label])
            : MarkdownContent.selectionText(message.text)
        selectingText = true
    }

    private func menuAction(_ title: LocalizedPhrase, _ symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> MessageMenuAction {
        MessageMenuAction(title: L10n.text(title), symbol: symbol, enabled: enabled, action: action)
    }

    private var ownMessageMenuItems: [MessageMenuAction] {
        [
            menuAction("复制", "doc.on.doc") {
                CoveyHaptics.tap(); UIPasteboard.general.string = message.text; model.banner = L10n.text("已复制")
            },
            menuAction("编辑", "square.and.pencil", enabled: model.canEditUserMessage(message.id)) {
                CoveyHaptics.tap(); readout.stop(); edit()
            },
            menuAction("选择文本", "text.cursor", action: beginTextSelection),
            menuAction("添加到记忆", "brain.head.profile") { CoveyHaptics.tap(); model.remember(message.text) },
            menuAction("分享提示", "square.and.arrow.up") { sharePresented = true },
            deleteMenuItem,
        ]
    }

    /// Deletes this message with the sand-away removal; the row's transition plays the effect.
    private var deleteMenuItem: MessageMenuAction {
        MessageMenuAction(title: L10n.text("删除"), symbol: "trash", enabled: model.canDeleteMessage(message.id), role: .destructive) {
            CoveyHaptics.tap()
            if readout.messageID == message.id { readout.stop() }
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.7)) {
                _ = model.deleteMessage(message.id)
            }
        }
    }

    private var replyMenuItems: [MessageMenuAction] {
        var items = [
            menuAction("复制", "doc.on.doc") { UIPasteboard.general.string = message.text; copied = true; CoveyHaptics.tap() },
            menuAction("选择文本", "text.cursor", action: beginTextSelection),
            menuAction("分享", "square.and.arrow.up") { sharePresented = true },
            menuAction("重新生成", "arrow.clockwise", enabled: canRetry && !feedbackBusy, action: retry)
        ]
        if message.status == .complete {
            items.append(menuAction("举报内容", "exclamationmark.bubble") { CoveyHaptics.tap(); reporting = true; feedbackPresented = true })
            items.append(menuAction("有帮助", "hand.thumbsup", enabled: !feedbackBusy && !model.isGenerating, action: submitHelpful))
            items.append(menuAction("没帮助", "hand.thumbsdown", enabled: !feedbackBusy && !model.isGenerating) { CoveyHaptics.tap(); reporting = false; feedbackPresented = true })
            if message.finishReason != "content_filter" {
                items.append(menuAction("朗读回答", "speaker.wave.2", enabled: !model.isVoiceBusy && !model.isGenerating) { readout.toggle(message, model: model) })
            }
        }
        items.append(deleteMenuItem)
        return items
    }

    private var webActivityActive: Bool {
        message.searchProgress?.isActive == true || message.activityTrace?.items.contains(where: { $0.kind != .reasoning && $0.active }) == true
    }

    private var thinkingActive: Bool {
        message.status == .streaming && !message.reasoning.isEmpty && message.text.isEmpty && message.activityTrace?.finishedAt == nil
    }

    private var assistant: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let tools = message.syncTools, !tools.isEmpty {
                Label(L10n.text("在 Mac 上使用了：\(tools)"), systemImage: "wrench.and.screwdriver")
                    .font(.footnote).foregroundStyle(CoveyColor.stone)
            }
            if !message.reasoning.isEmpty {
                Button {
                    CoveyHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { reasoningExpanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        if thinkingActive {
                            TimelineView(.periodic(from: .now, by: 1)) { context in thinkingTitle(at: context.date) }
                        } else { thinkingTitle(at: .now) }
                        Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                            .rotationEffect(.degrees(reasoningExpanded ? 90 : 0))
                    }.font(.subheadline).foregroundStyle(CoveyColor.stone).frame(minHeight: 36)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("reasoning-disclosure")
                .accessibilityLabel(L10n.text("思考过程"))
                if reasoningExpanded {
                    activityRows.transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -5)))
                }
            } else if message.activityTrace?.items.isEmpty == false || message.searchProgress != nil || !sources.isEmpty {
                activityRows
            }

            if !message.text.isEmpty {
                Group {
                    if selectingText, let selectedText {
                        InlineMessageTextSelection(text: selectedText, isSelecting: $selectingText)
                    } else {
                        MarkdownContent(text: message.text, anchorScope: message.id, reflowLayout: reflowLayout).equatable()
                            .contentShape(Rectangle())
                            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
                            .modifier(MessageLongPressMenu(timestamp: message.createdAt, actions: { replyMenuItems }))
                    }
                }
            }
            if let imageID = message.imageID { GeneratedChatImageView(id: imageID) }

            if !sources.isEmpty {
                Button { showSources(sources) } label: {
                    HStack(spacing: 8) {
                        HStack(spacing: -7) {
                            ForEach(Array(sources.prefix(3).enumerated()), id: \.offset) { _, source in ReplySourceIcon(citation: source) }
                        }
                        Text(L10n.text("\(sources.count) 个网页")).font(.footnote)
                    }
                    .foregroundStyle(CoveyColor.stone).padding(.horizontal, 12).frame(minHeight: 44)
                    .overlay { Capsule().stroke(CoveyColor.line, lineWidth: 0.7) }
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("参考来源"))
            }

            if reachedLengthLimit {
                Text(L10n.text("回答达到长度限制，内容可能不完整。"))
                    .font(.footnote)
                    .foregroundStyle(CoveyColor.stone)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if message.status == .streaming {
                if !thinkingActive && !webActivityActive {
                    ReplyGenerationDots().accessibilityLabel(isStopping ? L10n.text("正在停止…") : L10n.text("生成中…"))
                }
            } else {
                messageActions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Covey 的回答"))
    }

    private func thinkingTitle(at date: Date) -> Text {
        if let trace = message.activityTrace {
            let seconds = trace.elapsed(at: date)
            return Text(thinkingActive ? L10n.text("思考中（用时 \(seconds) 秒）") : L10n.text("已思考（用时 \(seconds) 秒）"))
                .monospacedDigit()
        }
        return Text(thinkingActive ? L10n.text("思考中") : L10n.text("已思考"))
    }

    @ViewBuilder private var activityRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let trace = message.activityTrace, !trace.items.isEmpty {
                ForEach(trace.items) { item in
                    activityRow(item)
                }
            } else {
                // Legacy records have no event chronology or reliable durations.
                if !message.reasoning.isEmpty {
                    activityRow(ReplyActivity(id: message.id, kind: .reasoning, text: message.reasoning))
                }
                if let progress = message.searchProgress {
                    activityRow(ReplyActivity(kind: progress.phase == .reading ? .browse : .search,
                        text: progress.query ?? "", count: progress.sourceCount, citations: sources, active: message.status == .streaming && progress.isActive))
                } else if !sources.isEmpty {
                    activityRow(ReplyActivity(kind: .search, count: sources.count, citations: sources))
                }
            }
        }.font(.subheadline).foregroundStyle(CoveyColor.stone)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reply-activity-timeline")
    }

    @ViewBuilder private func activityRow(_ item: ReplyActivity) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: item.kind == .reasoning ? "circle.fill" : item.kind == .search ? "magnifyingglass" : "doc.text")
                .font(.system(size: item.kind == .reasoning ? 5 : 15))
                .frame(width: 18, height: 26).accessibilityHidden(true)
            if item.kind == .reasoning {
                MarkdownContent(text: item.text, subdued: true, anchorScope: item.id, reflowLayout: reflowLayout).equatable()
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Button { showSources(item.citations) } label: {
                        HStack(spacing: 8) {
                            activityLabel(item)
                            if !item.citations.isEmpty {
                                HStack(spacing: -6) {
                                    ForEach(Array(item.citations.prefix(4).enumerated()), id: \.offset) { _, source in ReplySourceIcon(citation: source) }
                                }
                            }
                            if item.active { ProgressView().controlSize(.mini) }
                            if item.failed { Image(systemName: "exclamationmark.circle").font(.caption) }
                        }.frame(minHeight: 32, alignment: .leading)
                    }.buttonStyle(.plain).disabled(item.citations.isEmpty)
                        .accessibilityIdentifier(item.active ? "search-progress" : "completed-web-activity")
                    if item.active, !item.text.isEmpty { Text(item.text).font(.caption).lineLimit(2) }
                }
            }
        }
        .padding(.bottom, 12)
        .background(alignment: .topLeading) {
            GeometryReader { geometry in
                Rectangle().fill(CoveyColor.line).frame(width: 1, height: max(0, geometry.size.height - 28))
                    .offset(x: 8.5, y: 27)
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private func activityLabel(_ item: ReplyActivity) -> Text {
        if item.active { return Text(item.kind == .browse ? L10n.text("正在读取网页…") : L10n.text("正在搜索网页…")) }
        if let count = item.count {
            return Text(item.kind == .browse ? L10n.text("已浏览 \(count) 个页面") : L10n.text("搜索到 \(count) 个网页"))
        }
        return Text(item.kind == .browse ? L10n.text("浏览网页") : L10n.text("联网搜索"))
    }

    private func showSources(_ subset: [ChatCitation]) {
        guard !subset.isEmpty else { return }
        CoveyHaptics.tap(); selectedSources = subset; sourcesPresented = true
    }

    private var sources: [ChatCitation] {
        var seen = Set<String>()
        return (message.citations ?? []).filter { $0.safeURL != nil && seen.insert($0.url).inserted }
    }

    private var messageActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                replyVersions
                replyActionButtons
                stoppedLabel
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 2) {
                replyVersions
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44, maximum: 44), spacing: 0)], alignment: .leading, spacing: 2) {
                    replyActionButtons
                }
                stoppedLabel
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.plain)
        .foregroundStyle(CoveyColor.stone)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reply-action-toolbar")
    }

    @ViewBuilder
    private var replyVersions: some View {
        if message.replyVersionCount > 1 {
            HStack(spacing: 0) {
                Button { selectVersion(message.replyVersionIndex - 1) } label: {
                    Image(systemName: "chevron.backward").frame(width: 44, height: 44)
                }
                .disabled(model.isGenerating || message.replyVersionIndex == 0)
                .accessibilityLabel(L10n.text("上一个回答"))
                Text("\(message.replyVersionIndex + 1) / \(message.replyVersionCount)")
                    .font(.footnote.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("reply-version-position")
                Button { selectVersion(message.replyVersionIndex + 1) } label: {
                    Image(systemName: "chevron.forward").frame(width: 44, height: 44)
                }
                .disabled(model.isGenerating || message.replyVersionIndex + 1 == message.replyVersionCount)
                .accessibilityLabel(L10n.text("下一个回答"))
            }
            .padding(.trailing, 6)
        }
    }

    @ViewBuilder
    private var replyActionButtons: some View {
        if !message.text.isEmpty {
            Button {
                CoveyHaptics.tap(); UIPasteboard.general.string = message.text; copied = true
            } label: { actionIcon(copied ? "checkmark" : "doc.on.doc", selected: copied)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: copied)
            }
            .accessibilityLabel(copied ? L10n.text("已复制回答") : L10n.text("复制回答"))
            .modifier(MessageLongPressMenu(actions: { [menuAction("选择文本", "text.cursor", action: beginTextSelection)] }))
        }
        if message.status == .complete && !message.text.isEmpty {
            Button { submitHelpful() } label: {
                actionIcon(message.feedback?.rating == 1 ? "hand.thumbsup.fill" : "hand.thumbsup", selected: message.feedback?.rating == 1)
            }
            .accessibilityLabel(L10n.text("有帮助"))
            .disabled(feedbackBusy || model.isGenerating)
            Button { CoveyHaptics.tap(); reporting = false; feedbackPresented = true } label: {
                actionIcon(message.feedback?.rating == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown", selected: message.feedback?.rating == -1)
            }
            .accessibilityLabel(L10n.text("没帮助"))
            .disabled(feedbackBusy || model.isGenerating)
        }
        if message.status == .complete && message.finishReason != "content_filter" && !message.text.isEmpty {
            ChatReadoutButton(controller: readout, message: message)
        }
        Button(action: retry) { actionIcon("arrow.clockwise") }
            .accessibilityLabel(L10n.text("重新生成"))
            .disabled(!canRetry || feedbackBusy)
        if model.canUseAccount && model.appleCapabilities.localModel && !message.text.isEmpty {
            Menu {
                Button(L10n.text("总结这条回答")) { model.performAppleAssistance(.summary, text: message.text) }
                Button(L10n.text("提取待办")) { model.performAppleAssistance(.tasks, text: message.text) }
            } label: { actionIcon("sparkles") }
            .disabled(model.isGenerating || model.isAppleBusy)
            .accessibilityLabel(L10n.text("使用 Apple 智能整理回答"))
        }
    }

    @ViewBuilder
    private var stoppedLabel: some View {
        if message.status == .stopped {
            Text(L10n.text("已停止")).font(.caption).padding(.trailing, 4)
        }
    }

    private func actionIcon(_ name: String, selected: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: 16))
            .foregroundStyle(selected ? CoveyColor.ink : CoveyColor.stone)
            .frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle())
    }

    private func selectVersion(_ index: Int) {
        CoveyHaptics.selection(); readout.stop()
        Task { await model.selectReplyVersion(messageID: message.id, index: index) }
    }

    private func submitHelpful() {
        guard !feedbackBusy else { return }
        CoveyHaptics.tap(); feedbackBusy = true
        let rating = message.feedback?.rating == 1 ? 0 : 1
        Task { @MainActor in
            defer { feedbackBusy = false }
            do {
                try await model.submitReplyFeedback(messageID: message.id, rating: rating)
                CoveyHaptics.success(); model.banner = L10n.text("反馈已提交")
            } catch {
                if !(error is CancellationError), (error as? URLError)?.code != .cancelled { model.show(error) }
            }
        }
    }

    private var reachedLengthLimit: Bool {
        message.status == .complete && ["length", "max_tokens", "max_output_tokens"].contains(message.finishReason ?? "")
    }
}

private struct MarkdownContent: View, Equatable {
    var text: String
    var subdued = false
    var anchorScope: UUID? = nil
    var reflowLayout: ChatReflowLayout? = nil
    private let renderLanguageID = L10n.locale.identifier

    var body: some View {
        let blocks = MarkdownRenderCache.blocks(for: text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(layoutRows(for: blocks)) { row in
                if let block = row.block {
                    blockView(block)
                        .padding(.top, Self.spacing(before: row.id, in: blocks))
                        .anchorPreference(key: ChatParagraphAnchors.self, value: .bounds) { anchor in
                            guard let anchorScope else { return [:] }
                            let id = ChatParagraphID(messageID: anchorScope, reasoning: subdued, index: row.id)
                            if let reflowLayout, id != reflowLayout.readingAnchor { return [:] }
                            return [id: anchor]
                        }
                } else {
                    Color.clear.frame(height: row.height).accessibilityHidden(true)
                }
            }
        }
        .font(subdued ? .subheadline : .body)
        .foregroundStyle(subdued ? CoveyColor.stone : CoveyColor.ink)
        .lineSpacing(subdued ? 4 : 6)
        .textSelection(.disabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return .discarded }
            CoveyHaptics.tap()
            return .systemAction
        })
    }

    static func selectionText(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        let blocks = MarkdownRenderCache.blocks(for: text)
        for (index, block) in blocks.enumerated() {
            var value: String, style: UIFont.TextStyle = .body, color: UIColor = .label
            var code = false
            switch block {
            case .paragraph(let content): value = content
            case .heading(let level, let content): value = content; style = level == 1 ? .title2 : level == 2 ? .title3 : .headline
            case .list(let marker, let content): value = marker + "  " + content
            case .quote(let content): value = content; color = .secondaryLabel
            case .code(_, let content): value = content; style = .subheadline; code = true
            case .table(let table): value = table.plainText
            case .rule: value = "—"
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = code ? 3 : 6
            paragraph.paragraphSpacing = index + 1 == blocks.count ? 0 : spacing(before: index + 1, in: blocks)
            let baseFont = UIFont.preferredFont(forTextStyle: style)
            let inline = code ? AttributedString(value) : ((try? AttributedString(markdown: value,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value))
            for run in inline.runs {
                var font = baseFont
                let intent = run.inlinePresentationIntent ?? []
                if code || intent.contains(.code) { font = .monospacedSystemFont(ofSize: baseFont.pointSize, weight: .regular) }
                var traits = font.fontDescriptor.symbolicTraits
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) { font = UIFont(descriptor: descriptor, size: font.pointSize) }
                var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
                if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link, ["https", "http"].contains(link.scheme?.lowercased() ?? "") {
                    attributes[.link] = link; attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                result.append(NSAttributedString(string: String(inline.characters[run.range]), attributes: attributes))
            }
            if index + 1 < blocks.count { result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .paragraphStyle: paragraph])) }
        }
        return result
    }

    private struct LayoutRow: Identifiable {
        let id: Int
        let block: MarkdownBlock?
        let height: CGFloat
    }

    private func layoutRows(for blocks: [MarkdownBlock]) -> [LayoutRow] {
        guard let anchorScope, let reflowLayout else {
            return blocks.enumerated().map { LayoutRow(id: $0.offset, block: $0.element, height: 0) }
        }
        var rows: [LayoutRow] = []
        var deferredStart: Int?
        var deferredHeight: CGFloat = 0
        for (index, block) in blocks.enumerated() {
            let id = ChatParagraphID(messageID: anchorScope, reasoning: subdued, index: index)
            if let height = reflowLayout.deferredHeight(for: id) {
                if deferredStart == nil { deferredStart = index }
                deferredHeight += height
            } else {
                if let start = deferredStart {
                    rows.append(LayoutRow(id: start, block: nil, height: deferredHeight))
                    deferredStart = nil; deferredHeight = 0
                }
                rows.append(LayoutRow(id: index, block: block, height: 0))
            }
        }
        if let start = deferredStart {
            rows.append(LayoutRow(id: start, block: nil, height: deferredHeight))
        }
        #if DEBUG
        if CommandLine.arguments.contains("--sidebar-layout-metrics") {
            print("CHAT_REFLOW_ROWS paragraphs=\(blocks.count) layout_rows=\(rows.count)")
        }
        #endif
        return rows
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .paragraph(let value):
            Text(inline(value))
                .tint(CoveyColor.accentText)
        case .heading(let level, let value):
            Text(inline(value))
                .font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
        case .list(let marker, let value):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: marker)
                    .monospacedDigit()
                    .foregroundStyle(CoveyColor.stone)
                    .frame(minWidth: 18, alignment: .trailing)
                Text(inline(value))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tint(CoveyColor.accentText)
            }
        case .quote(let value):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(CoveyColor.line)
                    .frame(width: 3)
                Text(inline(value))
                    .foregroundStyle(CoveyColor.stone)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tint(CoveyColor.accentText)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let value):
            CodeBlockView(language: language, code: value)
        case .table(let table):
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(Array(([table.headers] + table.rows).enumerated()), id: \.offset) { index, cells in
                        GridRow {
                            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                                Text(inline(cell)).fontWeight(index == 0 ? .semibold : .regular)
                                    .frame(minWidth: 100, maxWidth: 300, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 10)
                                    .background(index == 0 ? CoveyColor.chrome : CoveyColor.paper)
                                    .overlay(alignment: .bottom) { Rectangle().fill(CoveyColor.line).frame(height: 0.5) }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(CoveyColor.line, lineWidth: 0.5) }
            }.accessibilityIdentifier("markdown-table")
        case .rule:
            Divider()
        }
    }

    private static func spacing(before index: Int, in blocks: [MarkdownBlock]) -> CGFloat {
        guard index > 0 else { return 0 }
        switch (blocks[index - 1], blocks[index]) {
        case (.list, .list): return 6
        case (.quote, .quote): return 4
        case (.heading, _): return 8
        case (_, .heading): return 22
        default: return 14
        }
    }

    private func inline(_ value: String) -> AttributedString {
        MarkdownRenderCache.inline(value) {
        var result = (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)
        for run in result.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                result[run.range].font = Font.system(.callout, design: .monospaced)
                result[run.range].backgroundColor = CoveyColor.card
            }
            if run.link != nil {
                result[run.range].foregroundColor = CoveyColor.accentText
                result[run.range].underlineStyle = Text.LineStyle(pattern: .solid, color: CoveyColor.accentText)
            }
        }
        return result
        }
    }
}

private struct CodeBlockView: View {
    var language: String
    var code: String
    private let renderLanguageID = L10n.locale.identifier
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(verbatim: language.isEmpty ? L10n.text("代码") : language)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(CoveyColor.stone)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    CoveyHaptics.tap()
                    UIPasteboard.general.string = code
                    copied = true
                } label: {
                    Label(copied ? L10n.text("已复制") : L10n.text("复制代码"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? CoveyColor.accentText : CoveyColor.stone)
                .accessibilityLabel(copied ? L10n.text("代码已复制") : L10n.text("复制代码"))
                ShareLink(item: code) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel(L10n.text("分享代码"))
            }
            .padding(.horizontal, 14)
            .background(CoveyColor.chrome.opacity(0.35))
            Divider()
            ScrollView(.horizontal) {
                Text(verbatim: code)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(CoveyColor.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.disabled)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(CoveyColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onChange(of: code) { _, _ in copied = false }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            copied = false
        }
    }
}

private enum MarkdownBlock {
    case paragraph(String)
    case heading(Int, String)
    case list(String, String)
    case quote(String)
    case code(String, String)
    case table(MarkdownTable)
    case rule

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var fence: Character?
        var fenceLength = 0
        var language = ""
        var code: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: "\n")
            if let table = MarkdownTable.parse(text) { blocks.append(.table(table)) }
            else { blocks.append(.paragraph(text)) }
            paragraph.removeAll(keepingCapacity: true)
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                let prefix = trimmed.prefix { $0 == marker }
                if prefix.count >= fenceLength && trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces).isEmpty {
                    blocks.append(.code(language, code.joined(separator: "\n")))
                    code.removeAll(keepingCapacity: true)
                    fence = nil
                } else {
                    code.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~"), let marker = trimmed.first {
                flushParagraph()
                fence = marker
                fenceLength = trimmed.prefix { $0 == marker }.count
                language = String(trimmed.dropFirst(fenceLength).trimmingCharacters(in: .whitespaces).prefix(40))
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                flushParagraph()
                blocks.append(.heading(hashes, String(trimmed.dropFirst(hashes + 1))))
            } else if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.rule)
            } else if trimmed.hasPrefix(">") {
                flushParagraph()
                blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flushParagraph()
                blocks.append(.list("•", String(trimmed.dropFirst(2))))
            } else {
                let digits = trimmed.prefix { $0.isNumber }.count
                let remainder = trimmed.dropFirst(digits)
                if (1...9).contains(digits),
                   remainder.hasPrefix(". ") || remainder.hasPrefix(") ") {
                    flushParagraph()
                    blocks.append(.list(String(trimmed.prefix(digits + 1)), String(trimmed.dropFirst(digits + 2))))
                } else {
                    paragraph.append(line)
                }
            }
        }
        flushParagraph()
        if fence != nil { blocks.append(.code(language, code.joined(separator: "\n"))) }
        if blocks.isEmpty && !text.isEmpty { blocks.append(.paragraph(text)) }
        return blocks
    }
}

private struct ReplyGenerationDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.3, paused: reduceMotion)) { context in
            let active = Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 3
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    Circle().fill(CoveyColor.stone).frame(width: 5, height: 5)
                        .opacity(reduceMotion || active == index ? 0.85 : 0.25)
                }
            }.frame(height: 24)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("reply-generation-dots")
    }
}

@MainActor
private enum MarkdownRenderCache {
    private final class Blocks: NSObject { let value: [MarkdownBlock]; init(_ value: [MarkdownBlock]) { self.value = value } }
    private final class Inline: NSObject { let value: AttributedString; init(_ value: AttributedString) { self.value = value } }
    private static let parsed: NSCache<NSString, Blocks> = {
        let cache = NSCache<NSString, Blocks>(); cache.countLimit = 32; cache.totalCostLimit = 2 * 1024 * 1024; return cache
    }()
    private static let styled: NSCache<NSString, Inline> = {
        let cache = NSCache<NSString, Inline>(); cache.countLimit = 1024; cache.totalCostLimit = 4 * 1024 * 1024; return cache
    }()
    static func blocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let cached = parsed.object(forKey: key) { return cached.value }
        let value = MarkdownBlock.parse(text)
        parsed.setObject(Blocks(value), forKey: key, cost: text.utf8.count)
        return value
    }
    static func inline(_ text: String, make: () -> AttributedString) -> AttributedString {
        let key = text as NSString
        if let cached = styled.object(forKey: key) { return cached.value }
        let value = make(); styled.setObject(Inline(value), forKey: key, cost: text.utf8.count * 2)
        return value
    }
    static func clear() { parsed.removeAllObjects(); styled.removeAllObjects() }
}

private extension View {
    func erasedChatView() -> AnyView { AnyView(self) }
}
