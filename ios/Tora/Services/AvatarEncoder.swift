#if canImport(UIKit)
import UIKit

/// Profile photo for sign-up: a centre-cropped 128 px JPEG data URL, kept under the
/// auth endpoint's 32 KB body limit (same size as Desktop and web).
enum AvatarEncoder {
    static let maxLength = 24_000

    static func dataURL(from data: Data) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        return dataURL(from: image)
    }

    static func dataURL(from image: UIImage) -> String? {
        let side = min(image.size.width, image.size.height)
        guard side > 0 else { return nil }
        let target = CGSize(width: 128, height: 128)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let scale = 128 / side
        let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let square = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(x: (128 - drawn.width) / 2, y: (128 - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
        for quality in stride(from: 0.85, through: 0.4, by: -0.15) {
            guard let jpeg = square.jpegData(compressionQuality: quality) else { return nil }
            let url = "data:image/jpeg;base64," + jpeg.base64EncodedString()
            if url.count <= maxLength { return url }
        }
        return nil
    }
}
#endif
