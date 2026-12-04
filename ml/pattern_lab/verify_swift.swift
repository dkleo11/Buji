import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// verify_swift.swift — macOS 命令行验证工具的辅助部分（参数解析、指标统计、人工抽查拼图）。
// 主流程在 verify_main.swift；与 App 内的 PatternRecognizer / PatternPrototypes / PatternCalibrator /
// ColorAnalyzer / CGImageUtils 原样一起编译（build_verify.sh），在真实布料测试集上跑出准确率。
//
// 用法:
//   verify_swift --dataset <fabric_clean> --s0 <s0.mlpackage> --s1 <s1.mlpackage>
//                --out <report.txt> --color <color_report.txt> --montage <solid.png> --montage2 <patterned.png>
//                [--limit N]   (每类最多 N 张，快速冒烟)

struct CLI {
    var args: [String: String] = [:]
    init(_ raw: [String]) {
        var i = 0
        while i < raw.count {
            let a = raw[i]
            if a.hasPrefix("--") {
                let key = String(a.dropFirst(2))
                if i + 1 < raw.count, !raw[i + 1].hasPrefix("--") { args[key] = raw[i + 1]; i += 2; continue }
                args[key] = "1"; i += 1
            } else { i += 1 }
        }
    }
    func get(_ k: String) -> String { args[k] ?? "" }
}

// MARK: - 指标

struct Metrics {
    var n = 0, top1 = 0, top3 = 0
    var perClassCorrect = [Int](repeating: 0, count: 7)
    var confusion = [[Int]](repeating: [Int](repeating: 0, count: 7), count: 7)
    var msSum = 0.0

    mutating func add(label: Int, ranked: [PatternCandidate], ms: Double = 0) {
        n += 1
        msSum += ms
        let order = ranked.map { PatternPrototypes.classes.firstIndex(of: $0.pattern) ?? -1 }
        if order.first == label { top1 += 1; perClassCorrect[label] += 1 }
        if order.prefix(3).contains(label) { top3 += 1 }
        if let p = order.first, p >= 0 { confusion[label][p] += 1 }
    }

    func line(_ name: String, withMs: Bool) -> String {
        let t1 = n > 0 ? Double(top1) / Double(n) * 100 : 0
        let t3 = n > 0 ? Double(top3) / Double(n) * 100 : 0
        var s = name.padding(toLength: 40, withPad: " ", startingAt: 0)
        s += String(format: "top-1 %5.1f%%   top-3 %5.1f%%   (n=%d)", t1, t3, n)
        if withMs, n > 0 { s += String(format: "   avg %6.1f ms/img", msSum / Double(n)) }
        return s
    }

    func perClassLine(_ classes: [String], counts: [Int]) -> String {
        var parts: [String] = []
        for i in 0..<7 {
            let acc = counts[i] > 0 ? Double(perClassCorrect[i]) / Double(counts[i]) * 100 : 0
            parts.append(String(format: "%@ %.1f%%", classes[i], acc))
        }
        return parts.joined(separator: "   ")
    }

    func confusionMatrix(_ classes: [String]) -> [String] {
        var out = ["confusion (rows = true, cols = predicted)"]
        var header = "            "
        for c in classes { header += c.padding(toLength: 7, withPad: " ", startingAt: 0) }
        out.append(header)
        for i in 0..<7 {
            var row = classes[i].padding(toLength: 10, withPad: " ", startingAt: 0) + "  "
            for j in 0..<7 { row += String(format: "%7d", confusion[i][j]) }
            out.append(row)
        }
        return out
    }
}

// MARK: - 拼图（图片 + 主色 / 辅色色块），供人工抽查

func montage(_ entries: [(image: CGImage, primary: String, secondary: String?)], cols: Int, out: URL) {
    let cw = 220, ch = 140
    let rows = Int(ceil(Double(entries.count) / Double(cols)))
    guard let ctx = CGContext(
        data: nil, width: cols * cw, height: rows * ch, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { print("montage: ctx failed"); return }
    ctx.setFillColor(CGColor(red: 0.15, green: 0.15, blue: 0.15, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: cols * cw, height: rows * ch))
    ctx.interpolationQuality = .high
    for (i, e) in entries.enumerated() {
        // 行 0 在顶部 → CoreGraphics y 轴向上，翻转行号
        let col = i % cols, row = rows - 1 - i / cols
        let ox = CGFloat(col * cw), oy = CGFloat(row * ch)
        // 缩略图 aspect-fill 到 140×140
        let iw = CGFloat(e.image.width), ih = CGFloat(e.image.height)
        guard iw > 0, ih > 0 else { continue }
        let s = max(140 / iw, 140 / ih)
        let dw = iw * s, dh = ih * s
        ctx.saveGState()
        ctx.clip(to: CGRect(x: ox, y: oy, width: 140, height: 140))
        ctx.draw(e.image, in: CGRect(x: ox + (140 - dw) / 2, y: oy + (140 - dh) / 2, width: dw, height: dh))
        ctx.restoreGState()
        // 色块：主色 | 辅色（没有辅色时画黑底 + 白框占位）
        let swatches = [e.primary, e.secondary ?? "#000000"]
        for (k, hex) in swatches.enumerated() {
            let rgb = ColorSpace.hexToRgb(hex)
            ctx.setFillColor(CGColor(red: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1))
            ctx.fill(CGRect(x: ox + CGFloat(144 + k * 40), y: oy, width: 36, height: 140))
            if k == 1, e.secondary == nil {
                ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.8))
                ctx.setLineWidth(2)
                ctx.stroke(CGRect(x: ox + 145, y: oy + 1, width: 34, height: 138))
            }
        }
    }
    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { print("montage: make failed"); return }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    print("wrote montage \(out.path) (\(entries.count) images)")
}

// MARK: - 自检：Lab 转换 + 色名调色板

enum SelfTest {
    static func run() {
        // 已知值：sRGB 红 → L 53.24 a 80.09 b 67.20；白 → 100 0 0；黑 → 0 0 0
        for (name, r, g, b) in [("red", Float(1), Float(0), Float(0)), ("white", Float(1), Float(1), Float(1)), ("black", Float(0), Float(0), Float(0)), ("#8B5A2B", Float(0x8B) / 255, Float(0x5A) / 255, Float(0x2B) / 255)] {
            let lab = ColorSpace.rgbToLab(r: r, g: g, b: b)
            let back = ColorSpace.labToRgb(lab)
            print(String(format: "%@  L=%.2f a=%.2f b=%.2f  -> back %@", name, lab.L, lab.a, lab.b, ColorSpace.hex(r: back.r, g: back.g, b: back.b)))
        }
        print("palette (Lab):")
        for e in ColorAnalyzer.palette {
            let rgb = ColorSpace.hexToRgb(e.hex)
            let lab = ColorSpace.rgbToLab(r: rgb.r, g: rgb.g, b: rgb.b)
            print(String(format: "  %@%@  L=%5.1f a=%6.1f b=%6.1f  C=%5.1f  %@", e.name.padding(toLength: 6, withPad: " ", startingAt: 0), e.hex, lab.L, lab.a, lab.b, lab.chroma, e.category.rawValue))
        }
        print("nearest names for test colors:")
        for hex in ["#20636C", "#D7240C", "#B0B0B1", "#E8D5B0", "#DCDCDC", "#1E1E1E", "#F5C9A0", "#F06AA8", "#C8322B", "#1F2F5C", "#B8946A"] {
            let rgb = ColorSpace.hexToRgb(hex)
            let lab = ColorSpace.rgbToLab(r: rgb.r, g: rgb.g, b: rgb.b)
            let n = ColorAnalyzer.nearestName(lab, weight: 1.3)
            print("  \(hex)  L=\(String(format: "%.1f", lab.L)) C=\(String(format: "%.1f", lab.chroma))  -> \(n.name) (\(n.category.rawValue))")
        }
        // 类别覆盖
        let cats = Set(ColorAnalyzer.palette.map(\.category))
        print("categories covered: \(cats.count)/11  missing: \(FabricColorCategory.allCases.filter { !cats.contains($0) }.map(\.rawValue))")
    }
}
