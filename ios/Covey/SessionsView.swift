import ImageIO
import SwiftUI

struct SessionsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.appWindowLayout) private var layout
    @State private var openingID: UUID?
    @State private var creating = false
    @State private var pendingRename: ConversationSummary?
    @State private var renameTitle = ""
    @State private var pendingDelete: ConversationSummary?
    @State private var localSearch: SidebarSearchOrigin?
    @State private var showsDesktopQR = false

    var onClose: () -> Void = {}
    var onSearch: ((SidebarSearchOrigin) -> Void)?
    var onChatNavigation: () -> Void = {}
    var onOpenPanel: ((AppSheet) -> Void)?
    var onNavigationBusyChange: (Bool) -> Void = { _ in }
    var isActive = true
    var footerBottomInset = CoveyLayout.composerBottomInset
    var contentClearance = AppHeaderClearance()
    var headerClearance = AppHeaderClearance()

    private static let recentConversationLimit = 5

    private var busy: Bool { openingID != nil || creating || model.isStopping || model.isSigningOut }
    private var background: Color { Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .init(white: 0.085, alpha: 1) : .init(white: 0.977, alpha: 1) }) }

    var body: some View {
        VStack(spacing: 0) {
            header
            list
            footer
        }
        .padding(.leading, CGFloat(contentClearance.leading))
        .padding(.trailing, CGFloat(contentClearance.trailing))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.primary).tint(.primary)
        .background(background.ignoresSafeArea())
        .onAppear { onNavigationBusyChange(busy) }
        .onChange(of: busy) { _, value in onNavigationBusyChange(value) }
        .onDisappear { onNavigationBusyChange(false) }
        .onChange(of: model.owner) { _, _ in pendingRename = nil; pendingDelete = nil; openingID = nil; creating = false }
        .accessibilityAction(.escape) { if !busy { onClose() } }
        .sheet(isPresented: $showsDesktopQR) {
            DesktopQRScannerView().environmentObject(model)
        }
        .fullScreenCover(item: $localSearch, onDismiss: model.finishSidebarSearchNavigation) { origin in
            SidebarSearchView(origin: origin, close: { localSearch = nil },
                              openedConversation: { localSearch = nil; onClose() })
                .workspaceSidebar()
                .environmentObject(model)
        }
        .alert(L10n.text("重命名对话"), isPresented: Binding(get: { pendingRename != nil }, set: { if !$0 { pendingRename = nil } }), presenting: pendingRename) { item in
            TextField(L10n.text("对话名称"), text: $renameTitle)
                .onChange(of: renameTitle) { _, text in if text.count > 80 { renameTitle = String(text.prefix(80)) } }
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("保存")) {
                let owner = model.owner, title = String(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                Task { if owner == model.owner { await model.renameConversation(item.id, title: title) } }
            }
            .disabled(renameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
        }
        .confirmationDialog(L10n.text("删除这段对话？"), isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { item in
            Button(L10n.text("删除"), role: .destructive) {
                let owner = model.owner
                Task { if owner == model.owner { await model.deleteConversation(item.id) } }
            }
            Button(L10n.text("取消"), role: .cancel) {}
        } message: { item in
            Text(L10n.text("「\(item.title)」将从此设备删除，无法撤销。\(model.generatingConversationID == item.id ? L10n.text("正在生成的回答也会停止。") : "")"))
        }
    }

    private var header: some View {
        HStack {
            Text("Covey")
                .font(.system(size: 22, weight: .semibold))
                .padding(.leading, 6)
                .offset(y: 4)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("sidebar-wordmark")
            Spacer()
            if isActive {
                SidebarHeaderButton(usesOverlay: false, title: L10n.text("收起历史侧栏"),
                                    identifier: layout.usesDockedSidebar ? "chat-history-toggle" : "sidebar-close",
                                    action: onClose)
                    .disabled(busy)
            }
        }
        .frame(height: CoveyLayout.headerControlSize)
        .padding(.leading, 32 + CGFloat(max(0, headerClearance.leading - contentClearance.leading)))
        .padding(.trailing, 24 + CGFloat(max(0, headerClearance.trailing - contentClearance.trailing)))
        .padding(.top, CoveyLayout.headerTopInset).padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Button {
                CoveyHaptics.tap()
                if model.canUseAccount { showsDesktopQR = true }
                else { model.sheet = .login }
            } label: {
                Image(systemName: "qrcode.viewfinder").font(.system(size: 19.5, weight: .medium))
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("扫码登录")).accessibilityIdentifier("sidebar-desktop-qr")
            Button { presentSearch(.search) } label: {
                Image(systemName: "magnifyingglass").font(.system(size: 19.5, weight: .medium))
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("搜索")).accessibilityIdentifier("sidebar-search")
            Button {
                CoveyHaptics.tap()
                openPanel(.settings)
            } label: {
                AccountAvatar(profile: model.account).frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.text("打开设置"))
            .accessibilityValue(model.account?.displayName ?? "")
            .accessibilityIdentifier("sidebar-account")
            .keyboardShortcut(",", modifiers: .command)
        }
        .buttonStyle(.plain)
        .background {
            Color.clear
                .glassEffect(.regular, in: Capsule())
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 24)
        .padding(.top, 8).padding(.bottom, footerBottomInset)
        .disabled(busy || !isActive)
    }

    private var list: some View {
        let pinnedIDs = Set(model.pinnedConversations.map(\.id))
        let recentConversations = model.summaries.filter { !pinnedIDs.contains($0.id) }
        let showsViewAll = recentConversations.count > Self.recentConversationLimit || model.hasMoreHistory
        return List {
            shortcut("square.and.pencil", L10n.text("新对话"), id: "sidebar-new-chat", action: newChat)
            shortcut("doc.on.doc", L10n.text("资料空间"), id: "sidebar-library") { presentSearch(.library) }
            shortcut("circle.grid.2x2", L10n.text("智能体"), id: "sidebar-agents") { openPanel(.agents) }
            if !model.pinnedConversations.isEmpty {
                Text(L10n.text("置顶")).font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .padding(.leading, 32).padding(.top, 16).sidebarListRow()
                ForEach(model.pinnedConversations) { row in conversationRow(row, pinned: true) }
            }
            if !recentConversations.isEmpty || showsViewAll {
                Rectangle()
                    .fill(CoveyColor.line)
                    .frame(maxWidth: .infinity)
                    .frame(height: 1)
                    .padding(.horizontal, 32)
                    .padding(.vertical, model.pinnedConversations.isEmpty ? 16 : 24)
                    .accessibilityHidden(true)
                    .sidebarListRow()
                ForEach(recentConversations.prefix(Self.recentConversationLimit)) { row in
                    conversationRow(row, pinned: false)
                }
            }
            if showsViewAll {
                Button {
                    presentSearch(.recent)
                } label: {
                    Text(L10n.text("查看全部…"))
                        .font(.body)
                        .foregroundStyle(CoveyColor.stone)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .padding(.horizontal, 32)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("sidebar-view-all")
                .disabled(busy || !isActive)
                .sidebarListRow()
            } else if model.isLoadingHistory && model.summaries.isEmpty && !busy {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44).sidebarListRow()
            }
        }
        .listStyle(.plain)
        .buttonStyle(.plain)
        .listRowSpacing(0)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .contentMargins(.top, 0, for: .scrollContent)
        .contentMargins(.bottom, 8, for: .scrollContent)
        .refreshable { if !busy { await model.loadHistory(reset: true) } }
        .accessibilityIdentifier("sidebar-list")
    }

    private func shortcut(_ icon: String, _ title: String, id: String,
                          action: @escaping () -> Void) -> some View {
        Button {
            guard isActive, !busy else { return }
            CoveyHaptics.tap(); action()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 19, weight: .medium)).frame(width: 21)
                    .accessibilityHidden(true)
                Text(title).font(.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, 33).padding(.trailing, 16).padding(.vertical, 6)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .disabled(busy || !isActive)
        .accessibilityIdentifier(id)
        .sidebarListRow()
    }

    private func conversationRow(_ row: ConversationSummary, pinned: Bool) -> some View {
        let selected = model.conversation?.id == row.id
        return Button { open(row) } label: {
            Text(row.title)
                .font(.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 22).padding(.trailing, 16)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(selected ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 14))
                .contentShape(RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 10).padding(.vertical, 2)
        }
        .disabled(busy)
        .accessibilityLabel(row.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { rowActions(row, pinned: pinned) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { rowActions(row, pinned: pinned) }
        .sidebarListRow()
    }

    @ViewBuilder
    private func rowActions(_ row: ConversationSummary, pinned: Bool) -> some View {
        Button(pinned ? L10n.text("取消置顶") : L10n.text("置顶"), systemImage: pinned ? "pin.slash" : "pin") {
            let owner = model.owner
            Task { if model.owner == owner { await model.setSidebarPin(!pinned, id: row.id) } }
        }
        Button(L10n.text("重命名"), systemImage: "pencil") { renameTitle = row.title; pendingRename = row }
        Button(L10n.text("删除"), systemImage: "trash", role: .destructive) { pendingDelete = row }
    }

    private func openPanel(_ destination: AppSheet) {
        if let onOpenPanel { onOpenPanel(destination) }
        else { model.sheet = destination }
    }

    private func presentSearch(_ origin: SidebarSearchOrigin) {
        guard isActive, !busy, model.canUseAccount else { return }
        if let onSearch { onSearch(origin) } else { localSearch = origin }
    }

    private func open(_ row: ConversationSummary) {
        guard isActive, !busy else { return }
        onChatNavigation()
        let owner = model.owner
        openingID = row.id
        Task {
            defer { openingID = nil }
            if owner == model.owner { await model.openConversation(row.id) }
        }
    }

    private func newChat() {
        guard isActive, !busy else { return }
        onChatNavigation()
        let owner = model.owner
        creating = true
        Task {
            defer { creating = false }
            if owner == model.owner { await model.newConversation() }
        }
    }
}

private extension View {
    func sidebarListRow() -> some View {
        listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

struct AccountAvatar: View {
    let profile: AccountProfile?
    var size: CGFloat = 32
    @State private var picture: UIImage?

    var body: some View {
        ZStack {
            Circle().fill(Color(red: 0.93, green: 0.87, blue: 0.94))
            if let picture {
                Image(uiImage: picture).resizable().scaledToFill()
            } else {
                Text(profile?.displayName.prefix(1).uppercased() ?? "T")
                    .font(.system(size: size * (15 / 32), weight: .semibold))
                    .foregroundStyle(Color(red: 0.36, green: 0.23, blue: 0.42))
            }
        }
        .frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
        .task(id: profile?.avatar) {
            picture = nil
            guard let value = profile?.avatar, value.utf8.count <= 300_000,
                  let comma = value.firstIndex(of: ","),
                  ["data:image/png;base64", "data:image/jpeg;base64", "data:image/webp;base64"].contains(String(value[..<comma])),
                  let data = Data(base64Encoded: String(value[value.index(after: comma)...])),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary) else { return }
            picture = UIImage(cgImage: thumb)
        }
    }
}
