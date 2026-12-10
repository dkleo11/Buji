import UIKit
import Vision

/// 一次布料照片识别的结果
struct FabricAnalysis {
    /// 主色 "#RRGGBB"
    var hex: String
    var colorName: String
    var category: FabricColorCategory
    var pattern: FabricPattern
}

/// 布料照片 → 主色、颜色名、颜色分类、花纹。
/// 纯 CPU 同步函数，调用方放到后台线程跑（Task.detached）。
enum FabricAnalyzer {
    /// 任何环节失败 / 取不到像素时的兜底结果
    static let fallback = FabricAnalysis(hex: "#9A9A9A", colorName: "灰", category: .gray, pattern: .solid)

    static func analyze(_ cgImage: CGImage) -> FabricAnalysis {
        let pixels = rgbaPixels(of: cgImage, maxSide: 96)
        guard pixels.count >= 4 else { return fallback }

        // 主色：k-means 最大簇的均值
        let kmeans = dominantCluster(in: pixels)
        let c = kmeans.center
        let hex = String(
            format: "#%02X%02X%02X",
            Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded())
        )

        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
            .getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        let h = Double(hue) * 360, s = Double(sat), b = Double(bri)

        let pattern = detectPattern(
            in: cgImage,
            solidCandidate: kmeans.nonDominantRatio < 0.08
        )

        return FabricAnalysis(
            hex: hex,
            colorName: ColorNaming.name(hue: h, saturation: s, brightness: b),
            category: FabricColorCategory.categorize(hue: h, saturation: s, brightness: b),
            pattern: pattern
        )
    }

    // MARK: - 像素

    private struct RGB {
        var r: Double
        var g: Double
        var b: Double
    }

    private static func distance2(_ a: RGB, _ b: RGB) -> Double {
        let dr = a.r - b.r, dg = a.g - b.g, db = a.b - b.b
        return dr * dr + dg * dg + db * db
    }

    /// 把图缩到长边 ≤ maxSide，取出 RGBA 像素（各分量 0~1），跳过透明像素
    private static func rgbaPixels(of cgImage: CGImage, maxSide: Int) -> [RGB] {
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return [] }
        let scale = min(1, Double(maxSide) / Double(max(w, h)))
        let tw = max(1, Int((Double(w) * scale).rounded()))
        let th = max(1, Int((Double(h) * scale).rounded()))
        let bytesPerRow = tw * 4

        guard let data = NSMutableData(length: th * bytesPerRow),
              let ctx = CGContext(
                data: data.mutableBytes,
                width: tw,
                height: th,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return [] }

        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: tw, height: th))

        let buf = [UInt8](Data(referencing: data))
        var pixels: [RGB] = []
        pixels.reserveCapacity(tw * th)
        var i = 0
        while i + 3 < buf.count {
            let alpha = buf[i + 3]
            if alpha >= 128 {
                // CGContext 输出的是预乘 alpha：半透明像素的 RGB 已乘过 a/255，
                // 直接当颜色用会把 alpha 128 的纯红算成暗红 #800000。这里反预乘回真实颜色
                // （与 ColorAnalyzer.labPixels 的做法一致），越界分量截断到 1
                let k = alpha == 255 ? 1 : 255 / Double(alpha)
                pixels.append(RGB(
                    r: min(1, Double(buf[i]) / 255 * k),
                    g: min(1, Double(buf[i + 1]) / 255 * k),
                    b: min(1, Double(buf[i + 2]) / 255 * k)
                ))
            }
            i += 4
        }
        return pixels
    }

    // MARK: - 主色 k-means

    /// 返回最大簇的中心，以及「非主色像素」占比（离主簇中心的 RGB 距离 > 0.25 的像素比例）
    private static func dominantCluster(in pixels: [RGB]) -> (center: RGB, nonDominantRatio: Double) {
        let sorted = pixels.sorted { $0.r + $0.g + $0.b < $1.r + $1.g + $1.b }
        // 按亮度排序后取四个分位点做初始中心
        var centers: [RGB] = (0..<4).map { sorted[(sorted.count * (2 * $0 + 1)) / 8] }
        var counts = [Int](repeating: 0, count: 4)

        for _ in 0..<12 {
            var sums = [RGB](repeating: RGB(r: 0, g: 0, b: 0), count: 4)
            counts = [Int](repeating: 0, count: 4)
            for p in pixels {
                var best = 0
                var bestD = Double.greatestFiniteMagnitude
                for (i, c) in centers.enumerated() {
                    let d = distance2(p, c)
                    if d < bestD {
                        bestD = d
                        best = i
                    }
                }
                sums[best].r += p.r
                sums[best].g += p.g
                sums[best].b += p.b
                counts[best] += 1
            }
            var moved = false
            for i in 0..<4 where counts[i] > 0 {
                let n = Double(counts[i])
                let nc = RGB(r: sums[i].r / n, g: sums[i].g / n, b: sums[i].b / n)
                if distance2(nc, centers[i]) > 1e-8 { moved = true }
                centers[i] = nc
            }
            if !moved { break }
        }

        var major = 0
        for i in 1..<4 where counts[i] > counts[major] { major = i }
        let center = centers[major]

        var far = 0
        for p in pixels where distance2(p, center) > 0.25 * 0.25 { far += 1 }
        return (center, Double(far) / Double(pixels.count))
    }

    // MARK: - 花纹

    /// 系统分类器标签里的关键词 → 花纹
    private static let patternKeywords: [(pattern: FabricPattern, keywords: [String])] = [
        (.stripe, ["stripe", "striped"]),
        (.plaid, ["plaid", "check", "tartan"]),
        (.dot, ["dot", "dotted", "polka"]),
        (.floral, ["floral", "flower", "blossom"]),
        (.geometric, ["geometric", "triangle", "chevron", "zigzag", "lattice"]),
        (.print, ["print", "paisley", "abstract", "animal", "leopard", "butterfly", "lettering", "camo"]),
        (.solid, ["solid", "plain"]),
    ]

    /// 用系统内置图像分类器取标签 + 置信度；失败返回空数组
    private static func classify(_ cgImage: CGImage) -> [(String, Double)] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        return (request.results ?? []).map { ($0.identifier, Double($0.confidence)) }
    }

    private static func detectPattern(in cgImage: CGImage, solidCandidate: Bool) -> FabricPattern {
        // b) 分类器标签映射到花纹类别
        let mapped: [(FabricPattern, Double)] = classify(cgImage).compactMap { label in
            let id = label.0.lowercased()
            guard let hit = patternKeywords.first(where: { entry in
                entry.keywords.contains { id.contains($0) }
            }) else { return nil }
            return (hit.pattern, label.1)
        }
        let nonSolid = mapped.filter { $0.0 != .solid }

        // c) a) 为纯色 且 没有置信度 > 0.2 的非纯色标签 → 纯色
        if solidCandidate && !nonSolid.contains(where: { $0.1 > 0.2 }) {
            return .solid
        }
        // 纯色候选但出现了像样的花纹标签时，只在花纹标签里挑；否则在全部标签里挑
        let pool = solidCandidate ? nonSolid : mapped
        if let best = pool.max(by: { $0.1 < $1.1 }), best.1 > 0.12 {
            return best.0
        }
        return .print
    }
}
