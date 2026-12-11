import SwiftUI

/// Where Covey shows up outside the app: reply progress in the Dynamic Island and conversations in system search.
struct SystemIntegrationSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(ReplyLiveActivityController.enabledKey) private var liveActivity = true
    @AppStorage(SystemSearch.enabledKey) private var systemSearch = true

    var body: some View {
        Form {
            Section {
                Toggle(L10n.text("在灵动岛显示回答进度"), isOn: $liveActivity)
                    .accessibilityIdentifier("settings-live-activity")
            } footer: {
                Text(L10n.text("离开 Covey 后，可以在灵动岛和锁定屏幕查看回答进度，并随时停止。"))
            }
            Section {
                Toggle(L10n.text("在系统搜索中显示对话"), isOn: $systemSearch)
                    .accessibilityIdentifier("settings-system-search")
                    .onChange(of: systemSearch) { _, enabled in
                        if enabled { model.publishHistoryToSystem() } else { SystemSearchIndexer.shared.clear() }
                    }
            } footer: {
                Text(L10n.text("在主屏幕下拉搜索时可以找到对话标题和开头内容。索引只保存在此设备上，关闭后立即删除。"))
            }
        }
        .navigationTitle(L10n.text("灵动岛与系统搜索"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
