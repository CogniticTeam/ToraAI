import SwiftUI

struct SessionsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var searchIsFocused: Bool
    @State private var query = ""
    @State private var localOwner: String?
    @State private var isSearching = false
    @State private var openingID: UUID?
    @State private var isCreatingConversation = false
    @State private var pendingRename: ConversationSummary?
    @State private var renameTitle = ""
    @State private var pendingDelete: ConversationSummary?

    var onClose: () -> Void = {}
    var onNavigationBusyChange: (Bool) -> Void = { _ in }
    var isActive = true
    var headerLeadingInset: Double = 0

    var body: some View {
        let request = HistorySearchRequest(owner: model.owner, query: query)

        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 16)
                .padding(.leading, CGFloat(headerLeadingInset))
                .padding(.top, 22)
                .padding(.bottom, 4)
                .environment(\.layoutDirection, .leftToRight)

            historyList

            accountFooter
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(ToraColor.paper.ignoresSafeArea())
        .foregroundStyle(ToraColor.ink)
        .tint(ToraColor.accentText)
        .onAppear {
            onNavigationBusyChange(navigationDisabled)
            if let localOwner, localOwner != model.owner {
                resetLocalState(for: model.owner)
            } else {
                localOwner = model.owner
                query = model.historyQuery
            }
        }
        .onChange(of: model.owner) { _, owner in
            resetLocalState(for: owner)
        }
        .onChange(of: navigationDisabled) { _, busy in
            onNavigationBusyChange(busy)
        }
        .onChange(of: isActive) { _, active in
            if !active { searchIsFocused = false }
        }
        .task(id: request) {
            await searchHistory(request)
        }
        .onChange(of: renameTitle) { _, value in
            if value.count > 80 { renameTitle = String(value.prefix(80)) }
        }
        .accessibilityAction(.escape) {
            guard !navigationDisabled else { return }
            searchIsFocused = false
            onClose()
        }
        .alert(L10n.text("重命名对话"), isPresented: renamePresented, presenting: pendingRename) { summary in
            TextField(L10n.text("对话名称"), text: $renameTitle)
            Button(L10n.text("取消"), role: .cancel) { ToraHaptics.tap() }
            Button(L10n.text("保存")) {
                ToraHaptics.tap()
                guard !navigationDisabled, localOwner == model.owner else { return }
                let title = renameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let owner = model.owner
                Task {
                    guard owner == model.owner else { return }
                    await model.renameConversation(summary.id, title: title)
                }
            }
            .disabled(navigationDisabled || renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || renameTitle.count > 80)
        } message: { _ in
            Text(L10n.text("最多 80 个字符。"))
        }
        .confirmationDialog(L10n.text("删除这段对话？"), isPresented: deletePresented, titleVisibility: .visible, presenting: pendingDelete) { summary in
            Button(L10n.text("删除对话"), role: .destructive) {
                ToraHaptics.warning()
                guard !navigationDisabled, localOwner == model.owner else { return }
                let owner = model.owner
                Task {
                    guard owner == model.owner else { return }
                    await model.deleteConversation(summary.id)
                }
            }
            .disabled(navigationDisabled)
            Button(L10n.text("取消"), role: .cancel) { ToraHaptics.tap() }
        } message: { summary in
            Text(L10n.text("「\(summary.title)」将从此设备删除，无法撤销。\(model.conversation?.id == summary.id && model.isGenerating ? L10n.text("正在生成的回答也会停止。") : "")"))
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ToraColor.stone)
                .accessibilityHidden(true)

            TextField(L10n.text("搜索对话内容…"), text: $query, prompt: Text(L10n.text("搜索对话内容…")).foregroundStyle(ToraColor.stone))
                .writingToolsBehavior(.disabled)
                .foregroundStyle(ToraColor.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchIsFocused)
                .frame(minHeight: 44)
                .accessibilityLabel(L10n.text("搜索对话内容"))
                .accessibilityIdentifier("history-search-field")

            if model.appleCapabilities.semanticSearch && model.canUseAccount {
                Button {
                    ToraHaptics.selection()
                    model.semanticHistory.toggle()
                    Task { await model.searchHistory(query) }
                } label: {
                    Image(systemName: model.semanticHistory ? "sparkles.square.fill.on.square" : "sparkles")
                        .foregroundStyle(model.semanticHistory ? ToraColor.ink : ToraColor.stone)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.semanticHistory ? L10n.text("关闭智能检索") : L10n.text("开启智能检索"))
                .accessibilityHint(L10n.text("在本机按标题与摘要的含义查找对话"))
            }

            if !query.isEmpty {
                Button {
                    ToraHaptics.tap()
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ToraColor.stone)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("清除搜索"))
            }
        }
        .font(.body)
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 0)
        .frame(minHeight: 44)
        .glassEffect(.regular.interactive(), in: Capsule())
        .disabled(navigationDisabled)
        .environment(\.layoutDirection, model.language.isRTL ? .rightToLeft : .leftToRight)
    }

    @ViewBuilder
    private var historyList: some View {
        if model.summaries.isEmpty && !hasQuery && !model.isLoadingHistory && !isSearching {
            emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { scrollingHistoryList }
    }

    private var scrollingHistoryList: some View {
        List {
            if isSearching || (model.isLoadingHistory && model.summaries.isEmpty) {
                ProgressView(hasQuery ? L10n.text("正在搜索…") : L10n.text("正在读取记录…"))
                    .foregroundStyle(ToraColor.stone)
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .listRowSeparator(.hidden)
                    .listRowBackground(ToraColor.paper)
            } else if model.summaries.isEmpty {
                emptyState
                    .listRowInsets(EdgeInsets(top: 24, leading: 16, bottom: 24, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(ToraColor.paper)
            } else {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.rows) { summary in
                            historyRow(summary)
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(model.conversation?.id == summary.id ? ToraColor.card : ToraColor.paper)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 2)
                                )
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(L10n.text("删除"), role: .destructive) { beginDelete(summary) }
                                        .disabled(navigationDisabled)
                                    Button(L10n.text("重命名")) { beginRename(summary) }
                                        .tint(ToraColor.accent)
                                        .disabled(navigationDisabled)
                                }
                        }
                    } header: {
                        Text(group.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ToraColor.stone)
                            .textCase(nil)
                            .padding(.top, 16)
                            .padding(.bottom, 4)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    }
                    .listSectionSeparator(.hidden)
                }
                if model.hasMoreHistory {
                    Button {
                        guard !navigationDisabled, !isSearching else { return }
                        ToraHaptics.tap()
                        let owner = model.owner
                        Task {
                            guard owner == model.owner else { return }
                            await model.loadHistory(reset: false)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if model.isLoadingHistory { ProgressView() }
                            Text(model.isLoadingHistory ? L10n.text("正在读取…") : L10n.text("加载更多"))
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(model.isLoadingHistory || isSearching || navigationDisabled)
                    .listRowSeparator(.hidden)
                    .listRowBackground(ToraColor.paper)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 52)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .contentMargins(.top, 0, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            guard !navigationDisabled, !isSearching else { return }
            await model.loadHistory(reset: true)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .center, spacing: 12) {
            if hasQuery { Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(ToraColor.stone)
                .accessibilityHidden(true)
            }
            Text(hasQuery ? L10n.text("没有找到聊天记录") : L10n.text("暂无对话"))
                .accessibilityIdentifier(hasQuery ? "history-search-empty-title" : "empty-history-title")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ToraColor.ink)
                .accessibilityAddTraits(.isHeader)
            Text(hasQuery ? L10n.text("试试其他关键词，或清除搜索查看全部记录。") : L10n.text("你与Covey的对话将展示在这里"))
                .font(.footnote)
                .foregroundStyle(ToraColor.stone)
                .fixedSize(horizontal: false, vertical: true)
            if hasQuery {
                Button(L10n.text("清除搜索")) { ToraHaptics.tap(); query = "" }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(navigationDisabled)
            } else {
                Button(action: startNewConversation) {
                    HStack(spacing: 8) {
                        if isCreatingConversation { ProgressView().controlSize(.small) }
                        Text(isCreatingConversation ? L10n.text("正在新建…") : L10n.text("开启新对话"))
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.horizontal, 18)
                    .glassEffect(.regular.interactive(), in: Capsule())
                }
                .accessibilityIdentifier("empty-history-start")
                .disabled(navigationDisabled)
            }
        }
        .font(.subheadline)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func historyRow(_ summary: ConversationSummary) -> some View {
        Button {
            openConversation(summary)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(summary.title)
                        .font(.body)
                        .foregroundStyle(ToraColor.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    if hasQuery && !summary.preview.isEmpty {
                        Text(summary.preview)
                            .font(.footnote)
                            .foregroundStyle(ToraColor.stone)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if openingID == summary.id {
                    ProgressView()
                        .accessibilityHidden(true)
                } else if model.conversation?.id == summary.id {
                    Circle()
                        .fill(ToraColor.accentText)
                        .frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 12)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(navigationDisabled)
        .contextMenu {
            Button(L10n.text("重命名"), systemImage: "pencil") { beginRename(summary) }
                .disabled(navigationDisabled)
            Button(L10n.text("删除"), systemImage: "trash", role: .destructive) { beginDelete(summary) }
                .disabled(navigationDisabled)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.conversation?.id == summary.id ? .isSelected : [])
        .accessibilityHint(L10n.text("打开这段对话，也可长按管理"))
        .accessibilityAction(named: Text(L10n.text("重命名"))) { beginRename(summary) }
        .accessibilityAction(named: Text(L10n.text("删除"))) { beginDelete(summary) }
    }

    private var accountFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    guard !navigationDisabled else { return }
                    ToraHaptics.tap()
                    searchIsFocused = false
                    model.sheet = model.account == nil ? .login : .settings
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(ToraColor.stone)
                            .accessibilityHidden(true)
                        Text(model.account?.displayName ?? L10n.text("未登录"))
                            .font(.body.weight(.medium))
                            .foregroundStyle(ToraColor.ink)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(navigationDisabled)
                .accessibilityElement(children: .combine)
                .accessibilityHint(model.account == nil ? L10n.text("打开登录") : L10n.text("打开账号设置"))

                Menu {
                    Button(L10n.text("设置"), systemImage: "gearshape") {
                        guard !navigationDisabled else { return }
                        ToraHaptics.tap()
                        searchIsFocused = false
                        model.sheet = .settings
                    }
                    .disabled(navigationDisabled)
                    Button(L10n.text("新对话"), systemImage: "square.and.pencil", action: startNewConversation)
                        .disabled(navigationDisabled)

                } label: {
                    Group {
                        if isCreatingConversation {
                            ProgressView()
                        } else {
                            Image(systemName: "ellipsis")
                                .font(.title3.weight(.medium))
                        }
                    }
                    .foregroundStyle(ToraColor.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(navigationDisabled)
                .accessibilityLabel(L10n.text("更多选项"))
                .accessibilityHint(L10n.text("设置或开始新对话"))
            }

        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(ToraColor.paper)
    }

    private var hasQuery: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var navigationDisabled: Bool {
        openingID != nil || isCreatingConversation || model.isStopping || model.isSigningOut
    }

    private var renamePresented: Binding<Bool> {
        Binding { pendingRename != nil } set: { if !$0 { pendingRename = nil } }
    }

    private var deletePresented: Binding<Bool> {
        Binding { pendingDelete != nil } set: { if !$0 { pendingDelete = nil } }
    }

    private func beginRename(_ summary: ConversationSummary) {
        guard !navigationDisabled, localOwner == model.owner else { return }
        ToraHaptics.tap()
        searchIsFocused = false
        renameTitle = String(summary.title.prefix(80))
        pendingRename = summary
    }

    private func beginDelete(_ summary: ConversationSummary) {
        guard !navigationDisabled, localOwner == model.owner else { return }
        ToraHaptics.tap()
        searchIsFocused = false
        pendingDelete = summary
    }

    private func openConversation(_ summary: ConversationSummary) {
        guard !navigationDisabled, localOwner == model.owner else { return }
        ToraHaptics.tap()
        let owner = model.owner
        openingID = summary.id
        searchIsFocused = false
        Task {
            defer { openingID = nil }
            guard owner == model.owner else { return }
            await model.openConversation(summary.id)
        }
    }

    private func startNewConversation() {
        guard !navigationDisabled else { return }
        ToraHaptics.tap()
        let owner = model.owner
        isCreatingConversation = true
        searchIsFocused = false
        Task {
            defer { isCreatingConversation = false }
            guard owner == model.owner else { return }
            await model.newConversation()
        }
    }

    private func resetLocalState(for owner: String) {
        localOwner = owner
        query = ""
        isSearching = false
        searchIsFocused = false
        pendingRename = nil
        renameTitle = ""
        pendingDelete = nil
    }

    private func searchHistory(_ request: HistorySearchRequest) async {
        guard request.owner == model.owner, localOwner == request.owner else { return }
        isSearching = true
        defer {
            if !Task.isCancelled, request.owner == model.owner, request.query == query {
                isSearching = false
            }
        }
        do {
            try await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, request.owner == model.owner, request.query == query else { return }
            await model.searchHistory(request.query)
        } catch {
            // A newer query or owner replaces the cancelled search.
        }
    }

    private var groups: [HistoryGroup] {
        if model.semanticHistory && hasQuery {
            return [HistoryGroup(id: "semantic", title: L10n.text("智能检索结果"), rows: model.summaries)]
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        let monthAgo = calendar.date(byAdding: .day, value: -30, to: today) ?? today
        var result: [HistoryGroup] = []
        for summary in model.summaries.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let id: String
            let title: String
            if calendar.isDateInToday(summary.updatedAt) {
                id = "today"
                title = L10n.text("今天")
            } else if calendar.isDateInYesterday(summary.updatedAt) {
                id = "yesterday"
                title = L10n.text("昨天")
            } else if summary.updatedAt >= weekAgo {
                id = "week"
                title = L10n.text("过去 7 天")
            } else if summary.updatedAt >= monthAgo {
                id = "month"
                title = L10n.text("过去 30 天")
            } else {
                let components = calendar.dateComponents([.year, .month], from: summary.updatedAt)
                id = "archive-\(components.year ?? 0)-\(components.month ?? 0)"
                title = summary.updatedAt.formatted(.dateTime.year().month(.wide).locale(L10n.locale))
            }
            if let index = result.firstIndex(where: { $0.id == id }) {
                result[index].rows.append(summary)
            } else {
                result.append(HistoryGroup(id: id, title: title, rows: [summary]))
            }
        }
        return result
    }
}

private struct HistorySearchRequest: Hashable {
    let owner: String
    let query: String
}

private struct HistoryGroup: Identifiable {
    var id: String
    var title: String
    var rows: [ConversationSummary]
}
