import SwiftUI

struct GuestChatView: View {
    @EnvironmentObject private var model: AppModel
    let onLogin: () -> Void
    @State private var settings: GuestSettingsPage?
    @State private var confirmClear = false
    @State private var messages: [GuestMessage] = []
    @State private var input = ""
    @State private var request: Task<Void, Never>?
    @State private var currentReply: UUID?
    @State private var showDataConsent = false
    @State private var dataConsent = false
    @FocusState private var composing: Bool
    private let headerControlSize: CGFloat = 48
    private let headerTrailingPadding: CGFloat = 12

    private var canSend: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && currentReply == nil }

    var body: some View {
        ZStack {
            CoveyColor.chatCanvas.ignoresSafeArea()
            if let settings {
                settingsPage(settings)
                    .transition(.opacity)
            } else {
                LinearGradient(colors: [CoveyColor.chatCanvas.opacity(0), Color.primary.opacity(0.034)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 112)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
                VStack(spacing: 0) {
                    header
                    transcript
                    composer
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            settingsToggle
                .padding(.trailing, headerTrailingPadding)
                .padding(.top, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("guest-chat")
        .onDisappear { request?.cancel() }
        .alert(L10n.text("使用 DeepSeek 聊天"), isPresented: $showDataConsent) {
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("同意并发送")) { dataConsent = true; send() }
        } message: {
            Text(L10n.text("你的文字会发送给 DeepSeek 生成回复。Covey 不会保存游客聊天记录。"))
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private enum GuestSettingsPage { case account, ads, data }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: onLogin) {
                Text(L10n.text("登录")).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .frame(minWidth: 88, minHeight: 48)
                    .background(.primary, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("guest-login")
            Spacer()
            Button { clearConversation(); composing = false } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 24, weight: .medium))
                    .frame(width: headerControlSize, height: headerControlSize)
                    .contentShape(Circle())
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("新对话"))
        }
        .foregroundStyle(.primary)
        .padding(.leading, 20)
        .padding(.trailing, headerTrailingPadding + headerControlSize + 10)
        .padding(.top, 8)
    }

    private var settingsToggle: some View {
        Button {
            composing = false
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                settings = settings == nil ? .account : nil
            }
        } label: {
            Image(systemName: settings == nil ? "ellipsis" : "xmark")
                .font(.system(size: settings == nil ? 21 : 24, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: headerControlSize, height: headerControlSize)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(settings == nil ? L10n.text("设置") : L10n.text("关闭"))
        .accessibilityIdentifier("guest-settings-toggle")
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 31) {
                ForEach(messages) { row in
                    if row.role == .user {
                        Text(row.content)
                            .textSelection(.enabled)
                            .font(.body)
                            .foregroundStyle(CoveyColor.guestText)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .frame(minHeight: 46)
                            .background(CoveyColor.guestBubble, in: RoundedRectangle(cornerRadius: 24))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    } else if row.content.isEmpty {
                        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(row.content).font(.body).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if currentReply != row.id { replyActions(row.content) }
                        }
                    }
                }
            }
            .frame(maxWidth: CoveyLayout.composerWidth)
            .padding(.horizontal, 18).padding(.top, 22).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func replyActions(_ text: String) -> some View {
        HStack(spacing: 0) {
            Button { UIPasteboard.general.string = text; CoveyHaptics.tap() } label: { actionIcon("square.on.square") }
                .accessibilityLabel(L10n.text("复制回答"))
            Button(action: onLogin) { actionIcon("speaker.wave.2") }.accessibilityLabel(L10n.text("朗读回答"))
            ShareLink(item: text) { actionIcon("square.and.arrow.up") }.accessibilityLabel(L10n.text("分享"))
            Menu {
                Button(L10n.text("新对话"), systemImage: "square.and.pencil") { clearConversation() }
            } label: { actionIcon("ellipsis") }
            .accessibilityLabel(L10n.text("更多选项"))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .offset(x: -5)
    }

    private func actionIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .medium))
            .frame(width: 30, height: 36)
            .contentShape(Rectangle())
    }

    private var composer: some View {
        HStack(spacing: 4) {
            Button(action: onLogin) {
                Image(systemName: "plus").font(.system(size: 21, weight: .medium))
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("添加附件"))
            TextField("", text: $input, prompt: Text(L10n.text("询问 Covey")).foregroundStyle(CoveyColor.inputHint), axis: .vertical)
                .focused($composing).font(.body).lineLimit(1...5)
                .frame(minHeight: 44).accessibilityIdentifier("guest-message")
                .onChange(of: input) { _, value in if value.count > 4000 { input = String(value.prefix(4000)) } }
            Button(action: onLogin) {
                MicrophoneIcon().stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                    .frame(width: 24, height: 24).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("语音转文字"))
            Button {
                if dataConsent { send() } else { showDataConsent = true }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .frame(width: 32, height: 32)
                    .background(canSend ? Color.primary : Color(white: 0.56), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(!canSend)
            .accessibilityLabel(L10n.text("发送消息"))
            .accessibilityIdentifier("guest-send")
        }
        .foregroundStyle(.primary)
        .buttonStyle(ComposerButtonStyle())
        .padding(2)
        .modifier(ComposerSurface())
        .frame(maxWidth: CoveyLayout.composerWidth)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, composing ? 8 : 10)
    }

    private func settingsPage(_ page: GuestSettingsPage) -> some View {
        ZStack(alignment: .topTrailing) {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if page != .account {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { settings = .account }
                        } label: { Label(L10n.text("账户"), systemImage: "chevron.backward") }
                        .buttonStyle(.plain).frame(minHeight: 44)
                    }
                    Text(page == .account ? L10n.text("账户") : page == .ads ? L10n.text("广告设置") : L10n.text("数据管理"))
                        .font(.system(size: 17, weight: .semibold))
                        .padding(.leading, 20).padding(.bottom, 10)
                    if page == .account {
                        VStack(spacing: 0) {
                            settingsRow("megaphone", L10n.text("广告设置")) { settings = .ads }
                            Divider().padding(.leading, 56)
                            settingsRow("shield", L10n.text("数据管理")) { settings = .data }
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 27))
                        settingsRow("globe", L10n.text("应用语言"), value: languageName) {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .padding(.top, 34)
                    } else if page == .ads {
                        Text(L10n.text("游客模式无广告。")).padding(20)
                    } else {
                        Text(L10n.text("游客聊天记录只保留在本次会话中。")).padding(20)
                        Button(L10n.text("清除当前对话")) { confirmClear = true }.padding(.horizontal, 20)
                            .disabled(messages.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 20).padding(.trailing, 12)
                .padding(.top, 56)
            }
        }
        .confirmationDialog(L10n.text("清除当前对话"), isPresented: $confirmClear) {
            Button(L10n.text("清除当前对话"), role: .destructive) { clearConversation() }
            Button(L10n.text("取消"), role: .cancel) {}
        }
    }

    private func settingsRow(_ icon: String, _ title: String, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.system(size: 19, weight: .medium)).frame(width: 21)
                    .overlay {
                        if icon == "shield" { Image(systemName: "person.fill").font(.system(size: 9)) }
                    }
                Text(title).font(.body)
                Spacer()
                if let value { Text(value).foregroundStyle(.secondary) }
                Image(systemName: "chevron.forward").font(.system(size: 13, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 21).frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var languageName: String {
        guard let code = L10n.locale.language.languageCode?.identifier else { return model.language.resolved().nativeName }
        return L10n.locale.localizedString(forLanguageCode: code) ?? model.language.resolved().nativeName
    }

    private func send() {
        guard canSend, let endpoint = try? model.authenticationService() else { return }
        let service = GuestChatService(baseURL: endpoint.baseURL, client: endpoint.client)
        let user = GuestMessage(role: .user, content: input.trimmingCharacters(in: .whitespacesAndNewlines))
        let reply = GuestMessage(role: .assistant, content: "")
        composing = false
        messages.append(user)
        var context = Array(messages.filter { !$0.content.isEmpty }.suffix(35))
        while context.count > 1, (try? JSONEncoder().encode(context).count) ?? 32768 > 30_000 {
            context.removeFirst()
        }
        messages.append(reply)
        input = ""
        currentReply = reply.id
        request = Task { @MainActor in
            defer {
                if currentReply == reply.id { currentReply = nil; request = nil }
            }
            do {
                try await service.reply(to: context) { text in
                    guard currentReply == reply.id, let index = messages.indices.last, messages[index].id == reply.id else { return }
                    messages[index].content += text
                }
            } catch {
                guard !Task.isCancelled, currentReply == reply.id else { return }
                messages.removeAll { $0.id == reply.id && $0.content.isEmpty }
                model.show(error)
            }
        }
    }

    private func clearConversation() {
        request?.cancel()
        request = nil
        currentReply = nil
        messages.removeAll()
        input = ""
    }
}
