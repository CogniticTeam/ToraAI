import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import CoreTransferable
import AVFoundation
import UIKit

struct PickedMobileMedia: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            guard (try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 30 * 1024 * 1024 else {
                throw ChatError.invalidResponse(L10n.text("附件过大，请选择较小的图片或视频。"))
            }
            let directory = FileManager.default.temporaryDirectory.appending(path: "tora-picked-" + UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let destination = directory.appending(path: received.file.lastPathComponent)
            do { try FileManager.default.copyItem(at: received.file, to: destination) }
            catch { try? FileManager.default.removeItem(at: directory); throw error }
            return Self(url: destination)
        }
    }
}

struct MobileUploadButton: View {
    var createImage: () -> Void
    @EnvironmentObject private var model: AppModel
    @State private var showsPhotos = false
    @State private var showsFiles = false
    @State private var showsCamera = false
    @State private var selected: [PhotosPickerItem] = []
    @State private var context: DraftInputContext?
    @State private var work: Task<Void, Never>?
    @State private var loading = false
    @State private var workID: UUID?
    @State private var cameraPermission: Task<Void, Never>?

    var body: some View {
        let capabilities = model.selectedModel?.media ?? MediaCapabilities()
        let uploadsUnavailable = model.isAppleBusy || model.draftAttachments.count >= MediaInputPolicy.maximumCount
        Group {
            if model.canUseAccount {
                Menu {
                    if capabilities.images {
                        Button(L10n.text("拍照"), systemImage: "camera") { openCamera() }
                            .disabled(uploadsUnavailable)
                    }
                    if capabilities.images || capabilities.videos {
                        Button(L10n.text("相册"), systemImage: "photo.on.rectangle") {
                            context = model.draftInputContext(); selected = []; showsPhotos = true; CoveyHaptics.tap()
                        }
                        .disabled(uploadsUnavailable)
                    }
                    if capabilities.canUpload {
                        Button(L10n.text("文件"), systemImage: "folder") {
                            context = model.draftInputContext(); showsFiles = true; CoveyHaptics.tap()
                        }
                        .disabled(uploadsUnavailable)
                    }
                    if model.isAppleBusy {
                        Button(L10n.text("停止 Apple 智能整理"), systemImage: "stop.circle") { model.cancelAppleAssistance() }
                    } else if model.appleCapabilities.localModel {
                        Section(L10n.text("Apple 智能操作")) {
                            Button(L10n.text("润色草稿"), systemImage: "pencil.and.scribble") { model.performAppleAssistance(.rewrite) }
                                .disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button(L10n.text("整理对话摘要"), systemImage: "text.alignleft") { model.performAppleAssistance(.summary) }
                                .disabled(model.conversation == nil)
                            Button(L10n.text("提取对话待办"), systemImage: "checklist") { model.performAppleAssistance(.tasks) }
                                .disabled(model.conversation == nil)
                            Button(L10n.text("智能命名对话"), systemImage: "textformat") { model.performAppleAssistance(.title) }
                                .disabled(model.conversation == nil)
                        }
                    }
                    if model.supportsImageGeneration {
                        Button(L10n.text("生成配图"), systemImage: "photo.badge.plus", action: createImage)
                    }
                    if !capabilities.canUpload && !model.appleCapabilities.localModel && !model.supportsImageGeneration && !model.isAppleBusy {
                        Text(L10n.text("当前模型仅支持文字输入。"))
                    }
                } label: {
                    Group { if loading || model.isImportingAttachments { ProgressView().controlSize(.mini) } else { Image(systemName: "plus") } }
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isGenerating || model.isVoiceBusy || loading)
                .accessibilityLabel(L10n.text("添加附件"))
            }
        }
        .photosPicker(isPresented: $showsPhotos, selection: $selected, maxSelectionCount: max(1, MediaInputPolicy.maximumCount - model.draftAttachments.count),
                      matching: photoFilter(capabilities))
        .fullScreenCover(isPresented: $showsCamera) {
            CameraCapture { result in
                showsCamera = false
                switch result {
                case .success(let url): if let url, let context { importFiles([url], context: context, ownedTemporary: true) }
                case .failure(let error): model.show(error)
                }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: fileTypes(capabilities), allowsMultipleSelection: true) { result in
            guard let context else { return }
            switch result {
            case .success(let urls):
                guard urls.count <= MediaInputPolicy.maximumCount - model.draftAttachments.count else {
                    model.showError()
                    return
                }
                importFiles(urls, context: context)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.show(error) }
            }
        }
        .onChange(of: selected) { _, items in
            guard !items.isEmpty, let context else { return }
            work?.cancel()
            let id = UUID(); workID = id
            loading = true
            let preparation = model.beginMediaPreparation(context: context)
            work = Task { @MainActor in
                defer { if workID == id { loading = false }; if let preparation { model.endMediaPreparation(preparation) } }
                for item in items {
                    guard !Task.isCancelled, preparation != nil else { break }
                    do {
                        guard let file = try await item.loadTransferable(type: PickedMobileMedia.self) else { throw ChatError.storage }
                        defer { try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent()) }
                        await model.importAttachment(from: file.url, context: context)
                    } catch { if !Task.isCancelled, model.owner == context.owner { model.show(error) } }
                }
            }
        }
        .onChange(of: model.draftInputContext()) { _, _ in cancel() }
        .onDisappear { if !showsCamera && !showsPhotos && !showsFiles { cancel() } }
    }

    private func importFiles(_ urls: [URL], context: DraftInputContext, ownedTemporary: Bool = false) {
        work?.cancel()
        let id = UUID(); workID = id
        let preparation = model.beginMediaPreparation(context: context)
        loading = true
        work = Task { @MainActor in
            defer {
                if workID == id { loading = false }
                if let preparation { model.endMediaPreparation(preparation) }
                if ownedTemporary { for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
            }
            guard preparation != nil else { return }
            for url in urls { await model.importAttachment(from: url, context: context) }
        }
    }

    private func openCamera() {
        CoveyHaptics.tap()
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { model.showError(); return }
        let request = model.draftInputContext()
        context = request
        cameraPermission?.cancel()
        cameraPermission = Task { @MainActor in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled, model.draftInputContext() == request else { return }
            if allowed { showsCamera = true }
            else { model.showError() }
        }
    }

    private func cancel() {
        work?.cancel(); work = nil; workID = nil; loading = false
        cameraPermission?.cancel(); cameraPermission = nil
        showsCamera = false; showsPhotos = false; showsFiles = false; selected = []
    }
    private func photoFilter(_ c: MediaCapabilities) -> PHPickerFilter { c.images && c.videos ? .any(of: [.images, .videos]) : c.videos ? .videos : .images }
    private func fileTypes(_ c: MediaCapabilities) -> [UTType] {
        var types: [UTType] = []
        if c.images { types.append(.image) }
        if c.videos { types += [.mpeg4Movie, .quickTimeMovie] }
        if c.canUpload { types += [.pdf, .plainText, .json, .commaSeparatedText, UTType(filenameExtension: "md") ?? .plainText] }
        if c.documentParsing { types += DeepSeekDocumentPolicy.officeTypes.keys.compactMap { UTType(filenameExtension: $0) } }
        return types.isEmpty ? [.image] : types
    }
}

struct CameraCapture: UIViewControllerRepresentable {
    var completion: (Result<URL?, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let completion: (Result<URL?, Error>) -> Void
        init(completion: @escaping (Result<URL?, Error>) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(.success(nil)) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            do {
                guard let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.9) else { throw ChatError.storage }
                let folder = FileManager.default.temporaryDirectory.appending(path: "tora-camera-" + UUID().uuidString, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let url = folder.appending(path: L10n.text("拍摄照片.jpg"))
                do {
                    try data.write(to: url, options: .atomic)
                    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
                } catch { try? FileManager.default.removeItem(at: folder); throw error }
                completion(.success(url))
            } catch { completion(.failure(error)) }
        }
    }
}

struct MobileAttachmentStrip: View {
    @EnvironmentObject private var model: AppModel
    let attachments: [ChatAttachment]
    var removable = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { item in
                    HStack(spacing: 6) {
                        AttachmentThumbnail(attachment: item)
                        if removable {
                            Button { CoveyHaptics.tap(); model.removeDraftAttachment(item.id) } label: {
                                Image(systemName: "xmark").font(.caption).frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.text("移除附件 \(item.name)"))
                        }
                    }
                    .padding(6)
                    .background(CoveyColor.card, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("attachment-card")
                }
            }
        }
        .frame(height: 76)
        .defaultScrollAnchor(removable ? .leading : .trailing, for: .alignment)
        .defaultScrollAnchor(removable ? .leading : .trailing, for: .initialOffset)
    }
}

private struct AttachmentThumbnail: View {
    @EnvironmentObject private var model: AppModel
    var attachment: ChatAttachment
    @State private var image: UIImage?
    @State private var showsViewer = false
    var body: some View {
        HStack(spacing: 6) {
            if let image { Image(uiImage: image).resizable().scaledToFill().frame(width: 54, height: 54).clipped().clipShape(RoundedRectangle(cornerRadius: 8)) }
            else { Image(systemName: attachment.kind == .video ? "film" : attachment.kind == .image ? "photo" : "doc").frame(width: 30, height: 44) }
            Text(attachment.name)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 118, alignment: .leading)
        }
        .foregroundStyle(CoveyColor.ink)
        .task(id: model.owner + attachment.id.uuidString) {
            image = nil
            guard attachment.kind == .image else { return }
            let owner = model.owner
            if let data = try? await model.attachmentData(attachment), !Task.isCancelled, owner == model.owner { image = UIImage(data: data) }
        }
        .accessibilityLabel(L10n.text("\(attachment.kind == .image ? L10n.text("图片") : attachment.kind == .video ? L10n.text("视频") : L10n.text("文件"))附件，\(attachment.name)"))
        .contentShape(Rectangle())
        .onTapGesture { if image != nil { CoveyHaptics.tap(); showsViewer = true } }
        .fullScreenCover(isPresented: $showsViewer) {
            ChatImageViewer(initial: .attachment(attachment)).workspaceSidebar()
        }
    }
}
