import SwiftUI
import UIKit
import ImagePlayground
import AVFoundation

struct ChatView: View {
    var onToggleHistory: (() -> Void)? = nil
    var usesOverlayHistory = true
    var historyToggleLabel = L10n.text("聊天历史")
    var sidebarInteractionActive = false
    var interactionAllowed = true
    var headerClearance: AppHeaderClearance? = nil
    var messageLayoutWidth: CGFloat? = nil
    var layoutTransitionActive = false
    @ObservedObject var scrollController = ChatScrollController()

    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appWindowLayout) private var windowLayout
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var inheritedEnabled
    @Environment(\.mobileRecorderFactory) private var recorderFactory
    @StateObject private var voice = MobileVoiceController()
    @StateObject private var composerVoiceRegions = ComposerVoiceRegions()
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
    @State private var headerHeight: CGFloat = 76
    @State private var composerHeight: CGFloat = 130
    @State private var pageFooterHeight: CGFloat = 15
    @State private var keyboardVisible = false
    private var reservedFooterHeight: CGFloat { keyboardVisible ? 0 : pageFooterHeight }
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
    private var canFollowBottom: Bool {
        followsBottom && !scrollController.isAnimatingMessageJump && !layoutTransitionActive && !voiceOverEnabled && !isUserScrolling && !scrollController.isUserInteracting && !messages.isEmpty
    }

    var body: some View {
        GeometryReader { container in
            let readingHeight = max(0, container.size.height - headerHeight - composerHeight - reservedFooterHeight)
            ScrollViewReader { proxy in
                ZStack(alignment: .top) {
                    ScrollView {
                        Group {
                            if model.isBootstrapping {
                                ProgressView()
                                    .accessibilityLabel(L10n.text("正在打开本机记录"))
                                    .frame(maxWidth: .infinity, minHeight: readingHeight)
                            } else if messages.isEmpty {
                                NowView().frame(minHeight: readingHeight)
                            } else {
                                VStack(alignment: .leading, spacing: ToraLayout.messageSpacing) {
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
                                .frame(maxWidth: ToraLayout.contentWidth)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, ToraLayout.pageInset)
                                .padding(.top, 20)
                                .padding(.bottom, 24)
                            }
                        }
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
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                    }
                    .scrollEdgeEffectStyle(.soft, for: .top)
                    .scrollDismissesKeyboard(.interactively)
                    .defaultScrollAnchor(messages.isEmpty ? .top : .bottom, for: .initialOffset)
                    .defaultScrollAnchor(.top, for: .alignment)
                    .defaultScrollAnchor(.top, for: .sizeChanges)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY < 72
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
                              !isUserScrolling, !scrollController.isUserInteracting,
                              interaction == scrollController.interactionGeneration else { return }
                        proxy.scrollTo(bottomID, anchor: .bottom)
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
                        LinearGradient(colors: [ToraColor.paper.opacity(0), ToraColor.paper], startPoint: .top, endPoint: .bottom)
                            .frame(height: composerHeight + reservedFooterHeight)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }

                }
                .overlay(alignment: .bottom) {
                    composer
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
                        .padding(.bottom, reservedFooterHeight)
                }
                .overlay(alignment: .bottomTrailing) {
                    // A sibling of the scroll view stays tappable while its pan is decelerating.
                    if !isNearBottom && !messages.isEmpty {
                        Button {
                            ToraHaptics.tap()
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
                        .padding(.trailing, max(0, (container.size.width - ToraLayout.composerWidth) / 2) + 6)
                        .padding(.bottom, composerHeight + reservedFooterHeight + 12)
                    }
                }
            }
        }
        .background(ToraColor.paper)
        .preference(key: VoiceRecordingAppearanceKey.self, value: voice.isCapturing ? voice.phase == .cancelling : nil)
        .overlay(alignment: .bottom) {
            if voice.isCapturing { VoiceRecordingOverlay(controller: voice).transition(.opacity) }
        }
        .overlay(alignment: .bottom) {
            if !keyboardVisible {
            Text(L10n.text("AI可能会出错 请注意辨别"))
                .font(.caption2).foregroundStyle(ToraColor.stone)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("chat-ai-disclaimer")
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageFooterHeight = $0 }
                .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
            guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = scrollController.scrollView?.window else { return }
            let local = window.convert(frame, from: window.screen.coordinateSpace)
            keyboardVisible = !window.bounds.intersection(local).isEmpty && local.height > 0
        }
        .onReceive(NotificationCenter.default.publisher(for: .toraDismissInlineSelection)) { notification in
            guard let window = notification.object as? UIWindow, window === scrollController.scrollView?.window else { return }
            selectingMessageID = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .onAppear { voice.configure(recorderFactory) }
        .onDisappear { scrollController.cancelMessageJump(); cancelEditing(); voice.cancel(model: model, leaveMode: true); readout.invalidate(); MarkdownRenderCache.clear(); ToraHaptics.suspendVoice() }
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
        .onChange(of: model.identityGeneration) { _, _ in readout.invalidate(); MarkdownRenderCache.clear() }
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
            readout.stop(); ToraHaptics.suspendVoice()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in ToraHaptics.prepareVoice() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { _ in
            readout.stop()
            if voice.isCapturing { voice.cancel(model: model); model.banner = L10n.text("录音被系统中断，请重试。") }
        }
        .onChange(of: model.sheet) { _, destination in
            if destination != nil { setComposerFocus(false); voice.cancel(model: model) }
        }
        .onChange(of: sidebarInteractionActive) { _, active in
            if active { setComposerFocus(false); voice.cancel(model: model) }
        }
        .imagePlaygroundSheet(isPresented: $showsImagePlayground) { url in
            Task { await model.addGeneratedImage(from: url) }
        }
        .onChange(of: model.canUseAccount) { _, allowed in if !allowed { cancelEditing(); showsImagePlayground = false; readout.invalidate(); MarkdownRenderCache.clear() } }
        .onChange(of: model.supportsImageGeneration) { _, supported in if !supported { showsImagePlayground = false } }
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
            ToraHaptics.tap(); readout.stop()
            if message.id == messages.last?.id { followsBottom = true; scrollRequest += 1 }
            else { pauseFollowing() }
            model.regenerateReply(message.id)
        }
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

        }
    }

    private var primaryHeader: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    if usesOverlayHistory { setComposerFocus(false) }
                    voice.cancel(model: model)
                    if let onToggleHistory { onToggleHistory() }
                    else { ToraHaptics.selection(); model.sheet = .history }
                } label: {
                    Image(systemName: usesOverlayHistory ? "line.3.horizontal.decrease" : "sidebar.left")
                }
                .buttonStyle(ChromeButtonStyle())
                .accessibilityLabel(historyToggleLabel)
                .accessibilityIdentifier("chat-history-toggle")
                .keyboardShortcut("s", modifiers: [.control, .command])
                .disabled(model.isBootstrapping || model.isStopping || isStartingConversation)

                Spacer(minLength: 0)
                if let title = model.conversation?.title {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ToraColor.stone)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)

                headerActions
            }
        }
        .padding(.leading, 22 + CGFloat(headerClearance?.leading ?? 0))
        .padding(.trailing, 16 + CGFloat(headerClearance?.trailing ?? windowLayout.headerTrailingInset))
        .padding(.top, 22)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .environment(\.layoutDirection, .leftToRight)
    }

    private var headerActions: some View {
        HStack(spacing: 0) {
            Button {
                ToraHaptics.selection()
                model.autoReadReplies.toggle()
            } label: {
                Image(systemName: model.autoReadReplies ? "speaker.wave.2" : "speaker.slash")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("自动朗读"))
            .accessibilityValue(model.autoReadReplies ? L10n.text("已开启") : L10n.text("已关闭"))
            .accessibilityHint(L10n.text("自动朗读新完成的回答"))
            .accessibilityIdentifier("chat-auto-readout")
            .accessibilityAddTraits(model.autoReadReplies ? .isSelected : [])
            .disabled(!model.canUseAccount || model.isBootstrapping || model.isSigningOut)

            Button(action: startNewConversation) {
                Image(systemName: "square.and.pencil")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("新对话"))
            .accessibilityIdentifier("chat-new-conversation")
            .keyboardShortcut("n", modifiers: .command)
            .accessibilityHint(model.isGenerating ? L10n.text("停止当前回答并开始新对话") : L10n.text("开始一段新的聊天"))
            .disabled(model.isBootstrapping || model.isStopping || isStartingConversation)
        }
        .buttonStyle(.plain)
        .font(.system(size: 18, weight: .regular))
        .foregroundStyle(ToraColor.ink)
        .padding(.horizontal, 2)
        .glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-header-actions")
    }

    private var messages: [ChatMessage] { model.conversation?.messages ?? [] }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                if editingMessage != nil {
                    HStack {
                        Text(L10n.text("修改输入")).font(.subheadline.weight(.medium))
                        Spacer()
                        Button {
                            ToraHaptics.tap(); cancelEditing()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .background(ToraColor.mist, in: Circle())
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(submittingEdit)
                        .accessibilityLabel(L10n.text("取消修改"))
                    }
                    .foregroundStyle(ToraColor.stone)
                    .padding(.leading, 14).padding(.trailing, 4)
                    .background(ToraColor.mist.opacity(0.6), in: UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
                    .padding(6)
                    .composerVoiceControl(composerVoiceRegions)
                    .accessibilityIdentifier("user-message-edit-header")
                }
                if !composerAttachments.isEmpty {
                    MobileAttachmentStrip(attachments: composerAttachments, removable: editingMessage == nil)
                        .composerVoiceControl(composerVoiceRegions)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                if voice.modeEnabled && !hasDraftContent && editingMessage == nil {
                    HoldToSpeakInput(controller: voice, onBegin: readout.stop)
                        .padding(.horizontal, 18)

                } else {
                    ZStack(alignment: .topLeading) {
                        if composerText.wrappedValue.isEmpty {
                            Text(model.isImageWorkspace ? L10n.text("描述图像") : L10n.text("输入文字或按住说话")).font(.body).foregroundStyle(ToraColor.stone)
                                .lineLimit(1).minimumScaleFactor(0.85)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                        ChatTextInput(text: composerText, focus: composerFocus,
                            isEnabled: !submittingEdit && interactionAllowed && model.canUseAccount && !model.isBootstrapping && !model.isSigningOut && !isStartingConversation && (!model.isVoiceBusy || voice.isCapturing),
                            writingTools: model.supportsWritingTools,
                            maximumLines: dynamicTypeSize.isAccessibilitySize ? 2 : 5, send: send,
                            isRecording: voice.isCapturing, allowsVoiceHold: editingMessage == nil,
                            voiceRegions: composerVoiceRegions)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 15)
                    .frame(minWidth: 44, minHeight: 52)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded {
                        if interactionAllowed && model.canUseAccount && !model.isVoiceBusy {
                            setComposerFocus(true)
                        }
                    })
                }

                if voice.modeEnabled && !hasDraftContent && editingMessage == nil {
                    Rectangle()
                        .fill(ToraColor.line.opacity(0.65))
                        .frame(height: 0.5)
                        .padding(.horizontal, 16)
                        .accessibilityHidden(true)
                }

                HStack(alignment: .center, spacing: 8) {
                    modelButton.composerVoiceControl(composerVoiceRegions)
                    webSearchButton.composerVoiceControl(composerVoiceRegions)
                    appleMenu.composerVoiceControl(composerVoiceRegions)
                    Spacer(minLength: 0)
                    Group {
                        MobileUploadButton().disabled(editingMessage != nil)
                        if !model.draftAttachments.isEmpty && editingMessage == nil {
                            AttachmentVoiceHold(controller: voice) { readout.stop(); setComposerFocus(false) }
                        }
                        if model.isGenerating {
                            Button {
                                ToraHaptics.tap()
                                Task { await model.stopGeneration() }
                            } label: {
                                Group {
                                    if model.isStopping {
                                        ProgressView().controlSize(.small).tint(ToraColor.ink)
                                    } else {
                                        Image(systemName: "stop.fill")
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                }
                                .foregroundStyle(ToraColor.ink)
                                .frame(width: 36, height: 36)
                                .background(ToraColor.mist, in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(model.isStopping)
                            .accessibilityLabel(model.isStopping ? L10n.text("正在停止回答") : L10n.text("停止生成"))
                        } else if hasDraftContent || editingMessage != nil {
                            Button(action: send) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(canSubmit ? ToraColor.accentForeground : ToraColor.stone)
                                    .frame(width: 36, height: 36)
                                    .background(canSubmit ? ToraColor.accent : ToraColor.mist, in: Circle())
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSubmit)
                            .keyboardShortcut(.return, modifiers: .command)
                            .accessibilityLabel(L10n.text("发送消息"))
                            .accessibilityIdentifier(editingMessage == nil ? "chat-send" : "user-message-edit-send")
                        } else {
                            MobileVoiceInput(controller: voice) { mode in if mode { readout.stop() }; setComposerFocus(!mode) }
                        }
                    }.composerVoiceControl(composerVoiceRegions)
                }
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .padding(.top, 8)
                .padding(.bottom, 8)
            }
            .glassEffect(.regular.tint(ToraColor.composer.opacity(0.18)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat-composer-surface")
            .composerVoiceSurface(composerVoiceRegions)
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .gesture(ComposerVoiceGesture(
                enabled: inheritedEnabled && interactionAllowed && model.canUseAccount && !model.isGenerating && !model.isAppleBusy &&
                    !model.isBootstrapping && !model.isSigningOut && !model.isImportingAttachments &&
                    !isStartingConversation && editingMessage == nil && (!model.isVoiceBusy || voice.isCapturing),
                capturing: voice.isCapturing, regions: composerVoiceRegions,
                began: { voice.begin(model: model, fromEditor: true) { readout.stop(); setComposerFocus(false) } },
                moved: { voice.drag(vertical: $0) }, ended: { voice.release(model: model) },
                cancelled: { voice.cancel(model: model) }))

            if let error = model.mediaValidationError {
                Text(error).font(.caption).foregroundStyle(ToraColor.stone).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            if let notice = composerNotice {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(notice.message)
                        .font(.caption)
                        .foregroundStyle(ToraColor.stone)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let title = notice.actionTitle, let action = notice.action {
                        Button(title) { perform(action) }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ToraColor.accentText)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: 44, minHeight: 44)
                            .disabled(model.isGenerating || model.isRefreshingModels)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: ToraLayout.composerWidth)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat-input-composer")
    }

    private var modelButton: some View {
        Button {
            ToraHaptics.tap()
            setComposerFocus(false)
            model.sheet = .models
        } label: {
            HStack(spacing: 5) {
                ModelBrandIcon(model: model.selectedModel, size: 16)
                Text(model.isImageWorkspace ? model.selectedImageModel.shortName : model.selectedModel?.name ?? L10n.text("选择模型"))
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(ToraColor.accentText)
            .toraComposerPicker()
        }
        .buttonStyle(.plain)
        .disabled(model.isGenerating || model.isBootstrapping || model.isVoiceBusy || isStartingConversation)
        .accessibilityLabel(L10n.text("选择模型，当前为\(model.selectedModel?.name ?? L10n.text("未选择"))"))
        .accessibilityIdentifier("chat-model-picker")
    }

    @ViewBuilder
    private var webSearchButton: some View {
        if model.selectedModel != nil {
            Button {
                ToraHaptics.selection()
                Task { await model.setWebSearchEnabled(!model.webSearchEnabled) }
            } label: {
                Image(systemName: "globe")
                    .font(.system(size: 17))
                    .foregroundStyle(model.webSearchEnabled ? ToraColor.ink : ToraColor.stone)
                    .frame(width: 36, height: 32)
                    .background(model.webSearchEnabled ? ToraColor.mist : .clear, in: Capsule())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isGenerating || model.isVoiceBusy)
            .accessibilityLabel(L10n.text("联网搜索"))
            .accessibilityValue(model.webSearchEnabled ? L10n.text("已开启") : L10n.text("已关闭"))
        }
    }

    @ViewBuilder
    private var appleMenu: some View {
        if !model.isImageWorkspace && model.canUseAccount && (model.appleCapabilities.localModel || model.supportsImageGeneration) {
            if model.isAppleBusy {
                Button {
                    ToraHaptics.tap()
                    model.cancelAppleAssistance()
                } label: {
                    HStack(spacing: 6) { ProgressView().controlSize(.mini); Image(systemName: "xmark") }
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(L10n.text("停止 Apple 智能整理"))
            } else {
                Menu {
                    if model.appleCapabilities.localModel {
                        Button(L10n.text("润色草稿"), systemImage: "pencil.and.scribble") { model.performAppleAssistance(.rewrite) }
                            .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button(L10n.text("整理对话摘要"), systemImage: "text.alignleft") { model.performAppleAssistance(.summary) }
                            .disabled(model.conversation == nil)
                        Button(L10n.text("提取对话待办"), systemImage: "checklist") { model.performAppleAssistance(.tasks) }
                            .disabled(model.conversation == nil)
                        Button(L10n.text("智能命名对话"), systemImage: "textformat") { model.performAppleAssistance(.title) }
                            .disabled(model.conversation == nil)
                    }
                    if model.supportsImageGeneration {
                        Button(L10n.text("生成配图"), systemImage: "photo.badge.plus") {
                            ToraHaptics.tap()
                            setComposerFocus(false)
                            showsImagePlayground = true
                        }
                    }
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 16))
                        .foregroundStyle(ToraColor.ink)
                        .frame(width: 36, height: 32)
                        .glassEffect(.regular.interactive(), in: Capsule())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape([.interaction, .contextMenuPreview], Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .disabled(model.isGenerating || model.isVoiceBusy || model.isImportingAttachments || isStartingConversation)
                .accessibilityLabel(L10n.text("Apple 智能操作"))
            }
        }
    }

    private var canSubmit: Bool {
        if let editingMessage {
            return !submittingEdit && model.canEditUserMessage(editingMessage.id) && hasDraftContent
        }
        return !model.isCheckingImageQuota && model.canSend && !(!model.isImageWorkspace && model.selectedModel?.source == .official && model.needsVerification)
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
        guard !model.isImageWorkspace else { return nil }
        guard !model.isBootstrapping else { return nil }
        guard let selected = model.selectedModel else {
            guard model.conversation != nil else { return nil }
            return ComposerNotice(
                message: L10n.text("此对话的模型已不可用，请重新选择。"),
                actionTitle: L10n.text("选择模型"), action: .models
            )
        }
        if !selected.allowed {
            return ComposerNotice(message: L10n.text("当前模型不可用，请选择其他模型。"), actionTitle: L10n.text("选择模型"), action: .models)
        }
        if selected.source == .official {
            if model.account == nil {
                return ComposerNotice(message: L10n.text("使用官方模型需要登录 Tora。"), actionTitle: L10n.text("登录 Tora"), action: .login)
            }
            if model.account?.banned == true {
                return ComposerNotice(message: model.account?.banReason ?? L10n.text("此账号目前不可用。"), actionTitle: L10n.text("选择其他模型"), action: .models)
            }
            if !model.sessionVerified {
                return ComposerNotice(
                    message: model.isRefreshingModels ? L10n.text("正在确认账号连接…") : L10n.text("暂时无法确认账号连接，消息尚未发送。"),
                    actionTitle: model.isRefreshingModels ? nil : L10n.text("重试连接"), action: .refreshAccount
                )
            }
            if model.needsVerification {
                return ComposerNotice(message: L10n.text("使用官方模型前需要完成账号验证。"), actionTitle: L10n.text("完成验证"), action: .verification)
            }
        }
        if let effort = model.reasoningEffort, !selected.efforts.contains(effort) {
            return ComposerNotice(message: L10n.text("当前模型不支持已保存的思考强度，请重新选择模型。"), actionTitle: L10n.text("选择模型"), action: .models)
        }
        return nil
    }

    private func setComposerFocus(_ focused: Bool) { composerFocus = ChatTextFocus(focused: focused) }

    private func startNewConversation() {
        guard !isStartingConversation else { return }
        ToraHaptics.tap()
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
        ToraHaptics.tap()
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
        ToraHaptics.tap()
        setComposerFocus(false)
        switch action {
        case .models: model.sheet = .models
        case .login: model.sheet = .login
        case .verification: model.sheet = .verification
        case .refreshAccount: Task { await model.refreshAccount() }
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
                ToraHaptics.selection()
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

private struct ComposerNotice {
    enum Action { case models, login, verification, refreshAccount }
    var message: String
    var actionTitle: String?
    var action: Action?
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
                                        .font(.body).lineSpacing(4).foregroundStyle(ToraColor.ink)
                                        .textSelection(.disabled)
                                }
                            }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(ToraColor.userBubble, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .accessibilityLabel(L10n.text("你：\(message.text)"))
                                .modifier(MessageLongPressMenu(isEnabled: !selectingText, actions: { ownMessageMenuItems }))
                        }
                    }
                    if let attached = message.attachments, !attached.isEmpty {
                        MobileAttachmentStrip(attachments: attached)
                            .frame(maxWidth: 400, alignment: .trailing)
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
        .sheet(isPresented: $feedbackPresented) {
            ReplyFeedbackView(messageID: message.id, initial: message.feedback).environmentObject(model)
        }
        .sheet(isPresented: $sourcesPresented) { ReplySourcesView(citations: selectedSources ?? sources) }
        .onChange(of: message.replyVersionID) { _, _ in selectingText = false; selectedText = nil }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            copied = false
        }
    }

    private func beginTextSelection() {
        ToraHaptics.tap(); readout.stop()
        selectedText = message.role == .user
            ? NSAttributedString(string: message.text, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label])
            : MarkdownContent.selectionText(message.text)
        selectingText = true
    }

    private func menuAction(_ title: LocalizedPhrase, _ symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> UIAction {
        UIAction(title: L10n.text(title), image: UIImage(systemName: symbol), attributes: enabled ? [] : .disabled) { _ in action() }
    }

    private var ownMessageMenuItems: [UIMenuElement] {
        [menuAction("修改", "square.and.pencil", enabled: model.canEditUserMessage(message.id)) {
            ToraHaptics.tap(); readout.stop(); edit()
        }, menuAction("复制", "doc.on.doc") {
            ToraHaptics.tap(); UIPasteboard.general.string = message.text; model.banner = L10n.text("已复制")
        }, menuAction("选择文本", "text.cursor", action: beginTextSelection)]
    }

    private var replyMenuItems: [UIMenuElement] {
        var items: [UIMenuElement] = [
            menuAction("复制", "doc.on.doc") { UIPasteboard.general.string = message.text; copied = true; ToraHaptics.tap() },
            menuAction("选择文本", "text.cursor", action: beginTextSelection),
            menuAction("重新生成", "arrow.clockwise", enabled: canRetry && !feedbackBusy, action: retry)
        ]
        if message.status == .complete {
            items.append(menuAction("有帮助", "hand.thumbsup", enabled: !feedbackBusy && !model.isGenerating, action: submitHelpful))
            items.append(menuAction("没帮助", "hand.thumbsdown", enabled: !feedbackBusy && !model.isGenerating) { ToraHaptics.tap(); feedbackPresented = true })
            if message.finishReason != "content_filter" {
                items.append(menuAction("朗读回答", "speaker.wave.2", enabled: !model.isVoiceBusy && !model.isGenerating) { readout.toggle(message, model: model) })
            }
        }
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
            if !message.reasoning.isEmpty {
                Button {
                    ToraHaptics.tap()
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { reasoningExpanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        if thinkingActive {
                            TimelineView(.periodic(from: .now, by: 1)) { context in thinkingTitle(at: context.date) }
                        } else { thinkingTitle(at: .now) }
                        Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                            .rotationEffect(.degrees(reasoningExpanded ? 90 : 0))
                    }.font(.subheadline).foregroundStyle(ToraColor.stone).frame(minHeight: 36)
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
                            .modifier(MessageLongPressMenu(actions: { replyMenuItems }))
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
                    .foregroundStyle(ToraColor.stone).padding(.horizontal, 12).frame(minHeight: 44)
                    .overlay { Capsule().stroke(ToraColor.line, lineWidth: 0.7) }
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("参考来源"))
            }

            if message.status == .failed {
                Text(message.error ?? L10n.text("回答未完成，请重试。"))
                    .font(.footnote)
                    .foregroundStyle(ToraColor.danger)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if reachedLengthLimit {
                Text(L10n.text("回答达到长度限制，内容可能不完整。"))
                    .font(.footnote)
                    .foregroundStyle(ToraColor.stone)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if message.status == .streaming {
                if message.imageGeneration == true, model.isRenderingImage(message.id) {
                    ImageGenerationWaitingView()
                } else if (message.imageGeneration != true || message.text.isEmpty) && !thinkingActive && !webActivityActive {
                    ReplyGenerationDots().accessibilityLabel(isStopping ? L10n.text("正在停止…") : L10n.text("生成中…"))
                }
            } else {
                messageActions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("Tora 的回答"))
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
        }.font(.subheadline).foregroundStyle(ToraColor.stone)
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
                Rectangle().fill(ToraColor.line).frame(width: 1, height: max(0, geometry.size.height - 28))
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
        ToraHaptics.tap(); selectedSources = subset; sourcesPresented = true
    }

    private var sources: [ChatCitation] {
        var seen = Set<String>()
        return (message.citations ?? []).filter { $0.safeURL != nil && seen.insert($0.url).inserted }
    }

    private var messageActions: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                if message.replyVersionCount > 1 {
                    HStack(spacing: 0) {
                        Button { selectVersion(message.replyVersionIndex - 1) } label: {
                            Image(systemName: "chevron.backward").frame(width: 44, height: 44)
                        }
                        .disabled(model.isGenerating || message.replyVersionIndex == 0)
                        .accessibilityLabel(L10n.text("上一个回答"))
                        Text("\(message.replyVersionIndex + 1) / \(message.replyVersionCount)")
                            .font(.footnote.monospacedDigit()).fixedSize()
                            .accessibilityIdentifier("reply-version-position")
                        Button { selectVersion(message.replyVersionIndex + 1) } label: {
                            Image(systemName: "chevron.forward").frame(width: 44, height: 44)
                        }
                        .disabled(model.isGenerating || message.replyVersionIndex + 1 == message.replyVersionCount)
                        .accessibilityLabel(L10n.text("下一个回答"))
                    }.padding(.trailing, 6)
                }
                if !message.text.isEmpty {
                    Button {
                        ToraHaptics.tap(); UIPasteboard.general.string = message.text; copied = true
                    } label: { actionIcon(copied ? "checkmark" : "doc.on.doc", selected: copied) }
                    .accessibilityLabel(copied ? L10n.text("已复制回答") : L10n.text("复制回答"))
                    .modifier(MessageLongPressMenu(actions: { [menuAction("选择文本", "text.cursor", action: beginTextSelection)] }))
                }
                if message.status == .complete && !message.text.isEmpty {
                    Button { submitHelpful() } label: {
                        actionIcon(message.feedback?.rating == 1 ? "hand.thumbsup.fill" : "hand.thumbsup", selected: message.feedback?.rating == 1)
                    }
                    .accessibilityLabel(L10n.text("有帮助"))
                    .disabled(feedbackBusy || model.isGenerating)
                    Button { ToraHaptics.tap(); feedbackPresented = true } label: {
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
                if message.status == .stopped {
                    Text(L10n.text("已停止")).font(.caption).padding(.trailing, 4)
                }
            }
        }
        .scrollIndicators(.hidden).frame(height: 44)
        .buttonStyle(.plain).foregroundStyle(ToraColor.stone)
    }

    private func actionIcon(_ name: String, selected: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: 16))
            .foregroundStyle(selected ? ToraColor.ink : ToraColor.stone)
            .frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle())
    }

    private func selectVersion(_ index: Int) {
        ToraHaptics.selection(); readout.stop()
        Task { await model.selectReplyVersion(messageID: message.id, index: index) }
    }

    private func submitHelpful() {
        guard !feedbackBusy else { return }
        ToraHaptics.tap(); feedbackBusy = true
        let rating = message.feedback?.rating == 1 ? 0 : 1
        Task { @MainActor in
            defer { feedbackBusy = false }
            do {
                try await model.submitReplyFeedback(messageID: message.id, rating: rating)
                ToraHaptics.success(); model.banner = L10n.text("反馈已提交")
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
        .foregroundStyle(subdued ? ToraColor.stone : ToraColor.ink)
        .lineSpacing(subdued ? 4 : 6)
        .textSelection(.disabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return .discarded }
            ToraHaptics.tap()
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
                .tint(ToraColor.accentText)
        case .heading(let level, let value):
            Text(inline(value))
                .font(level == 1 ? .title2.weight(.semibold) : level == 2 ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
        case .list(let marker, let value):
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: marker)
                    .monospacedDigit()
                    .foregroundStyle(ToraColor.stone)
                    .frame(minWidth: 18, alignment: .trailing)
                Text(inline(value))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tint(ToraColor.accentText)
            }
        case .quote(let value):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(ToraColor.line)
                    .frame(width: 3)
                Text(inline(value))
                    .foregroundStyle(ToraColor.stone)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .tint(ToraColor.accentText)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let language, let value):
            CodeBlockView(language: language, code: value)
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
                result[run.range].backgroundColor = ToraColor.card
            }
            if run.link != nil {
                result[run.range].foregroundColor = ToraColor.accentText
                result[run.range].underlineStyle = Text.LineStyle(pattern: .solid, color: ToraColor.accentText)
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
                    .foregroundStyle(ToraColor.stone)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    ToraHaptics.tap()
                    UIPasteboard.general.string = code
                    copied = true
                } label: {
                    Label(copied ? L10n.text("已复制") : L10n.text("复制代码"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? ToraColor.accentText : ToraColor.stone)
                .accessibilityLabel(copied ? L10n.text("代码已复制") : L10n.text("复制代码"))
            }
            .padding(.horizontal, 14)
            .background(ToraColor.chrome.opacity(0.35))
            Divider()
            ScrollView(.horizontal) {
                Text(verbatim: code)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(ToraColor.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.disabled)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(ToraColor.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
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
                    Circle().fill(ToraColor.stone).frame(width: 5, height: 5)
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
