import SwiftUI

/// "记忆与偏好": a short profile, reply preferences and saved facts that Covey adds to every new reply.
struct MemorySettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var memory = PersonalMemory()
    @State private var loadedOwner: String?
    @State private var newItem = ""
    @State private var confirmsClear = false
    @FocusState private var addFocused: Bool

    var body: some View {
        Form {
            Section {
                Toggle(L10n.text("回答时参考记忆"), isOn: $memory.enabled)
                    .accessibilityIdentifier("memory-enabled")
            } footer: {
                Text(L10n.text("开启后，Covey 会在每次回答时参考下面的内容。内容只保存在这台设备的当前账号下，会随对话发给你选择的模型。"))
            }

            Section {
                field($memory.about, prompt: L10n.text("例如：我是 iOS 开发者，常用 Swift，在上海工作。"), id: "memory-about")
            } header: {
                Text(L10n.text("关于你"))
            } footer: {
                counter(memory.about)
            }

            Section {
                field($memory.style, prompt: L10n.text("例如：先给结论，再分点说明；代码示例用 Swift。"), id: "memory-style")
            } header: {
                Text(L10n.text("回答偏好"))
            } footer: {
                counter(memory.style)
            }

            Section {
                ForEach(memory.items) { item in
                    Text(item.text).lineLimit(4)
                }
                .onDelete { memory.items.remove(atOffsets: $0) }
                HStack {
                    TextField(L10n.text("添加一条要记住的事"), text: $newItem, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($addFocused)
                        .submitLabel(.done)
                        .onSubmit(add)
                        .accessibilityIdentifier("memory-new-item")
                    Button(L10n.text("添加"), action: add)
                        .disabled(newItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || memory.items.count >= PersonalMemory.maximumItems)
                }
            } header: {
                Text(L10n.text("记住的事"))
            } footer: {
                Text(L10n.text("在对话中长按你发出的消息，选择“添加到记忆”也能保存。最多 \(PersonalMemory.maximumItems) 条。"))
            }

            if !memory.isEmpty {
                Section {
                    Button(L10n.text("清除全部记忆"), role: .destructive) { confirmsClear = true }
                }
            }
        }
        .navigationTitle(L10n.text("记忆与偏好"))
        .onAppear(perform: load)
        .onChange(of: model.owner) { _, _ in load() }
        .onChange(of: memory) { _, value in
            guard loadedOwner == model.owner else { return }
            model.personalMemory = value
        }
        .confirmationDialog(L10n.text("清除全部记忆？"), isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(L10n.text("清除全部记忆"), role: .destructive) {
                CoveyHaptics.tap()
                memory = PersonalMemory(enabled: memory.enabled)
            }
            Button(L10n.text("取消"), role: .cancel) {}
        } message: {
            Text(L10n.text("将清除“关于你”“回答偏好”和所有记住的事，无法撤销。"))
        }
    }

    private func load() {
        loadedOwner = nil
        memory = model.personalMemory
        loadedOwner = model.owner
    }

    private func add() {
        var next = memory
        switch next.remember(newItem) {
        case .saved: memory = next; newItem = ""; CoveyHaptics.tap()
        case .duplicate: model.banner = L10n.text("记忆中已有这条内容")
        case .full: model.banner = L10n.text("记忆已满，请先在设置中删除一些")
        case .empty: break
        }
    }

    private func field(_ text: Binding<String>, prompt: String, id: String) -> some View {
        TextField(prompt, text: Binding(get: { text.wrappedValue },
                                        set: { text.wrappedValue = String($0.prefix(PersonalMemory.fieldLimit)) }),
                  axis: .vertical)
            .lineLimit(3...8)
            .accessibilityIdentifier(id)
    }

    private func counter(_ text: String) -> some View {
        Text(verbatim: "\(text.count)/\(PersonalMemory.fieldLimit)")
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
