import Foundation
import CoreGraphics

// MARK: - CGImage 几何 / 像素工具（平台无关，供 PatternRecognizer / ColorAnalyzer 共用）

extension CGImage {
    /// 等比缩小到最长边 ≤ maxSide（sRGB、8bit、预乘 alpha）。maxSide ≤ 0 或本来就够小时原样返回。
    /// 相机 / 相册图片常有上千万像素，先缩一遍再做后续处理既省内存又稳定耗时。
    func downscaled(maxSide: Int) -> CGImage {
        let w = width, h = height
        guard maxSide > 0, w > 0, h > 0, max(w, h) > maxSide else { return self }
        let scale = Double(maxSide) / Double(max(w, h))
        let tw = max(1, Int((Double(w) * scale).rounded()))
        let th = max(1, Int((Double(h) * scale).rounded()))
        guard let ctx = Self.makeBitmapContext(width: tw, height: th) else { return self }
        ctx.interpolationQuality = .high
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: tw, height: th))
        return ctx.makeImage() ?? self
    }

    /// 取出 sRGB RGBA8 像素（行优先、无行填充，每像素 4 字节，alpha 预乘）。读不到返回 nil。
    /// 注意：CGContext(bytesPerRow: 0) 返回的上下文会把每行填充到对齐字节数（如宽 100 → 416 字节/行，
    /// 而不是 400），必须按 bytesPerRow 逐行拷贝，否则读取的像素会逐行错位。
    func rgba8Bitmap() -> (width: Int, height: Int, pixels: [UInt8])? {
        let w = width, h = height
        guard w > 0, h > 0, let ctx = Self.makeBitmapContext(width: w, height: h) else { return nil }
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let rowBytes = w * 4
        let bytesPerRow = ctx.bytesPerRow
        if bytesPerRow == rowBytes {
            return (w, h, [UInt8](Data(bytes: data, count: rowBytes * h)))
        }
        let src = UnsafeRawBufferPointer(start: data, count: bytesPerRow * h)
        var pixels = [UInt8](repeating: 0, count: rowBytes * h)
        for y in 0..<h {
            pixels.replaceSubrange((y * rowBytes)..<((y + 1) * rowBytes),
                                   with: src[(y * bytesPerRow)..<((y * bytesPerRow) + rowBytes)])
        }
        return (w, h, pixels)
    }

    private static func makeBitmapContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }
}

/// 毫秒计时
@inline(__always) func elapsedMs(_ t0: DispatchTime) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000
}
