import SwiftUI

/// Settings → Data → Sync with Covey for desktop: turn on, pair devices, see usage, turn off.
struct HistorySyncView: View {
    @EnvironmentObject private var model: AppModel
    @State private var working = false
    @State private var confirmsDisable = false

    private var state: HistorySyncViewState { model.historySync }

    var body: some View {
        SettingsPage {
            SettingsGroup(footer: L10n.text("端到端加密：服务器只保存密文，读不到你的聊天内容。只同步文字，图片和附件不同步。")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("在 iPhone 上查看并继续 Mac 上的任务，iPhone 上的聊天也会出现在 Covey 桌面版中。"))
                        .font(.subheadline).foregroundStyle(CoveyColor.stone)
                        .fixedSize(horizontal: false, vertical: true)
                    if !state.enabled {
                        Button(action: enable) {
                            HStack { if working { ProgressView() }; Text(L10n.text("开启同步")).font(.body.weight(.semibold)) }
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.borderedProminent).tint(CoveyColor.accent)
                        .disabled(working || !model.canUseAccount)
                        .accessibilityIdentifier("history-sync-enable")
                    }
                }
                .padding(16)
            }

            if state.enabled && !state.joined {
                SettingsGroup(L10n.text("等待确认")) {
                    VStack(spacing: 10) {
                        Text(state.code)
                            .font(.system(size: 34, weight: .semibold, design: .monospaced)).tracking(6)
                            .accessibilityLabel(L10n.text("配对码 \(state.code)"))
                        Text(L10n.text("在已开启同步的 Covey 桌面版“设置 → 数据管理”中确认这台 iPhone，并核对两边的配对码一致。"))
                            .font(.footnote).foregroundStyle(CoveyColor.stone).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(20)
                }
            }

            if state.joined {
                let pending = state.devices.filter { !$0.trusted }
                if !pending.isEmpty {
                    SettingsGroup(L10n.text("请求加入的设备")) {
                        ForEach(pending) { device in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(device.name).font(.body.weight(.medium))
                                Text(L10n.text("确认它显示的配对码是 \(device.code ?? "")")).font(.footnote).foregroundStyle(CoveyColor.stone)
                                HStack {
                                    Button(L10n.text("拒绝"), role: .destructive) { act { await model.removeHistorySyncDevice(device.id) } }
                                    Spacer()
                                    Button(L10n.text("确认")) { act { await model.approveHistorySyncDevice(device.id) } }
                                        .buttonStyle(.borderedProminent).tint(CoveyColor.accent)
                                }
                                .disabled(working)
                            }
                            .padding(16)
                            if device.id != pending.last?.id { SettingsDivider() }
                        }
                    }
                }
                SettingsGroup(L10n.text("已同步的设备")) {
                    ForEach(state.devices.filter(\.trusted)) { device in
                        HStack(spacing: 12) {
                            Image(systemName: device.platform == "ios" ? "iphone" : "laptopcomputer").frame(width: 24)
                            Text(device.name)
                            Spacer()
                            if device.current { Text(L10n.text("此设备")).foregroundStyle(CoveyColor.stone) }
                        }
                        .padding(.horizontal, 16).frame(minHeight: 52)
                    }
                }
                SettingsGroup(footer: usage) {
                    Button { act { await model.synchronizeHistory() } } label: {
                        SettingsRow(icon: "arrow.clockwise", title: L10n.text("立即同步"), showsChevron: false, isLoading: working)
                    }
                    .disabled(working)
                }
            }

            if state.enabled {
                SettingsGroup {
                    Button(role: .destructive) { confirmsDisable = true } label: {
                        SettingsRow(icon: "xmark.circle", title: L10n.text("关闭同步"), showsChevron: false, isDestructive: true)
                    }
                    .disabled(working)
                }
            }
            if let error = state.error {
                Text(error).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20)
            }
        }
        .navigationTitle(L10n.text("同步"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.refreshHistorySyncStatus()
            // Keep the pairing state fresh while the page is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if model.historySync.enabled && !model.historySync.joined { await model.synchronizeHistory() }
                else { await model.refreshHistorySyncStatus() }
            }
        }
        .confirmationDialog(L10n.text("关闭聊天记录同步？"), isPresented: $confirmsDisable, titleVisibility: .visible) {
            Button(L10n.text("只关闭此设备")) { act { await model.disableHistorySync(erase: false) } }
            Button(L10n.text("关闭并删除云端记录"), role: .destructive) { act { await model.disableHistorySync(erase: true) } }
            Button(L10n.text("取消"), role: .cancel) {}
        } message: {
            Text(L10n.text("删除云端记录会让所有设备停止同步；各设备本地的聊天不会被删除。"))
        }
    }

    private var usage: String? {
        guard state.limit > 0 else { return nil }
        let used = ByteCountFormatter.string(fromByteCount: Int64(state.bytes), countStyle: .file)
        let limit = ByteCountFormatter.string(fromByteCount: Int64(state.limit), countStyle: .file)
        let synced = state.lastSync.map { L10n.text("上次同步：\($0.formatted(.relative(presentation: .named)))") } ?? L10n.text("尚未同步")
        return L10n.text("\(synced) · 已用 \(used) / \(limit)")
    }

    private func enable() { act { await model.enableHistorySync() } }

    private func act(_ action: @escaping @MainActor () async -> Void) {
        guard !working else { return }
        CoveyHaptics.tap()
        working = true
        Task { await action(); working = false }
    }
}
