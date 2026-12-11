import SwiftUI
import UIKit

struct AccountDevicesView: View {
    @EnvironmentObject private var model: AppModel
    @State private var devices: [AccountDevice] = []
    @State private var loading = false
    @State private var loaded = false
    @State private var loadRequest = UUID()
    @State private var disconnecting = false
    @State private var pendingLogout: LogoutTarget?

    private enum LogoutTarget {
        case device(AccountDevice)
        case all

        var title: String {
            switch self {
            case .device: L10n.text("退出此设备？")
            case .all: L10n.text("退出所有设备？")
            }
        }

        var button: String {
            switch self {
            case .device: L10n.text("退出登录")
            case .all: L10n.text("退出所有设备")
            }
        }
    }

    private var current: AccountDevice? { devices.first { $0.id == model.accountDeviceID } }
    private var otherDevices: [AccountDevice] { devices.filter { $0.id != model.accountDeviceID } }

    var body: some View {
        SettingsPage {
            SettingsGroup(L10n.text("此设备")) {
                deviceRow(name: current?.name ?? UIDevice.current.localizedModel, icon: "iphone", device: current)
                    .accessibilityIdentifier("device-current")
            }

            SettingsGroup(L10n.text("其他设备")) {
                if loading && !loaded {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 54)
                } else if otherDevices.isEmpty && loaded {
                    Text(L10n.text("没有其他登录设备"))
                        .foregroundStyle(CoveyColor.stone)
                        .padding(16)
                }
                ForEach(otherDevices) { device in
                    Button { pendingLogout = .device(device) } label: {
                        deviceRow(name: device.name, icon: icon(for: device.platform), device: device, showsAction: true)
                    }
                    .disabled(loading || disconnecting || !model.canUseAccount)
                    .accessibilityIdentifier("device-session-" + device.id)
                    if device.id != otherDevices.last?.id { SettingsDivider() }
                }

            }

            SettingsGroup {
                Button(role: .destructive) { pendingLogout = .all } label: {
                    SettingsRow(icon: "rectangle.portrait.and.arrow.right", title: L10n.text("退出所有设备"),
                                showsChevron: false, isDestructive: true, isLoading: disconnecting)
                }
                .disabled(disconnecting || loading || !model.canUseAccount)
                .accessibilityIdentifier("device-logout-all")
            }
        }
        .navigationTitle(L10n.text("设备管理"))
        .navigationBarTitleDisplayMode(.inline)
        .preference(key: CoveyPanelBusyKey.self, value: disconnecting)
        .task(id: model.identityGeneration) {
            devices = []
            loaded = false
            loading = false
            pendingLogout = nil
            await load(register: true)
        }
        .refreshable { await load() }
        .alert(pendingLogout?.title ?? "", isPresented: Binding(
            get: { pendingLogout != nil }, set: { if !$0 { pendingLogout = nil } }
        ), presenting: pendingLogout) { target in
            Button(target.button, role: .destructive) { Task { await disconnect(target) } }
            Button(L10n.text("取消"), role: .cancel) {}
        } message: { target in
            switch target {
            case .device(let device): Text(verbatim: device.name)
            case .all: Text(L10n.text("此设备也将退出登录。"))
            }
        }
    }

    private func deviceRow(name: String, icon: String, device: AccountDevice?, showsAction: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 42, height: 42)
                .background(CoveyColor.mist, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name.isEmpty ? L10n.text("设备") : name)
                    .font(.body.weight(.medium))
                if let device, device.updated_at.isFinite, device.updated_at > 0 {
                    let date = Date(timeIntervalSince1970: device.updated_at / 1000)
                    Text(date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().locale(L10n.locale)))
                        .font(.subheadline)
                        .foregroundStyle(CoveyColor.stone)
                }
            }
            Spacer(minLength: 4)
            if showsAction {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .foregroundStyle(CoveyColor.stone)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(showsAction ? L10n.text("退出登录") : "")
    }

    private func icon(for platform: String) -> String {
        switch platform.lowercased() {
        case "ios", "iphone", "android": "iphone"
        case "ipados", "ipad": "ipad"
        case "macos", "mac", "windows", "linux", "desktop": "desktopcomputer"
        case "web": "globe"
        default: "rectangle.on.rectangle"
        }
    }

    private func load(register: Bool = false) async {
        guard !loading, !disconnecting, model.canUseAccount else { return }
        let request = UUID(), identity = model.identityGeneration
        loadRequest = request
        loading = true
        defer { if request == loadRequest { loading = false } }
        do {
            let service = try model.accountDataService()
            if register {
                try await service.registerDevice(id: model.accountDeviceID, name: UIDevice.current.localizedModel, platform: "ios")
            }
            let result = try await service.devices()
            guard !Task.isCancelled, request == loadRequest, identity == model.identityGeneration else { return }
            devices = result.sorted { $0.updated_at > $1.updated_at }
            loaded = true
        } catch {
            if !Task.isCancelled, request == loadRequest, identity == model.identityGeneration {
                model.show(error) { Task { await load(register: !loaded) } }
            }
        }
    }

    private func disconnect(_ target: LogoutTarget) async {
        guard !disconnecting, !loading, model.canUseAccount else { return }
        disconnecting = true
        let identity = model.identityGeneration
        defer { disconnecting = false }
        do {
            switch target {
            case .device(let device):
                guard device.id != model.accountDeviceID else { return }
                try await model.accountDataService().logoutDevice(device.id)
                if identity == model.identityGeneration { devices.removeAll { $0.id == device.id } }
            case .all:
                try await model.logoutEveryDevice()
            }
        } catch {
            if identity == model.identityGeneration { model.show(error) }
        }
    }
}

struct AccountPollsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var polls: [AccountPoll] = []
    @State private var nextOffset: Int?
    @State private var loading = false
    @State private var loaded = false

    var body: some View {
        SettingsPage {
            SettingsGroup {
                if loaded && polls.isEmpty { Text(L10n.text("暂无投票")).foregroundStyle(.secondary).padding(16) }
                ForEach(polls) { poll in
                    NavigationLink { AccountPollDetail(pollID: poll.id, initialTitle: poll.title) } label: {
                        SettingsRow(icon: "checklist", title: poll.title)
                    }
                    if poll.id != polls.last?.id { SettingsDivider() }
                }
                if loading { ProgressView().padding(16) }
                else if let nextOffset {
                    Button { Task { await load(offset: nextOffset) } } label: {
                        SettingsRow(icon: "chevron.down", title: L10n.text("加载更多"), showsChevron: false)
                    }
                }
            }
        }
        .navigationTitle(L10n.text("投票"))
        .task(id: model.owner) { polls = []; loaded = false; nextOffset = nil; await load(offset: 0) }
        .refreshable { await load(offset: 0) }
    }

    private func load(offset: Int) async {
        guard !loading else { return }
        loading = true
        let owner = model.owner
        defer { loading = false }
        do {
            let result = try await model.accountDataService().polls(offset: offset)
            guard !Task.isCancelled, owner == model.owner else { return }
            if offset == 0 { polls = result.polls }
            else {
                let ids = Set(polls.map(\.id))
                polls.append(contentsOf: result.polls.filter { !ids.contains($0.id) })
            }
            nextOffset = result.nextOffset
            loaded = true
        } catch {
            if !Task.isCancelled, owner == model.owner { model.show(error) }
        }
    }
}

private struct AccountPollDetail: View {
    @EnvironmentObject private var model: AppModel
    let pollID: String
    let initialTitle: String
    @State private var detail: AccountDataService.PollDetail?
    @State private var results: AccountPollResults?
    @State private var choices = Set<String>()
    @State private var scores: [String: String] = [:]
    @State private var voteID = UUID()
    @State private var submitting = false
    @State private var submitted = false

    @State private var loadFailed = false

    private var validScores: [String: Int] {
        scores.compactMapValues { value in
            guard let score = Int(value), (0...100).contains(score) else { return nil }
            return score
        }
    }

    var body: some View {
        SettingsPage {
            if let detail {
                SettingsGroup {
                    Text(detail.poll.description).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    if detail.poll.state == "active" {
                        ForEach(detail.options) { option in
                            SettingsDivider()
                            optionRow(option, poll: detail.poll)
                        }
                        SettingsDivider()
                        Button { Task { await submit(detail) } } label: {
                            SettingsRow(icon: "checkmark.circle", title: L10n.text("提交投票"),
                                        showsChevron: false, isLoading: submitting)
                        }
                        .disabled(submitting || !canSubmit(detail))
                        if submitted { Text(L10n.text("投票已提交")).font(.footnote).padding(12) }
                    }
                }
                if let results {
                    SettingsGroup(L10n.text("投票结果")) {
                        if let participants = results.participants {
                            Text(L10n.text("\(participants) 人次参与")).monospacedDigit().padding(12)
                        }
                        ForEach(results.options) { option in
                            SettingsRow(icon: "chart.bar", title: option.label,
                                        value: option.averageScore?.formatted(.number.precision(.fractionLength(1))) ?? String(option.votes),
                                        showsChevron: false)
                        }
                    }
                }
            } else if !loadFailed { ProgressView().frame(maxWidth: .infinity).padding(20) }
        }
        .navigationTitle(detail?.poll.title ?? initialTitle)
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: choices) { _, _ in voteID = UUID(); submitted = false }
        .onChange(of: scores) { _, _ in voteID = UUID(); submitted = false }
    }

    @ViewBuilder
    private func optionRow(_ option: AccountPollOption, poll: AccountPoll) -> some View {
        let title = [option.label, option.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        if poll.type == "score" {
            ViewThatFits(in: .horizontal) {
                HStack { Text(title); Spacer(); scoreField(option) }
                VStack(alignment: .leading) { Text(title); scoreField(option) }
            }
            .padding(16)
            .disabled(submitting)
        } else {
            Button {
                if choices.contains(option.id) { choices.remove(option.id) }
                else if poll.type == "single" { choices = [option.id] }
                else if choices.count < poll.maxSelections { choices.insert(option.id) }
            } label: {
                SettingsRow(icon: choices.contains(option.id) ? "checkmark.circle.fill" : "circle", title: title, showsChevron: false)
            }
            .disabled(submitting)
            .accessibilityAddTraits(choices.contains(option.id) ? .isSelected : [])
        }
    }

    private func scoreField(_ option: AccountPollOption) -> some View {
        TextField("0–100", text: Binding(get: { scores[option.id] ?? "" }, set: { scores[option.id] = $0 }))
            .keyboardType(.numberPad)
            .textFieldStyle(.roundedBorder)
            .frame(width: 92)
            .accessibilityLabel(option.label)
    }

    private func canSubmit(_ detail: AccountDataService.PollDetail) -> Bool {
        if detail.poll.frequency == "once", (detail.poll.myVoteCount ?? 0) > 0 { return false }
        return detail.poll.type == "score" ? validScores.count == detail.options.count : !choices.isEmpty
    }

    private func load() async {
        let owner = model.owner
        loadFailed = false
        do {
            let service = try model.accountDataService()
            let result = try await service.poll(pollID)
            guard !Task.isCancelled, owner == model.owner else { return }
            detail = result
            let poll = result.poll
            let publicResults = poll.resultVisibility == "live" ||
                (poll.resultVisibility == "after_end" && ["archived", "ended"].contains(poll.state))
            if publicResults {
                let result = try await service.pollResults(pollID)
                if !Task.isCancelled, owner == model.owner { results = result }
            }
        } catch {
            if !Task.isCancelled, owner == model.owner {
                loadFailed = true
                model.show(error) { Task { await load() } }
            }
        }
    }

    private func submit(_ detail: AccountDataService.PollDetail) async {
        guard !submitting, canSubmit(detail) else { return }
        let owner = model.owner
        submitting = true
        defer { submitting = false }
        do {
            let ids = detail.poll.type == "score" ? detail.options.map(\.id) : detail.options.map(\.id).filter { choices.contains($0) }
            try await model.accountDataService().vote(id: pollID, submission: voteID, choices: ids,
                                                       scores: validScores, deviceID: model.accountDeviceID)
            guard !Task.isCancelled, owner == model.owner else { return }
            submitted = true
            voteID = UUID()
            await load()
        } catch {
            if !Task.isCancelled, owner == model.owner { model.show(error) }
        }
    }
}
