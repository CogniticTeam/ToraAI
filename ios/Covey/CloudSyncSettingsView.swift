import SwiftUI

struct CloudSyncSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var replacing: SyncedDraft?
    var body: some View {
        Form {
            Section {
                if model.conversationSync != nil {
                    Toggle(L10n.text("iCloud 私有同步"), isOn: $model.cloudSyncEnabled)
                        .disabled(!model.canUseAccount)
                        .onChange(of: model.cloudSyncEnabled) { _, enabled in
                            if enabled { Task { await model.synchronizeCloud() } }
                        }
                    Button { Task { await model.synchronizeCloud() } } label: {
                        HStack {
                            Text(L10n.text("立即同步"))
                            if model.cloudSyncing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!model.cloudSyncEnabled || model.cloudSyncing || model.isGenerating)
                }
            } footer: {
                if model.conversationSync != nil {
                    Text(L10n.text("会话和草稿仅同步到你的 iCloud 私有库，附件按需下载。"))
                }
            }
            if !model.remoteDrafts.isEmpty {
                Section(L10n.text("其他设备的草稿")) {
                    ForEach(model.remoteDrafts) { draft in
                        Button {
                            if model.draft.isEmpty && model.draftAttachments.isEmpty { Task { await model.useSyncedDraft(draft) } }
                            else { replacing = draft }
                        } label: {
                            VStack(alignment:.leading,spacing:6) {
                                Text(draft.text.isEmpty ? L10n.text("附件草稿") : String(draft.text.prefix(120))).lineLimit(3)
                                Text(draft.updatedAt,style:.relative).font(.caption).foregroundStyle(.secondary)
                            }.frame(minHeight:52)
                        }
                    }
                }
            }
        }
        .navigationTitle(L10n.text("同步与草稿"))
        .task { if model.conversationSync == nil { model.showError() } }
        .onChange(of: model.cloudSyncError, initial: true) { _, error in
            if error != nil { model.showError() }
        }
        .confirmationDialog(L10n.text("替换当前未发送的草稿？"),isPresented:Binding(get:{replacing != nil},set:{if !$0 { replacing = nil }})) {
            Button(L10n.text("继续此草稿")) { if let replacing { Task { await model.useSyncedDraft(replacing) } }; replacing = nil }
            Button(L10n.text("取消"),role:.cancel) { replacing = nil }
        }
    }
}
