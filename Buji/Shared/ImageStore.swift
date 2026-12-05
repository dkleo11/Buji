import UIKit
import ImageIO

/// 图片存取：存库前压成 JPEG，读取时直接解码成缩略图
enum ImageStore {
    /// 压成 JPEG，最长边不超过 maxSide，用于存库
    static func jpegData(from image: UIImage, maxSide: CGFloat = 1200, quality: CGFloat = 0.8) -> Data? {
        downscaled(image, maxSide: maxSide).jpegData(compressionQuality: quality)
    }

    /// 等比缩小（用重绘方式，避免整张大图解码占内存）
    static func downscaled(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else { return image }
        let scale = maxSide / longest
        // 极端长条图（如 1×10000）按比例算出的短边 floor 后会是 0，UIGraphicsImageRenderer
        // 拿到 0 尺寸的上下文会画不出内容（甚至触发断言）；短边至少留 1 像素
        let newSize = CGSize(
            width: max(1, floor(size.width * scale)),
            height: max(1, floor(size.height * scale))
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    /// 从库里解码缩略图（解码时直接缩到目标尺寸，省内存）
    static func thumbnail(from data: Data, maxSide: CGFloat = 600) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide * 3,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}
