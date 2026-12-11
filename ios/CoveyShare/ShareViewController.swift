import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// "Share → Covey": collects text, links, images and documents, lets the person add what they want
/// Covey to do, then hands everything to the app as a draft. Nothing is sent to any model from here.
final class ShareViewController: UIViewController {
    private let state = ShareState()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareComposerView(state: state,
            cancel: { [weak self] in self?.cancel() },
            send: { [weak self] in self?.send() },
            done: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        Task { await state.load(extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
    }

    private func cancel() {
        state.discard()
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    private func send() {
        guard let id = state.commit() else { return }
        Task { @MainActor in
            if await Self.postContinueNotification(for: id) {
                extensionContext?.completeRequest(returningItems: nil)
            } else {
                state.phase = .handedOff
            }
        }
    }

    /// Share extensions have no public API to open their app, so Covey collects the share the next
    /// time it becomes active. When the person allows Covey's banners, a local notification lets them
    /// get there in one tap; otherwise the sheet tells them to open Covey.
    private static func postContinueNotification(for id: UUID) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized, settings.alertSetting == .enabled else { return false }
        let content = UNMutableNotificationContent()
        content.title = ShareText.notificationTitle
        content.body = ShareText.notificationBody
        content.threadIdentifier = "tora-share"
        content.targetContentIdentifier = SharedInbox.link(for: id).absoluteString
        let request = UNNotificationRequest(identifier: SharedInbox.notificationIdentifier(for: id), content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}

@MainActor
final class ShareState: ObservableObject {
    enum Phase: Equatable { case loading, ready, empty, failed(String), handedOff }
    struct Entry: Identifiable, Equatable {
        enum Kind { case text, link, image, document }
        let id = UUID()
        let kind: Kind
        let title: String
    }

    @Published var phase: Phase = .loading
    @Published var prompt = ""
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var skipped = 0

    private let itemID = UUID()
    private var texts: [String] = []
    private var urls: [String] = []
    private var files: [SharedInboxItem.File] = []
    private let root = SharedInbox.defaultRoot

    private var folder: URL? { root.map { SharedInbox.folder(for: itemID, root: $0) } }

    func load(_ items: [NSExtensionItem]) async {
        guard let folder else { phase = .failed(ShareText.unavailable); return }
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        catch { phase = .failed(ShareText.unavailable); return }
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            await take(provider, folder: folder)
        }
        phase = entries.isEmpty ? .empty : .ready
    }

    private func take(_ provider: NSItemProvider, folder: URL) async {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !url.isFileURL {
            guard !urls.contains(url.absoluteString) else { return }
            urls.append(url.absoluteString)
            entries.append(Entry(kind: .link, title: url.host() ?? url.absoluteString))
            return
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            await copyFile(provider, type: .image, kind: .image, folder: folder); return
        }
        let documents: [UTType] = [.pdf, .commaSeparatedText, .json, UTType("net.daringfireball.markdown")].compactMap { $0 }
        if let type = documents.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
            await copyFile(provider, type: type, kind: .document, folder: folder); return
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            // Selected text arrives as a string; a .txt file from Files arrives as a file URL.
            let item = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)
            if let text = item as? String {
                let value = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedInbox.maximumTextCharacters))
                guard !value.isEmpty else { return }
                texts.append(value)
                entries.append(Entry(kind: .text, title: String(value.prefix(80))))
            } else {
                await copyFile(provider, type: .plainText, kind: .document, folder: folder)
            }
            return
        }
        skipped += 1
    }

    private func copyFile(_ provider: NSItemProvider, type: UTType, kind: Entry.Kind, folder: URL) async {
        guard files.count < SharedInbox.maximumFiles else { skipped += 1; return }
        let stored = UUID().uuidString
        let result: (name: String, ok: Bool) = await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else { continuation.resume(returning: ("", false)); return }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size > 0, size <= SharedInbox.maximumFileBytes else { continuation.resume(returning: ("", false)); return }
                let ext = url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "dat") : url.pathExtension
                let target = folder.appendingPathComponent(stored + "." + ext)
                do {
                    try FileManager.default.copyItem(at: url, to: target)
                    continuation.resume(returning: (url.lastPathComponent, true))
                } catch { continuation.resume(returning: ("", false)) }
            }
        }
        guard result.ok, let ext = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?
            .first(where: { $0.hasPrefix(stored + ".") }) else { skipped += 1; return }
        let display = String(result.name.filter { !$0.isNewline }.prefix(120))
        files.append(SharedInboxItem.File(storedName: ext, displayName: display))
        entries.append(Entry(kind: kind, title: display.isEmpty ? ShareText.untitled : display))
    }

    /// Writes the manifest; returns the share's id for the app link.
    func commit() -> UUID? {
        guard let root, phase == .ready else { return nil }
        let item = SharedInboxItem(id: itemID, createdAt: Date(), prompt: prompt, texts: texts, urls: urls, files: files)
        do { try SharedInbox.write(item, root: root) } catch { phase = .failed(ShareText.unavailable); return nil }
        return itemID
    }

    func discard() {
        if let root { SharedInbox.remove(itemID, root: root) }
    }
}

enum ShareText {
    static func t(_ key: String) -> String { NSLocalizedString(key, comment: "") }
    static var title: String { t("发送到 Covey") }
    static var cancel: String { t("取消") }
    static var send: String { t("发送") }
    static var done: String { t("完成") }
    static var prompt: String { t("想让 Covey 做什么？（可选）") }
    static var note: String { t("会在 Covey 中新建对话并带入这些内容，由你确认后再发送。") }
    static var empty: String { t("没有可以发送到 Covey 的内容。支持文字、链接、图片、PDF 和文本文件。") }
    static var unavailable: String { t("暂时无法发送到 Covey，请稍后再试。") }
    static var handedOff: String { t("已交给 Covey。打开 Covey 即可继续。") }
    static var notificationTitle: String { t("已收到分享的内容") }
    static var notificationBody: String { t("轻点在 Covey 中继续。") }
    static var untitled: String { t("未命名文件") }
    static func skipped(_ count: Int) -> String { String(format: t("有 %d 项无法添加（类型不支持、文件过大或超过 6 个）。"), count) }
}

struct ShareComposerView: View {
    @ObservedObject var state: ShareState
    let cancel: () -> Void
    let send: () -> Void
    let done: () -> Void
    @FocusState private var promptFocused: Bool

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(ShareText.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if state.phase != .handedOff { Button(ShareText.cancel, action: cancel) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if state.phase == .handedOff {
                            Button(ShareText.done, action: done).fontWeight(.semibold)
                        } else {
                            Button(ShareText.send, action: send)
                                .fontWeight(.semibold)
                                .disabled(state.phase != .ready)
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            message(ShareText.empty, systemImage: "tray")
        case .failed(let text):
            message(text, systemImage: "exclamationmark.triangle")
        case .handedOff:
            message(ShareText.handedOff, systemImage: "checkmark.circle")
        case .ready:
            Form {
                Section {
                    TextField(ShareText.prompt, text: $state.prompt, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($promptFocused)
                } footer: {
                    Text(ShareText.note)
                }
                Section {
                    ForEach(state.entries) { entry in
                        Label {
                            Text(entry.title).lineLimit(2)
                        } icon: {
                            Image(systemName: icon(entry.kind))
                        }
                    }
                } footer: {
                    if state.skipped > 0 { Text(ShareText.skipped(state.skipped)) }
                }
            }
            .onAppear { promptFocused = true }
        }
    }

    private func message(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.system(size: 32, weight: .regular)).foregroundStyle(.secondary)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func icon(_ kind: ShareState.Entry.Kind) -> String {
        switch kind {
        case .text: "text.alignleft"
        case .link: "link"
        case .image: "photo"
        case .document: "doc"
        }
    }
}
