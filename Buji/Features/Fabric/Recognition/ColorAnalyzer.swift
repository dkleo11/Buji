import Foundation
import CoreGraphics
import ImageIO
import Vision

// MARK: - 结果类型

/// 一个识别出的颜色
struct FabricColor: Sendable, Equatable {
    /// "#RRGGBB"
    let hex: String
    /// 中文色名，如「藏青」
    let name: String
    let category: FabricColorCategory
    /// 占（前景）像素的比例 0~1
    let ratio: Double
}

/// 一次颜色分析结果
struct ColorAnalysis: Sendable {
    let primary: FabricColor
    /// 占比 ≥ 20% 且与主色明显不同的次大簇；纯色布料为 nil
    let secondary: FabricColor?
    /// 是否用前景掩膜剔除了桌面 / 背景（false = 掩膜失败或前景太小，退回中心加权采样）
    let usedForegroundMask: Bool
    /// 掩膜判定的前景占比（没有掩膜时为 0）
    let foregroundRatio: Double
    let elapsedMs: Double

    var hex: String { primary.hex }
    var colorName: String { primary.name }
    var category: FabricColorCategory { primary.category }
}

// MARK: - 分析器

/// 布料照片 → 主色 / 辅色（hex + 中文色名 + 11 类颜色分类）。
///
/// 流程：最长边缩到 ~384 → VNGenerateForegroundInstanceMaskRequest 取前景掩膜剔除背景（失败或前景 < 20% 时退回中心加权采样）
/// → 掩膜像素在 Lab 空间做 k-means（k=4，确定性初始化）→ 合并相近簇 → 最大簇为主色，占比 ≥ 20% 的次大簇为辅色
/// → Lab 空间最近邻匹配中文色名调色板（L 分量加权，避免「浅灰」叫成「白」）。
///
/// 核心只依赖 Foundation / CoreGraphics / ImageIO / Vision，纯静态方法，可在任意线程同步调用。
enum ColorAnalyzer {
    struct Lab: Equatable, Sendable {
        var L: Float
        var a: Float
        var b: Float
        /// 彩度 sqrt(a² + b²)
        var chroma: Float { (a * a + b * b).squareRoot() }
    }

    struct Options {
        /// 最长边
        var maxSide = 384
        var clusters = 4
        /// 前景占比低于此值就不用掩膜，改中心加权
        var minForegroundRatio = 0.20
        /// 次大簇至少占这么多才算辅色
        var secondaryMinRatio = 0.20
        /// 色名匹配时 L 的权重
        var lightnessWeight: Float = 1.3
        /// k-means 最多采样多少像素（步长采样，确定性）
        var maxSamples = 60_000
        /// 是否调用前景掩膜（关掉可省时间，只用中心加权）
        var useForegroundMask = true
    }

    private struct Cluster {
        var center: Lab
        var weight: Float
        var ratio: Double
    }

    // MARK: 入口

    static func analyze(_ cgImage: CGImage, options: Options = Options()) -> ColorAnalysis? {
        let t0 = DispatchTime.now()
        let small = cgImage.downscaled(maxSide: options.maxSide)
        guard let bmp = small.rgba8Bitmap() else { return nil }
        let n = bmp.width * bmp.height
        let px = labPixels(bmp)

        // 1. 像素权重：前景掩膜 → 1/0；否则中心加权
        var weights: [Float]
        var usedMask = false
        var fgRatio = 0.0
        if options.useForegroundMask,
           let mask = foregroundMask(small, width: bmp.width, height: bmp.height),
           mask.ratio >= options.minForegroundRatio {
            weights = mask.weights
            usedMask = true
            fgRatio = mask.ratio
        } else {
            weights = centerWeights(width: bmp.width, height: bmp.height)
        }
        for i in 0..<n where !px.valid[i] { weights[i] = 0 }

        // 2. Lab k-means + 合并相近簇
        let clusters = clusterize(px.lab, weights, options)
        guard let primary = clusters.first else { return nil }
        let secondary = clusters.dropFirst().first { $0.ratio >= options.secondaryMinRatio }

        return ColorAnalysis(
            primary: makeColor(primary, options: options),
            secondary: secondary.map { makeColor($0, options: options) },
            usedForegroundMask: usedMask,
            foregroundRatio: fgRatio,
            elapsedMs: elapsedMs(t0)
        )
    }

    /// 文件入口（评估工具用；按 EXIF 方向摆正）
    static func analyze(url: URL, options: Options = Options()) -> ColorAnalysis? {
        guard let cg = Self.decode(url, maxPixel: 1024) else { return nil }
        return analyze(cg, options: options)
    }

    static func decode(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    // MARK: 像素 → Lab

    private static func labPixels(_ bmp: (width: Int, height: Int, pixels: [UInt8])) -> (lab: [Lab], valid: [Bool]) {
        let n = bmp.width * bmp.height
        var lab = [Lab](repeating: Lab(L: 0, a: 0, b: 0), count: n)
        var valid = [Bool](repeating: false, count: n)
        let p = bmp.pixels
        var i = 0
        while i + 3 < p.count {
            let alpha = Float(p[i + 3])
            if p[i + 3] >= 128 {
                let k = alpha >= 255 ? 1 : 255 / alpha  // 反预乘
                lab[i / 4] = ColorSpace.rgbToLab(
                    r: Float(p[i]) * k / 255,
                    g: Float(p[i + 1]) * k / 255,
                    b: Float(p[i + 2]) * k / 255
                )
                valid[i / 4] = true
            }
            i += 4
        }
        return (lab, valid)
    }

    // MARK: 前景掩膜

    struct MaskResult {
        /// 与位图同尺寸的 0/1 权重
        let weights: [Float]
        let ratio: Double
    }

    /// VNGenerateForegroundInstanceMaskRequest（iOS 17 / macOS 14+）。任何失败返回 nil。
    static func foregroundMask(_ image: CGImage, width: Int, height: Int) -> MaskResult? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let obs = request.results?.first as? VNInstanceMaskObservation,
              !obs.allInstances.isEmpty,
              let buf = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler)
        else { return nil }

        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
        let mw = CVPixelBufferGetWidth(buf), mh = CVPixelBufferGetHeight(buf)
        let bpr = CVPixelBufferGetBytesPerRow(buf)
        let fmt = CVPixelBufferGetPixelFormatType(buf)
        guard mw > 0, mh > 0, width > 0, height > 0 else { return nil }

        var weights = [Float](repeating: 0, count: width * height)
        var fg = 0
        for y in 0..<height {
            let sy = min(mh - 1, y * mh / height)
            for x in 0..<width {
                let sx = min(mw - 1, x * mw / width)
                let v: Float
                switch fmt {
                case kCVPixelFormatType_OneComponent8:
                    v = Float(base.loadUnaligned(fromByteOffset: sy * bpr + sx, as: UInt8.self)) / 255
                case kCVPixelFormatType_OneComponent32Float:
                    // 行末可能有填充，偏移不保证 4 字节对齐，用非对齐读取
                    v = base.loadUnaligned(fromByteOffset: sy * bpr + sx * 4, as: Float.self)
                default:
                    return nil
                }
                if v >= 0.5 {
                    weights[y * width + x] = 1
                    fg += 1
                }
            }
        }
        return MaskResult(weights: weights, ratio: Double(fg) / Double(width * height))
    }

    // MARK: 中心加权（掩膜退路）

    /// 以画面中心为 1、到边缘渐变为 0 的椭圆权重：r ≤ 0.8 全取，r ≥ 1.3 不取
    static func centerWeights(width: Int, height: Int) -> [Float] {
        var w = [Float](repeating: 0, count: width * height)
        guard width > 0, height > 0 else { return w }
        for y in 0..<height {
            let v = (Double(y) + 0.5) / Double(height) - 0.5
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width) - 0.5
                let r = 2 * (u * u + v * v).squareRoot()
                w[y * width + x] = r <= 0.8 ? 1 : Float(max(0, (1.3 - r) / 0.5))
            }
        }
        return w
    }

    // MARK: k-means

    private static func delta2(_ p: Lab, _ q: Lab) -> Float {
        let dL = p.L - q.L, da = p.a - q.a, db = p.b - q.b
        return dL * dL + da * da + db * db
    }

    /// ΔE76
    static func deltaE(_ p: Lab, _ q: Lab) -> Float { delta2(p, q).squareRoot() }

    /// 两个簇算不算「明显不同的颜色」：ΔE ≥ 12，且明度差 ≥ 30（藏青 vs 白）或 彩度差 ≥ 12（灰 vs 红、藏青 vs 黑）
    /// 或两个都有彩度时色相差 ≥ 20°（酒红 vs 藏青）。同一颜色的深浅阴影不算。
    static func isDistinct(_ p: Lab, _ q: Lab) -> Bool {
        let dE = deltaE(p, q)
        guard dE >= 12 else { return false }
        if abs(p.L - q.L) >= 30 { return true }
        if abs(p.chroma - q.chroma) >= 12 { return true }
        let cp = p.chroma, cq = q.chroma
        if cp >= 10, cq >= 10 {
            let h1 = atan2(p.b, p.a), h2 = atan2(q.b, q.a)
            var dh = abs(h1 - h2) * 180 / .pi
            if dh > 180 { dh = 360 - dh }
            if dh >= 20 { return true }
        }
        return false
    }

    /// 加权 Lloyd k-means（确定性：按 L 排序取分位点做初始中心），再把「不算明显不同」的簇合并。返回按权重降序。
    private static func clusterize(_ lab: [Lab], _ weight: [Float], _ o: Options) -> [Cluster] {
        let n = min(lab.count, weight.count)
        guard n > 0 else { return [] }

        // 步长采样（Options 是公开入口：maxSamples <= 0 会在 n / maxSamples 处 Int 除零崩溃；
        // 0 / 负数按「不限样本」处理，等价于逐像素扫描，既保留旧负值行为又不会静默丢样本）
        let sampleCap = o.maxSamples > 0 ? o.maxSamples : n
        let stride = max(1, n / sampleCap)
        var idx = [Int]()
        idx.reserveCapacity(min(n, sampleCap) + 1)
        var i = 0
        while i < n {
            if weight[i] > 0 { idx.append(i) }
            i += stride
        }
        guard !idx.isEmpty else { return [] }
        // k 至少 1：clusters <= 0 时 0..<k 是非法 Range（或 k=0 时下面 sumL[best] 越界）会直接崩
        let k = min(max(1, o.clusters), idx.count)

        idx.sort { lab[$0].L < lab[$1].L }
        var centers: [Lab] = (0..<k).map { lab[idx[(idx.count * (2 * $0 + 1)) / (2 * k)]] }
        var assign = [Int](repeating: -1, count: idx.count)
        var wsum = [Float](repeating: 0, count: k)

        for _ in 0..<20 {
            var sumL = [Float](repeating: 0, count: k)
            var sumA = [Float](repeating: 0, count: k)
            var sumB = [Float](repeating: 0, count: k)
            wsum = [Float](repeating: 0, count: k)
            var changed = false
            for (j, i) in idx.enumerated() {
                let p = lab[i]
                var best = 0
                var bestD = Float.greatestFiniteMagnitude
                for c in 0..<k {
                    let d = delta2(p, centers[c])
                    if d < bestD { bestD = d; best = c }
                }
                if assign[j] != best { assign[j] = best; changed = true }
                let w = weight[i]
                sumL[best] += p.L * w
                sumA[best] += p.a * w
                sumB[best] += p.b * w
                wsum[best] += w
            }
            for c in 0..<k where wsum[c] > 0 {
                centers[c] = Lab(L: sumL[c] / wsum[c], a: sumA[c] / wsum[c], b: sumB[c] / wsum[c])
            }
            if !changed { break }
        }

        var clusters = (0..<k).filter { wsum[$0] > 0 }.map { Cluster(center: centers[$0], weight: wsum[$0], ratio: 0) }
        clusters = mergeIndistinct(clusters)
        let total = clusters.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return [] }
        clusters.sort { $0.weight > $1.weight }
        return clusters.map { var c = $0; c.ratio = Double(c.weight / total); return c }
    }

    /// 反复合并最接近的「不算明显不同」的簇对（加权均值），直到任意两簇都明显不同
    private static func mergeIndistinct(_ clusters: [Cluster]) -> [Cluster] {
        var cs = clusters
        while cs.count > 1 {
            var bi = 0, bj = 1
            var bestD = Float.greatestFiniteMagnitude
            var found = false
            for i in 0..<cs.count {
                for j in (i + 1)..<cs.count where !isDistinct(cs[i].center, cs[j].center) {
                    let d = delta2(cs[i].center, cs[j].center)
                    if d < bestD { bestD = d; bi = i; bj = j; found = true }
                }
            }
            guard found else { break }
            let w = cs[bi].weight + cs[bj].weight
            let a = cs[bi], b = cs[bj]
            cs[bi] = Cluster(
                center: Lab(L: (a.center.L * a.weight + b.center.L * b.weight) / w,
                            a: (a.center.a * a.weight + b.center.a * b.weight) / w,
                            b: (a.center.b * a.weight + b.center.b * b.weight) / w),
                weight: w, ratio: 0
            )
            cs.remove(at: bj)
        }
        return cs
    }

    // MARK: 簇 → 颜色

    private static func makeColor(_ c: Cluster, options: Options) -> FabricColor {
        let rgb = ColorSpace.labToRgb(c.center)
        let (name, category) = nearestName(c.center, weight: options.lightnessWeight)
        return FabricColor(
            hex: ColorSpace.hex(r: rgb.r, g: rgb.g, b: rgb.b),
            name: name,
            category: category,
            ratio: c.ratio
        )
    }

    // MARK: 中文色名调色板

    /// 一个色名锚点。hex 只是 Lab 空间的锚点；category = 所属 11 类（色名与分类保持一致）；achromatic = 无彩色系。
    struct PaletteEntry {
        let name: String
        let hex: String
        let category: FabricColorCategory
        let achromatic: Bool
        init(_ name: String, _ hex: String, _ category: FabricColorCategory, achromatic: Bool = false) {
            self.name = name
            self.hex = hex
            self.category = category
            self.achromatic = achromatic
        }
    }

    /// 50 个常用中文布料色名
    static let palette: [PaletteEntry] = [
        PaletteEntry("白", "#FFFFFF", .white, achromatic: true), PaletteEntry("米白", "#F2EDE4", .white, achromatic: true),
        PaletteEntry("燕麦", "#D9C9A8", .white),
        PaletteEntry("浅灰", "#C8C8C8", .gray, achromatic: true), PaletteEntry("灰", "#8C8C8C", .gray, achromatic: true),
        PaletteEntry("深灰", "#4A4A4A", .gray, achromatic: true), PaletteEntry("黑", "#1E1E1E", .black, achromatic: true),
        PaletteEntry("红", "#C8322B", .red), PaletteEntry("酒红", "#7A1F2B", .red), PaletteEntry("玫红", "#E0115F", .red),
        PaletteEntry("豆沙", "#9A5F5F", .red),
        PaletteEntry("粉", "#F2A8C0", .pink), PaletteEntry("藕粉", "#D8A7B1", .pink), PaletteEntry("桃粉", "#F5A3A8", .pink),
        PaletteEntry("橙", "#F5822A", .orange), PaletteEntry("砖红", "#B5442A", .red),
        PaletteEntry("棕", "#8B5A2B", .brown), PaletteEntry("驼", "#B8946A", .brown), PaletteEntry("卡其", "#B7A26A", .brown),
        PaletteEntry("焦糖", "#A85E2A", .brown), PaletteEntry("咖啡", "#6B4226", .brown), PaletteEntry("深棕", "#4B2E1E", .brown),
        PaletteEntry("黄", "#F2C811", .yellow), PaletteEntry("姜黄", "#D9A21B", .yellow), PaletteEntry("鹅黄", "#F7E07A", .yellow),
        PaletteEntry("芥末", "#C9A227", .yellow), PaletteEntry("杏", "#F0C8A0", .yellow), PaletteEntry("橄榄", "#6B7A2A", .green),
        PaletteEntry("绿", "#3E8E41", .green), PaletteEntry("墨绿", "#1F4A2E", .green), PaletteEntry("草绿", "#6AB04C", .green),
        PaletteEntry("浅绿", "#A8D08D", .green), PaletteEntry("薄荷", "#98D7C2", .green), PaletteEntry("牛油果", "#7A8F3C", .green),
        PaletteEntry("军绿", "#5A5F3A", .green), PaletteEntry("灰绿", "#8A9A85", .green),
        PaletteEntry("青", "#1F9E9E", .blue), PaletteEntry("深青", "#1F5560", .blue), PaletteEntry("湖蓝", "#3AA6C9", .blue),
        PaletteEntry("蓝", "#2B5FA8", .blue), PaletteEntry("藏青", "#1F2F5C", .blue), PaletteEntry("浅蓝", "#8FB8E0", .blue),
        PaletteEntry("雾霾蓝", "#8DA7C0", .blue), PaletteEntry("灰蓝", "#6B7B8C", .blue), PaletteEntry("靛蓝", "#2E3A8C", .blue),
        PaletteEntry("紫", "#7B3FA0", .purple), PaletteEntry("薰衣草", "#B49AD4", .purple), PaletteEntry("丁香", "#C9A6D9", .purple),
        PaletteEntry("深紫", "#4A1F6B", .purple), PaletteEntry("灰紫", "#8E7C9A", .purple),
    ]

    private static let paletteLab: [(name: String, lab: Lab, category: FabricColorCategory, achromatic: Bool)] = palette.map { e in
        let rgb = ColorSpace.hexToRgb(e.hex)
        return (e.name, ColorSpace.rgbToLab(r: rgb.r, g: rgb.g, b: rgb.b), e.category, e.achromatic)
    }

    /// Lab 最近邻色名；距离 = wL·ΔL² + Δa² + Δb²（wL > 1 让明度更像的那个胜出）。
    /// 彩度 ≥ 12 的颜色只在有彩色名里找（避免深青 / 墨绿被叫成「深灰」），彩度 < 5 的只在无彩色名里找。
    static func nearestName(_ lab: Lab, weight wL: Float) -> (name: String, category: FabricColorCategory) {
        let c = lab.chroma
        let chromaticOnly = c >= 12
        let achromaticOnly = c < 5
        var best = paletteLab[0]
        var bestD = Float.greatestFiniteMagnitude
        for e in paletteLab {
            if chromaticOnly, e.achromatic { continue }
            if achromaticOnly, !e.achromatic { continue }
            let dL = lab.L - e.lab.L, da = lab.a - e.lab.a, db = lab.b - e.lab.b
            let d = wL * dL * dL + da * da + db * db
            if d < bestD { bestD = d; best = e }
        }
        return (best.name, best.category)
    }
}

// MARK: - sRGB ↔ CIELAB（D65）

enum ColorSpace {
    static func srgbToLinear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func linearToSrgb(_ c: Float) -> Float {
        c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    private static let eps: Float = 216.0 / 24389.0
    private static let kappa: Float = 24389.0 / 27.0
    private static let Xn: Float = 0.95047, Yn: Float = 1.0, Zn: Float = 1.08883

    private static func f(_ t: Float) -> Float { t > eps ? cbrt(t) : (kappa * t + 16) / 116 }
    private static func finv(_ t: Float) -> Float { t > 6.0 / 29.0 ? t * t * t : (116 * t - 16) / kappa }

    /// sRGB（0~1，非线性）→ Lab
    static func rgbToLab(r: Float, g: Float, b: Float) -> ColorAnalyzer.Lab {
        let R = srgbToLinear(r), G = srgbToLinear(g), B = srgbToLinear(b)
        let X = (0.4124564 * R + 0.3575761 * G + 0.1804375 * B) / Xn
        let Y = (0.2126729 * R + 0.7151522 * G + 0.0721750 * B) / Yn
        let Z = (0.0193339 * R + 0.1191920 * G + 0.9503041 * B) / Zn
        let fx = f(X), fy = f(Y), fz = f(Z)
        return ColorAnalyzer.Lab(L: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    /// Lab → sRGB（0~1，越界的分量截断）
    static func labToRgb(_ lab: ColorAnalyzer.Lab) -> (r: Float, g: Float, b: Float) {
        let fy = (lab.L + 16) / 116
        let fx = fy + lab.a / 500
        let fz = fy - lab.b / 200
        let X = finv(fx) * Xn, Y = finv(fy) * Yn, Z = finv(fz) * Zn
        let R = 3.2404542 * X - 1.5371385 * Y - 0.4985314 * Z
        let G = -0.9692660 * X + 1.8760108 * Y + 0.0415560 * Z
        let B = 0.0556434 * X - 0.2040259 * Y + 1.0572252 * Z
        return (clamp(linearToSrgb(R)), clamp(linearToSrgb(G)), clamp(linearToSrgb(B)))
    }

    private static func clamp(_ v: Float) -> Float { min(1, max(0, v)) }

    /// "#RRGGBB" → 0~1
    static func hexToRgb(_ hex: String) -> (r: Float, g: Float, b: Float) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt64(s, radix: 16) else { return (0, 0, 0) }
        return (Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255)
    }

    /// 0~1 → "#RRGGBB"（大写）
    static func hex(r: Float, g: Float, b: Float) -> String {
        func q(_ v: Float) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", q(r), q(g), q(b))
    }
}

#if canImport(UIKit)
import UIKit

extension ColorAnalyzer {
    /// UIImage 便捷接口（方向需已摆正）
    static func analyze(_ image: UIImage, options: Options = Options()) -> ColorAnalysis? {
        guard let cg = image.cgImage else { return nil }
        return analyze(cg, options: options)
    }
}
#endif
