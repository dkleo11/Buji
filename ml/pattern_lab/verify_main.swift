import Foundation
import CoreGraphics
import ImageIO

// verify_main.swift — 验证工具主流程（与 verify_swift.swift 的 CLI / Metrics / montage 一起编译成 verify_swift，见 build_verify.sh）。
// 输出：零样本 S0 / S1 / 平均 的 top-1 / top-3，校准后 top-1 / top-3（URL 路径 = 与 Python 实验完全一致的路径；
// CGImage→512 路径 = App 内实际走的路径），各类别准确率、混淆矩阵、单张平均耗时；另出 solid 纯色布料的颜色报告与拼图。

@main
enum VerifyMain {
    static func main() {
        let cli = CLI(Array(CommandLine.arguments.dropFirst()))
        let fm = FileManager.default
        let classes = PatternPrototypes.classNames
        let dataset = URL(fileURLWithPath: cli.get("dataset"))
        let limit = Int(cli.get("limit")) ?? 0

        PatternRecognizer.setModelURLs(s0: URL(fileURLWithPath: cli.get("s0")), s1: URL(fileURLWithPath: cli.get("s1")))
        if cli.args["selftest"] != nil {
            SelfTest.run()
            return
        }
        guard PatternRecognizer.isAvailable else { print("ERROR: models failed to load"); exit(1) }
        let m = PatternRecognizer.models
        print("S0 loaded: \(m.s0 != nil)   S1 loaded: \(m.s1 != nil)")
        // 文件列表（与 clip_lab images 相同的排序：类别目录 sorted，目录内 sorted）
        var items: [(label: Int, cls: String, file: String, url: URL)] = []
        var classCounts = [Int](repeating: 0, count: 7)
        for (ci, cls) in classes.enumerated() {
            let dir = dataset.appendingPathComponent(cls)
            let files = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { ["jpg", "jpeg", "png"].contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted()
            for f in files where limit <= 0 || classCounts[ci] < limit {
                items.append((ci, cls, f, dir.appendingPathComponent(f)))
                classCounts[ci] += 1
            }
        }
        let countsDesc = zip(classes, classCounts).map { "\($0)=\($1)" }.joined(separator: " ")
        print("dataset: \(items.count) images  \(countsDesc)")
        guard !items.isEmpty else { print("ERROR: no images under \(dataset.path)"); exit(1) }

        // --variants：比较 App 路径不同预缩放尺寸对准确率 / 耗时的影响（都是校准后结果）
        if cli.args["variants"] != nil {
            if let first = items.first { _ = PatternRecognizer.recognize(url: first.url) }
            let sides = [0, 384, 512, 768, 1024]
            var met = [Metrics](repeating: Metrics(), count: sides.count + 1)
            var urlMet = Metrics()
            for it in items {
                if let r = PatternRecognizer.recognize(url: it.url) { urlMet.add(label: it.label, ranked: r.candidates, ms: r.elapsedMs) }
                guard let cg = ColorAnalyzer.decode(it.url, maxPixel: 1200) else { continue }
                for (i, side) in sides.enumerated() {
                    let r = PatternRecognizer.recognize(cgImage: cg, maxSide: side)
                    if let r { met[i].add(label: it.label, ranked: r.candidates, ms: r.elapsedMs) }
                }
            }
            var out: [String] = []
            out.append(urlMet.line("url (Vision reads file)", withMs: true))
            for (i, side) in sides.enumerated() {
                out.append(met[i].line("cgImage 1200px, pre-scale \(side == 0 ? "none" : String(side))", withMs: true))
            }
            let report = out.joined(separator: "\n")
            print(report)
            if !cli.get("out").isEmpty { try? report.write(toFile: cli.get("out"), atomically: true, encoding: .utf8) }
            return
        }

        var urlS0 = Metrics(), urlS1 = Metrics(), urlEns = Metrics(), urlCal = Metrics()
        var cgEns = Metrics(), cgCal = Metrics()
        var urlMs = 0.0
        var mismatches = 0   // url 路径 vs cgImage(512) 路径 top-1 不一致数

        // 预热（模型首次推理包含编译 / 内存分配，不计入耗时）
        if let first = items.first {
            _ = PatternRecognizer.recognize(url: first.url)
            _ = ColorAnalyzer.analyze(url: first.url)
        }

        for it in items {
            // A. URL 路径（与实验脚本完全一致：Vision 读文件 + centerCrop）
            let t0 = DispatchTime.now()
            let e = PatternRecognizer.embed(url: it.url)
            let sc = PatternRecognizer.scores(e)
            urlMs += elapsedMs(t0)
            if let s0 = sc.s0 { urlS0.add(label: it.label, ranked: PatternRecognizer.rank(PatternRecognizer.softmax(s0))) }
            if let s1 = sc.s1 { urlS1.add(label: it.label, ranked: PatternRecognizer.rank(PatternRecognizer.softmax(s1))) }
            urlEns.add(label: it.label, ranked: PatternRecognizer.rank(PatternRecognizer.softmax(sc.ensemble.map { $0 * 10 })))
            let rc = PatternRecognizer.recognition(from: sc)
            urlCal.add(label: it.label, ranked: rc.candidates)

            // B. App 路径：CGImage → 缩到 512 → centerCrop
            if let cg = ColorAnalyzer.decode(it.url, maxPixel: 1200) {
                let r = PatternRecognizer.recognize(cgImage: cg)
                let scB = PatternRecognizer.scores(PatternRecognizer.embed(cgImage: cg))
                cgEns.add(label: it.label, ranked: PatternRecognizer.rank(PatternRecognizer.softmax(scB.ensemble.map { $0 * 10 })))
                if let r { cgCal.add(label: it.label, ranked: r.candidates, ms: r.elapsedMs) }
                if rc.top?.pattern != r?.top?.pattern { mismatches += 1 }
            } else {
                print("WARN: decode failed \(it.file)")
            }
        }

        var lines: [String] = []
        lines.append("Swift verify — \(items.count) images (\(countsDesc))")
        lines.append("")
        lines.append(urlS0.line("S0 zero-shot (url)", withMs: false))
        lines.append(urlS1.line("S1 zero-shot (url)", withMs: false))
        lines.append(urlEns.line("S0+S1 avg zero-shot (url)", withMs: false))
        lines.append(urlCal.line("S0+S1 calibrated (url)", withMs: false))
        lines.append(cgEns.line("S0+S1 avg zero-shot (cgImage->512)", withMs: false))
        lines.append(cgCal.line("S0+S1 calibrated (cgImage->512, App path)", withMs: true))
        lines.append(String(format: "embed(url) both models: avg %.1f ms/img", urlMs / Double(items.count)))
        lines.append("top-1 mismatches url vs cgImage(512): \(mismatches)/\(items.count)")
        lines.append("")
        lines.append("per-class accuracy (calibrated, url):        " + urlCal.perClassLine(classes, counts: classCounts))
        lines.append("per-class accuracy (calibrated, App path):   " + cgCal.perClassLine(classes, counts: classCounts))
        lines.append("per-class accuracy (S0+S1 avg zero-shot):    " + urlEns.perClassLine(classes, counts: classCounts))
        lines.append("")
        lines.append(contentsOf: urlCal.confusionMatrix(classes))
        let report = lines.joined(separator: "\n")
        print(report)
        if !cli.get("out").isEmpty {
            try? report.write(toFile: cli.get("out"), atomically: true, encoding: .utf8)
            print("\nwrote \(cli.get("out"))")
        }

        // MARK: 颜色：solid 出报告 + 全部图片统计掩膜成功率
        guard !cli.get("color").isEmpty else { return }
        var colorLines: [String] = []
        var maskUsed = 0, colorMs = 0.0, colorN = 0
        var solidEntries: [(image: CGImage, primary: String, secondary: String?)] = []
        var patternedEntries: [(image: CGImage, primary: String, secondary: String?)] = []
        var perClassPatterned = [Int](repeating: 0, count: 7)
        colorLines.append("file\thex\tname\tcategory\tsecondary\tmask\tfg%\tms")
        for it in items {
            guard let cg = ColorAnalyzer.decode(it.url, maxPixel: 1200) else { continue }
            guard let c = ColorAnalyzer.analyze(cg) else { colorLines.append("\(it.cls)/\(it.file)\tFAIL"); continue }
            colorN += 1
            colorMs += c.elapsedMs
            if c.usedForegroundMask { maskUsed += 1 }
            let sec = c.secondary.map { "\($0.name) \($0.hex) \(Int($0.ratio * 100))%" } ?? "-"
            colorLines.append(String(format: "%@/%@\t%@\t%@\t%@\t%@\t%@\t%.0f\t%.0f", it.cls, it.file, c.hex, c.colorName, c.category.rawValue, sec, c.usedForegroundMask ? "mask" : "center", c.foregroundRatio * 100, c.elapsedMs))
            if it.cls == "solid" {
                solidEntries.append((cg, c.hex, c.secondary?.hex))
            } else if perClassPatterned[it.label] < 4 {
                perClassPatterned[it.label] += 1
                patternedEntries.append((cg, c.hex, c.secondary?.hex))
            }
        }
        colorLines.append("")
        let maskPct = colorN > 0 ? Double(maskUsed) / Double(colorN) * 100 : 0
        let avgMs = colorN > 0 ? colorMs / Double(colorN) : 0
        colorLines.append(String(format: "images analyzed: %d   foreground mask used: %d (%.1f%%)   avg %.1f ms/img", colorN, maskUsed, maskPct, avgMs))
        let solidLines = colorLines.filter { $0.hasPrefix("solid/") }
        let solidMask = solidLines.filter { $0.contains("\tmask\t") }.count
        let solidPct = solidLines.isEmpty ? 0 : Double(solidMask) / Double(solidLines.count) * 100
        colorLines.append(String(format: "solid: %d images, mask used %d (%.1f%%)", solidLines.count, solidMask, solidPct))
        let text = colorLines.joined(separator: "\n")
        try? text.write(toFile: cli.get("color"), atomically: true, encoding: .utf8)
        print("\n" + colorLines.suffix(2).joined(separator: "\n"))
        print("wrote \(cli.get("color"))")

        if !cli.get("montage").isEmpty, !solidEntries.isEmpty {
            montage(solidEntries, cols: 6, out: URL(fileURLWithPath: cli.get("montage")))
        }
        if !cli.get("montage2").isEmpty, !patternedEntries.isEmpty {
            montage(patternedEntries, cols: 6, out: URL(fileURLWithPath: cli.get("montage2")))
        }
    }
}
