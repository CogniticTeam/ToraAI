import SwiftUI

extension AppModel {
    /// Reloads the unread count shown on Settings. Errors keep the last known count.
    func refreshUnreadMessages() async {
        guard canUseAccount else { unreadMessages = 0; return }
        let identity = identityGeneration
        guard let page = try? await accountDataService().messages() else { return }
        guard identity == identityGeneration else { return }
        unreadMessages = page.unread
    }

    /// The server's translation target for the current interface language.
    var inboxTranslationLanguage: String {
        switch L10n.language {
        case .simplifiedChinese: "zh"
        case .traditionalHongKong, .traditionalTaiwan: "zh-Hant"
        default: "en"
        }
    }
}

/// Settings → Messages: notices from Covey to this account, newest first.
struct InboxView: View {
    @EnvironmentObject private var model: AppModel
    @State private var messages: [AccountMessage] = []
    @State private var nextOffset: Int?
    @State private var loading = false
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        Group {
            if !loaded && loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if failed && messages.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("无法加载消息"), systemImage: "exclamationmark.bubble")
                } actions: {
                    Button(L10n.text("重试")) { Task { await load(reset: true) } }
                }
            } else if messages.isEmpty && loaded {
                ContentUnavailableView(L10n.text("没有消息"), systemImage: "tray",
                                       description: Text(L10n.text("Covey 发给你的通知会显示在这里。")))
            } else {
                List {
                    ForEach(messages) { message in
                        NavigationLink {
                            InboxMessageView(message: message) { read in markRead(read) }
                        } label: {
                            InboxRow(message: message)
                        }
                        .accessibilityIdentifier("inbox-message-" + message.id)
                    }
                    if nextOffset != nil {
                        HStack { Spacer(); ProgressView(); Spacer() }
                            .listRowSeparator(.hidden)
                            .task { await load(reset: false) }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await load(reset: true) }
            }
        }
        .background(CoveyColor.paper)
        .navigationTitle(L10n.text("消息"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if messages.contains(where: \.isUnread) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.text("全部已读")) { markAllRead() }
                        .disabled(!model.canUseAccount)
                        .accessibilityIdentifier("inbox-mark-all-read")
                }
            }
        }
        .task(id: model.identityGeneration) { await load(reset: true) }
        // A message that arrives while the page is open shows up without pulling to refresh.
        .onChange(of: model.unreadMessages) { _, _ in Task { await load(reset: true) } }
    }

    private func load(reset: Bool) async {
        guard model.canUseAccount, !loading else { return }
        let offset = reset ? 0 : (nextOffset ?? 0)
        loading = true
        defer { loading = false; loaded = true }
        do {
            let page = try await model.accountDataService().messages(offset: offset)
            messages = reset ? page.messages : messages + page.messages.filter { item in !messages.contains { $0.id == item.id } }
            nextOffset = page.nextOffset
            failed = false
            if model.unreadMessages != page.unread { model.unreadMessages = page.unread }
        } catch {
            if !(error is CancellationError) { failed = true }
        }
    }

    private func markRead(_ message: AccountMessage) {
        guard message.isUnread, let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index].read_at = ISO8601DateFormatter().string(from: .now)
        model.unreadMessages = max(0, model.unreadMessages - 1)
        Task { try? await model.accountDataService().markMessagesRead([message.id]) }
    }

    private func markAllRead() {
        CoveyHaptics.tap()
        let ids = messages.filter(\.isUnread).map(\.id)
        guard !ids.isEmpty else { return }
        let now = ISO8601DateFormatter().string(from: .now)
        for index in messages.indices where messages[index].isUnread { messages[index].read_at = now }
        model.unreadMessages = max(0, model.unreadMessages - ids.count)
        Task {
            for chunk in stride(from: 0, to: ids.count, by: 50) {
                try? await model.accountDataService().markMessagesRead(Array(ids[chunk..<min(chunk + 50, ids.count)]))
            }
            await model.refreshUnreadMessages()
        }
    }
}

private struct InboxRow: View {
    let message: AccountMessage

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(message.isUnread ? CoveyColor.accent : .clear)
                .frame(width: 8, height: 8)
                .padding(.top, 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.title)
                        .font(.body.weight(message.isUnread ? .semibold : .regular))
                        .foregroundStyle(CoveyColor.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let date = message.date {
                        Text(date, format: .relative(presentation: .named))
                            .font(.footnote)
                            .foregroundStyle(CoveyColor.stone)
                    }
                }
                Text(message.body.replacingOccurrences(of: "\n", with: " "))
                    .font(.subheadline)
                    .foregroundStyle(CoveyColor.stone)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityValue(message.isUnread ? L10n.text("未读") : "")
    }
}

/// One message, marked read when it opens, with an on-demand translation into the interface language.
struct InboxMessageView: View {
    @EnvironmentObject private var model: AppModel
    let message: AccountMessage
    let onRead: (AccountMessage) -> Void
    @State private var translation: (title: String, body: String)?
    @State private var showsTranslation = false
    @State private var translating = false
    @State private var translationUnneeded = false

    private var needsTranslation: Bool {
        guard let source = message.source_language else { return true }
        let target = model.inboxTranslationLanguage
        return !(source == target || (target == "zh-Hant" && source == "zh-Hant") || source.hasPrefix(target + "-"))
    }
    private var shownTitle: String { showsTranslation ? translation?.title ?? message.title : message.title }
    private var shownBody: String { showsTranslation ? translation?.body ?? message.body : message.body }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(shownTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(CoveyColor.ink)
                    .textSelection(.enabled)
                if let date = message.date {
                    Text(date, format: .dateTime.year().month().day().hour().minute())
                        .font(.footnote)
                        .foregroundStyle(CoveyColor.stone)
                }
                Text((try? AttributedString(markdown: shownBody, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(shownBody))
                    .font(.body)
                    .foregroundStyle(CoveyColor.ink)
                    .textSelection(.enabled)
                    .tint(CoveyColor.accent)
                if needsTranslation && !translationUnneeded {
                    Button(action: toggleTranslation) {
                        HStack(spacing: 6) {
                            if translating { ProgressView().controlSize(.small) } else { Image(systemName: "translate") }
                            Text(translating ? L10n.text("正在翻译…") : showsTranslation ? L10n.text("显示原文") : L10n.text("翻译"))
                        }
                        .font(.subheadline)
                        .foregroundStyle(CoveyColor.stone)
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(translating || !model.canUseAccount)
                    .accessibilityIdentifier("inbox-translate")
                }
            }
            .frame(maxWidth: CoveyLayout.contentWidth, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(CoveyColor.paper)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { onRead(message) }
    }

    private func toggleTranslation() {
        CoveyHaptics.tap()
        if translation != nil { showsTranslation.toggle(); return }
        translating = true
        Task {
            defer { translating = false }
            do {
                let result = try await model.accountDataService().translateMessage(message.id, to: model.inboxTranslationLanguage)
                if result.translated, let title = result.title, let body = result.body {
                    translation = (title, body); showsTranslation = true
                } else {
                    translationUnneeded = true
                }
            } catch {
                if !(error is CancellationError) { model.show(error) }
            }
        }
    }
}
