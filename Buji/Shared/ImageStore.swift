import UIKit
import ImageIO
import CryptoKit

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

    /// 后台线程专用的缩略图解码：在 `thumbnail(from:)` 之上把位图真正解出来。
    /// ImageIO 给的 CGImage 是懒解码的，首次绘制时仍可能回主线程解一遍；
    /// `preparingForDisplay()` 直接生成可绘制的位图，且可以在任意线程调用。
    /// 失败返回 nil（调用方显示占位）。`thumbnail(from:)` 的签名与行为保持不变，老调用点不受影响。
    static func decodedThumbnail(from data: Data, maxSide: CGFloat = 600) -> UIImage? {
        guard let image = thumbnail(from: data, maxSide: maxSide) else { return nil }
        return image.preparingForDisplay() ?? image
    }
}

// #region thumbnail-core
// 这一段只依赖 Foundation / CryptoKit（不碰 UIKit），裸 swiftc 探针按上面两个标记原样抽出编译，
// 保证探针跑的就是线上同一份实现。区域内不要引用 UIImage。

/// 缩略图缓存 key：「照片 Data 长度 + SHA256 前 8 字节 + 目标尺寸」。
/// 用内容而不是 `Fabric.id`：编辑时换照片 id 不变，按 id 缓存会把旧图一直显示下去；
/// 目标尺寸参与 key，因为同一张照片在网格卡片（540px）和列表行（180px）解出的图不一样。
enum ThumbnailKey {
    static func make(_ data: Data, maxSide: CGFloat) -> String {
        let digest = SHA256.hash(data: data)
        let prefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(data.count)-\(prefix)-\(Int(maxSide))"
    }
}

/// 缩略图异步缓存核心：缓存 + 后台解码 + 同 key 去重，和具体图片类型无关。
///
/// - 缓存：`NSCache<NSString, Image>`，key 由调用方给（照片内容哈希 + 目标尺寸）
/// - 解码：`Task.detached` 里跑 `decode`，主线程只收结果，不在主线程解码
/// - 去重：同一 key 同时只有一个解码任务，其它调用 await 同一个 Task，同一张图只解一次
/// - 失败：返回 nil，且不写缓存（下次还能重试），由调用方显示占位
@MainActor
final class ThumbnailCache<Image: AnyObject> {
    private let cache = NSCache<NSString, Image>()
    /// 在途解码任务：key 相同只解一次
    private var inFlight: [String: Task<Image?, Never>] = [:]

    private let decode: (Data, CGFloat) -> Image?
    private let cost: (Image) -> Int

    init(
        totalCostLimit: Int = 64 * 1024 * 1024,
        countLimit: Int = 400,
        decode: @escaping (Data, CGFloat) -> Image?,
        cost: @escaping (Image) -> Int
    ) {
        self.decode = decode
        self.cost = cost
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
    }

    /// 同步命中：首帧直接拿已解好的图，滚动回来不会先闪一下占位
    func cachedImage(forKey key: String) -> Image? {
        cache.object(forKey: key as NSString)
    }

    /// 取图：命中缓存立刻返回；未命中在后台解码，解完写缓存再返回。
    /// 调用方（SwiftUI `.task`）被取消时，这里的解码不会被中途打断 —— ImageIO 本身也不响应取消，
    /// 让它解完进缓存，下次滚回来直接命中；「取消不回填」由调用方 await 之后检查 `Task.isCancelled` 保证。
    func image(forKey key: String, data: Data, maxSide: CGFloat) async -> Image? {
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let running = inFlight[key] { return await running.value }

        // 先把闭包取出来：detached 闭包在非隔离上下文里跑，不能再去摸 self 的隔离属性
        let decode = self.decode
        let task = Task.detached(priority: .userInitiated) { decode(data, maxSide) }
        inFlight[key] = task

        let image = await task.value
        // 回主线程收尾：写缓存和清在途标记之间没有 await，不会和别的调用交错
        if let image {
            cache.setObject(image, forKey: key as NSString, cost: cost(image))
        }
        inFlight[key] = nil
        return image
    }
}
// #endregion thumbnail-core

/// 布料缩略图加载器：整个 App 共用一份缓存（网格卡片 540px、列表行 180px 各有自己的 key）
@MainActor
enum ThumbnailLoader {
    static let shared = ThumbnailCache<UIImage>(
        decode: { data, maxSide in ImageStore.decodedThumbnail(from: data, maxSide: maxSide) },
        cost: { image in
            let pixels = image.size.width * image.scale * image.size.height * image.scale
            return Int(pixels * 4)
        }
    )
}
