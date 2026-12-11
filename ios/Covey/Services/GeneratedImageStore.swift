import Foundation
import ImageIO
import UniformTypeIdentifiers

actor GeneratedImageStore {
    private let root: URL
    init(root: URL = URL.applicationSupportDirectory.appending(path: "Covey/generated-images")) { self.root = root }

    func importImage(from url: URL, owner: String) throws -> UUID {
        guard url.isFileURL else { throw ChatError.storage }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 30_000_000,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_048,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw ChatError.invalidResponse(L10n.text("无法读取生成的图片。")) }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { throw ChatError.storage }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ChatError.storage }
        let directory = folder(owner)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = UUID()
        let file = directory.appending(path: id.uuidString + ".jpg")
        try (output as Data).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        #endif
        return id
    }

    func importData(_ data: Data, owner: String) throws -> UUID {
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".image")
        try data.write(to: temporary, options: .atomic)
        defer { try? FileManager.default.removeItem(at: temporary) }
        return try importImage(from: temporary, owner: owner)
    }

    func data(id: UUID, owner: String) throws -> Data {
        let url = folder(owner).appending(path: id.uuidString + ".jpg")
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 10_000_000 else { throw ChatError.storage }
        return try Data(contentsOf: url)
    }

    func restore(_ data: Data, id: UUID, owner: String) throws {
        guard !data.isEmpty, data.count <= 30_000_000, let source = CGImageSourceCreateWithData(data as CFData,nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16000, height <= 16000 else { throw ChatError.storage }
        let directory = folder(owner); try FileManager.default.createDirectory(at: directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let file = directory.appending(path:id.uuidString+".jpg"); try data.write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:file.path)
        #endif
    }

    func remove(ids: [UUID], owner: String) {
        for id in ids { try? FileManager.default.removeItem(at: folder(owner).appending(path: id.uuidString + ".jpg")) }
    }

    func duplicate(id: UUID, owner: String) throws -> UUID {
        _ = try data(id: id, owner: owner)
        let copy = UUID(), directory = folder(owner)
        let destination = directory.appending(path: copy.uuidString + ".jpg")
        do {
            try FileManager.default.copyItem(at: directory.appending(path: id.uuidString + ".jpg"), to: destination)
            return copy
        } catch { try? FileManager.default.removeItem(at: destination); throw error }
    }

    func clear(owner: String) {
        try? FileManager.default.removeItem(at: folder(owner))
    }

    private func folder(_ owner: String) -> URL { root.appending(path: ChatPreferences.scope(owner), directoryHint: .isDirectory) }
}
