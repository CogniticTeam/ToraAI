import Foundation
import ImageIO
import UniformTypeIdentifiers
import AVFoundation
import PDFKit

actor AttachmentStore {
    private let root: URL
    init(root: URL = URL.applicationSupportDirectory.appending(path: "Covey/uploads")) { self.root = root }

    func importFile(_ url: URL, owner: String, capabilities: MediaCapabilities) async throws -> ChatAttachment {
        guard url.isFileURL else { throw ChatError.invalidURL }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 30 * 1024 * 1024 else { throw ChatError.invalidResponse(L10n.text("文件为空或过大，请选择较小的附件。")) }
        var name = String(url.lastPathComponent.filter { !$0.isNewline && !$0.isASCIIControl }.prefix(120))
        let kind: AttachmentKind
        let mime: String
        let data: Data
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String), type.conforms(to: .image) {
            guard capabilities.images else { throw ChatError.invalidResponse(L10n.text("当前模型不支持图片。")) }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            guard width > 0, height > 0, width <= 20_000, height <= 20_000, Int64(width) * Int64(height) <= 100_000_000,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2_048, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else {
                throw ChatError.invalidResponse(L10n.text("无法读取此图片，请选择另一张图片。"))
            }
            let encoded = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else { throw ChatError.storage }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ChatError.storage }
            data = encoded as Data
            kind = .image
            mime = "image/jpeg"
            name = String((name as NSString).deletingPathExtension.prefix(100)) + ".jpg"
        } else {
            guard size <= MediaInputPolicy.maximumBytes else { throw ChatError.invalidResponse(L10n.text("单个附件最大 10 MB，请选择较小的文件或视频。")) }
            let type = UTType(filenameExtension: url.pathExtension.lowercased())
            if type?.conforms(to: .movie) == true {
                guard capabilities.videos, ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) else { throw ChatError.invalidResponse(L10n.text("当前模型不支持此视频格式。")) }
                kind = .video
                mime = url.pathExtension.lowercased() == "mov" ? "video/quicktime" : "video/mp4"
                let asset = AVURLAsset(url: url)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                try Task.checkCancellation()
                guard !tracks.isEmpty else { throw ChatError.invalidResponse(L10n.text("此文件没有可读取的视频画面。")) }
            } else {
                guard capabilities.canUpload else { throw ChatError.invalidResponse(L10n.text("当前模型不支持文件。")) }
                kind = .file
                let sourceMIME = Self.fileMIME(url.pathExtension)
                guard MediaInputPolicy.allowedFiles.contains(sourceMIME) || (capabilities.documentParsing && DeepSeekDocumentPolicy.officeTypes.values.contains(sourceMIME)) else {
                    throw ChatError.invalidResponse(L10n.text("当前模型不支持此文件格式。"))
                }
                // Models without a binary-file API receive locally extracted text, never an unsupported file part.
                mime = sourceMIME == "application/pdf" && !capabilities.files ? "text/plain" : sourceMIME
            }
            if kind == .file, url.pathExtension.lowercased() == "pdf", !capabilities.files {
                guard let document = PDFDocument(url: url), document.pageCount <= 100,
                      let text = document.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                    throw ChatError.invalidResponse(L10n.text("此 PDF 无法提取文字，或超过 100 页。扫描件可改用图片上传。"))
                }
                data = Data(text.utf8)
            } else { data = try Data(contentsOf: url) }
            if kind == .file {
                if mime == "application/pdf" {
                    guard data.starts(with: Data("%PDF-".utf8)) else { throw ChatError.invalidResponse(L10n.text("PDF 文件格式无效。")) }
                } else if !DeepSeekDocumentPolicy.officeTypes.values.contains(mime) {
                    guard data.count <= 512 * 1024, String(data: data, encoding: .utf8) != nil else { throw ChatError.invalidResponse(L10n.text("文本文件需使用 UTF-8 编码，且最大 512 KB。")) }
                }
            }
        }
        let attachment = ChatAttachment(id: UUID(), kind: kind, mimeType: mime, name: name.isEmpty ? L10n.text("附件") : name, byteCount: data.count)
        try MediaInputPolicy.validate([attachment], capabilities: capabilities)
        let directory = folder(owner)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = path(attachment.id, owner)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        #endif
        return attachment
    }

    func bytes(_ attachment: ChatAttachment, owner: String) throws -> Data {
        let file = path(attachment.id, owner)
        guard (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1) == attachment.byteCount else { throw ChatError.invalidResponse(L10n.text("附件已丢失或改变，请重新添加。")) }
        return try Data(contentsOf: file)
    }

    func restore(_ attachment: ChatAttachment, data: Data, owner: String) throws {
        guard data.count == attachment.byteCount, data.count <= 30_000_000 else { throw ChatError.storage }
        try MediaInputPolicy.validate([attachment],capabilities:MediaCapabilities(images:true,videos:true,files:true,documentParsing:true))
        let directory = folder(owner); try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let file = path(attachment.id,owner); try data.write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:file.path)
        #endif
    }

    func wire(_ attachment: ChatAttachment, owner: String) throws -> WireAttachment {
        WireAttachment(kind: attachment.kind, mimeType: attachment.mimeType, name: attachment.name, data: try bytes(attachment, owner: owner), localID: attachment.id)
    }

    func documentReference(for id: UUID, owner: String, credentialScope: String) -> DeepSeekFileReference? {
        let url = folder(owner).appending(path: id.uuidString + ".deepseek." + ChatPreferences.scope(credentialScope) + ".json")
        guard let data = try? Data(contentsOf: url), let reference = try? JSONDecoder().decode(DeepSeekFileReference.self, from: data), reference.usable else { return nil }
        return reference
    }

    func saveDocumentReference(_ reference: DeepSeekFileReference, for id: UUID, owner: String, credentialScope: String) throws {
        let directory = folder(owner)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appending(path: id.uuidString + ".deepseek." + ChatPreferences.scope(credentialScope) + ".json")
        try JSONEncoder().encode(reference).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }

    func duplicate(_ attachment: ChatAttachment, owner: String) throws -> ChatAttachment {
        _ = try bytes(attachment, owner: owner)
        let copy = ChatAttachment(id: UUID(), kind: attachment.kind, mimeType: attachment.mimeType, name: attachment.name, byteCount: attachment.byteCount)
        do {
            try FileManager.default.copyItem(at: path(attachment.id, owner), to: path(copy.id, owner))
            for source in try FileManager.default.contentsOfDirectory(at: folder(owner), includingPropertiesForKeys: nil) where source.lastPathComponent.hasPrefix(attachment.id.uuidString + ".deepseek.") {
                let name = copy.id.uuidString + source.lastPathComponent.dropFirst(attachment.id.uuidString.count)
                try FileManager.default.copyItem(at: source, to: folder(owner).appending(path: name))
            }
            return copy
        } catch { remove([copy.id], owner: owner); throw error }
    }

    func remove(_ ids: [UUID], owner: String) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(owner), includingPropertiesForKeys: nil)) ?? []
        for file in files where ids.contains(where: { file.lastPathComponent.hasPrefix($0.uuidString + ".") }) {
            try? FileManager.default.removeItem(at: file)
        }
    }
    func clear(owner: String) { try? FileManager.default.removeItem(at: folder(owner)) }
    private func folder(_ owner: String) -> URL { root.appending(path: ChatPreferences.scope(owner), directoryHint: .isDirectory) }
    private func path(_ id: UUID, _ owner: String) -> URL { folder(owner).appending(path: id.uuidString + ".bin") }
    private static func fileMIME(_ ext: String) -> String {
        if let mime = DeepSeekDocumentPolicy.officeTypes[ext.lowercased()] { return mime }
        switch ext.lowercased() { case "pdf": return "application/pdf"; case "txt": return "text/plain"; case "md", "markdown": return "text/markdown"; case "csv": return "text/csv"; case "json": return "application/json"; default: return "application/octet-stream" }
    }
}

private extension Character {
    var isASCIIControl: Bool { unicodeScalars.contains { $0.value < 32 || $0.value == 127 } }
}
