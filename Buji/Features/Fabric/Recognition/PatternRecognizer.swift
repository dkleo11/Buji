import Foundation
import CoreML
import Vision

// MARK: - 结果类型

/// 一个候选花纹及其概率
struct PatternCandidate: Sendable, Identifiable {
    let pattern: FabricPattern
    let probability: Double
    var id: String { pattern.rawValue }
}

/// 一次花纹识别结果
struct PatternRecognition: Sendable {
    /// 全部 7 类候选，按概率从高到低
    let candidates: [PatternCandidate]
    /// true = 走了 S0+S1 校准器；false = 只有一个模型可用，退回零样本
    let calibrated: Bool
    let elapsedMs: Double

    var top: PatternCandidate? { candidates.first }
    var top3: [PatternCandidate] { Array(candidates.prefix(3)) }
    /// [(花纹, 概率)] 按概率降序
    var ranking: [(FabricPattern, Double)] { candidates.map { ($0.pattern, $0.probability) } }
}

// MARK: - 识别器

/// MobileCLIP（S0 + S1）零样本花纹识别 + 多项逻辑回归校准。
///
/// 流程：图缩到最长边 512 → 两个图像编码器各出一个 512 维向量（VNCoreMLRequest .centerCrop，与实验一致）
/// → L2 归一化 → 与 7 类文本原型算余弦 → 拼成 14 维 ×100 → 校准器 softmax → 按概率排序。
///
/// 核心只依赖 Foundation / CoreML / Vision：纯静态方法，可在任意线程同步调用（MLModel 线程安全，模型懒加载一次）。
/// 两个 mlpackage 任一加载失败就降级：只有一个 → 零样本；都失败 → 返回 nil（调用方走兜底逻辑）。
enum PatternRecognizer {
    static let modelNames = (s0: "MobileClipS0Image", s1: "MobileClipS1Image")
    /// 送入编码器前的最长边
    static let inputMaxSide = 512

    /// 归一化后的图像向量（加载失败的那个模型为 nil）
    struct Embeddings {
        var s0: [Float]?
        var s1: [Float]?
    }

    /// 中间分数（7 维，顺序 = PatternPrototypes.classes）
    struct Scores {
        /// S0 与 7 个原型的余弦 × PatternCalibrator.scale
        var s0: [Double]?
        var s1: [Double]?
        /// 零样本集成分数：s0/‖s0‖ + s1/‖s1‖（只有一个模型时就是它自己归一化）
        var ensemble: [Double]
        /// 校准器 softmax 概率；模型不全时为 nil
        var calibrated: [Double]?
    }

    // MARK: 模型加载（懒加载、线程安全、失败降级）

    private static let lock = NSLock()
    private static var loaded: (s0: VNCoreMLModel?, s1: VNCoreMLModel?)?
    private static var overrideURLs: (s0: URL, s1: URL)?

    /// 命令行验证工具用：直接指向 .mlpackage（会先 MLModel.compileModel）。App 内默认从 Bundle 找 .mlmodelc。
    static func setModelURLs(s0: URL, s1: URL) {
        lock.lock()
        defer { lock.unlock() }
        overrideURLs = (s0, s1)
        loaded = nil
    }

    /// 两个图像编码器；整个进程只加载一次
    static var models: (s0: VNCoreMLModel?, s1: VNCoreMLModel?) {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        let urls: (URL?, URL?)
        if let o = overrideURLs {
            urls = (o.s0, o.s1)
        } else {
            urls = (
                ModelStore.installedModelURL(named: modelNames.s0)
                    ?? Bundle.main.url(forResource: modelNames.s0, withExtension: "mlmodelc"),
                ModelStore.installedModelURL(named: modelNames.s1)
                    ?? Bundle.main.url(forResource: modelNames.s1, withExtension: "mlmodelc")
            )
        }
        let pair = (load(urls.0), load(urls.1))
        loaded = pair
        return pair
    }

    /// 模型按需下载完成后调用：清缓存，下次加载走新位置
    static func invalidateCache() {
        lock.lock()
        loaded = nil
        lock.unlock()
    }

    /// 至少一个模型可用
    static var isAvailable: Bool {
        let m = models
        return m.s0 != nil || m.s1 != nil
    }

    private static func load(_ url: URL?) -> VNCoreMLModel? {
        guard let url else { return nil }
        var compiled = url
        if url.pathExtension == "mlpackage" {
            guard let c = try? MLModel.compileModel(at: url) else { return nil }
            compiled = c
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        guard let model = try? MLModel(contentsOf: compiled, configuration: cfg),
              let vn = try? VNCoreMLModel(for: model) else { return nil }
        return vn
    }

    // MARK: 向量

    /// CGImage → 两个编码器的归一化向量（先缩到 maxSide，再 centerCrop 到 256）
    static func embed(cgImage: CGImage, maxSide: Int = inputMaxSide) -> Embeddings {
        let small = cgImage.downscaled(maxSide: maxSide)
        let m = models
        return Embeddings(
            s0: embed(m.s0, handler: VNImageRequestHandler(cgImage: small, orientation: .up, options: [:])),
            s1: embed(m.s1, handler: VNImageRequestHandler(cgImage: small, orientation: .up, options: [:]))
        )
    }

    /// 文件 → 向量（Vision 自己读文件并处理 EXIF 方向；与实验脚本 clip_lab.swift 的路径一致）
    static func embed(url: URL) -> Embeddings {
        let m = models
        return Embeddings(
            s0: embed(m.s0, handler: VNImageRequestHandler(url: url, options: [:])),
            s1: embed(m.s1, handler: VNImageRequestHandler(url: url, options: [:]))
        )
    }

    private static func embed(_ model: VNCoreMLModel?, handler: VNImageRequestHandler) -> [Float]? {
        guard let model else { return nil }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .centerCrop
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let obs = request.results?.first as? VNCoreMLFeatureValueObservation,
              let arr = obs.featureValue.multiArrayValue else { return nil }
        return normalized(floats(arr))
    }

    static func normalized(_ v: [Float]) -> [Float] {
        var n: Double = 0
        for x in v { n += Double(x) * Double(x) }
        guard n > 0 else { return v }
        let inv = Float(1 / n.squareRoot())
        return v.map { $0 * inv }
    }

    private static func floats(_ arr: MLMultiArray) -> [Float] {
        let n = arr.count
        if arr.dataType == .float32, arr.shape.count == 2, arr.shape[0].intValue == 1,
           arr.strides[1].intValue == 1, n == arr.shape[1].intValue {
            let p = arr.dataPointer.assumingMemoryBound(to: Float.self)
            return Array(UnsafeBufferPointer(start: p, count: n))
        }
        var out = [Float]()
        out.reserveCapacity(n)
        for i in 0..<n { out.append(Float(truncating: arr[i])) }
        return out
    }

    // MARK: 分数

    /// 余弦（两边都已归一化时即点积），Double 累加避免精度损失
    static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        let n = min(a.count, b.count)
        var s: Double = 0
        for i in 0..<n { s += Double(a[i]) * Double(b[i]) }
        return s
    }

    static func scores(_ e: Embeddings) -> Scores {
        let scale = PatternCalibrator.scale
        var s0: [Double]?, s1: [Double]?
        if let v = e.s0 { s0 = PatternPrototypes.s0.map { cosine(v, $0) * scale } }
        if let v = e.s1 { s1 = PatternPrototypes.s1.map { cosine(v, $0) * scale } }

        var ensemble: [Double]
        switch (s0, s1) {
        case let (a?, b?): ensemble = zip(unitNorm(a), unitNorm(b)).map(+)
        case let (a?, nil): ensemble = unitNorm(a)
        case let (nil, b?): ensemble = unitNorm(b)
        default: ensemble = []
        }

        var calibrated: [Double]?
        if let a = s0, let b = s1 {
            calibrated = softmax(calibrationLogits(a + b))
        }
        return Scores(s0: s0, s1: s1, ensemble: ensemble, calibrated: calibrated)
    }

    /// 14 维特征 → 7 个 logit
    static func calibrationLogits(_ x: [Double]) -> [Double] {
        let k = min(x.count, PatternCalibrator.featureCount)
        return (0..<PatternPrototypes.classes.count).map { c in
            var s = PatternCalibrator.intercept[c]
            let row = PatternCalibrator.coef[c]
            for i in 0..<k { s += row[i] * x[i] }
            return s
        }
    }

    private static func unitNorm(_ v: [Double]) -> [Double] {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard n > 0 else { return v }
        return v.map { $0 / n }
    }

    static func softmax(_ z: [Double]) -> [Double] {
        guard let mx = z.max() else { return [] }
        let e = z.map { exp($0 - mx) }
        let s = e.reduce(0, +)
        guard s > 0 else { return z.map { _ in 0 } }
        return e.map { $0 / s }
    }

    /// 概率向量（7 维）→ 按概率降序的候选；概率相同时按下标，保证稳定。
    /// 非有限概率（NaN / ±Inf，例如降级模型吐出的坏分数）一律视为最低并排在有限概率之后：
    /// 旧比较器遇到 NaN 时 `!=` 为真而 `>` 为假，是「既不在前也不在后」，破坏严格弱序，
    /// Swift 排序会因此几乎不交换元素 —— top-1 可能停在某个 NaN 候选上，而不是真正的最高分。
    static func rank(_ probs: [Double]) -> [PatternCandidate] {
        probs.enumerated()
            .filter { $0.offset < PatternPrototypes.classes.count }
            .map { (i: $0.offset, c: PatternCandidate(pattern: PatternPrototypes.classes[$0.offset], probability: $0.element)) }
            .sorted {
                let a = $0.c.probability, b = $1.c.probability
                let aFinite = a.isFinite, bFinite = b.isFinite
                if aFinite != bFinite { return aFinite }
                if aFinite, a != b { return a > b }
                return $0.i < $1.i
            }
            .map(\.c)
    }

    /// 分数 → 最终排序结果（有校准器用校准器；否则零样本，温度 10 的 softmax 仅作展示）
    static func recognition(from sc: Scores, elapsedMs: Double = 0) -> PatternRecognition {
        if let p = sc.calibrated {
            return PatternRecognition(candidates: rank(p), calibrated: true, elapsedMs: elapsedMs)
        }
        let zs = softmax(sc.ensemble.map { $0 * 10 })
        return PatternRecognition(candidates: rank(zs), calibrated: false, elapsedMs: elapsedMs)
    }

    // MARK: 识别入口

    /// App 内主入口：CGImage（已摆正方向）→ 花纹排序。两个模型都不可用时返回 nil。
    static func recognize(cgImage: CGImage, maxSide: Int = inputMaxSide) -> PatternRecognition? {
        guard isAvailable else { return nil }
        let t0 = DispatchTime.now()
        let e = embed(cgImage: cgImage, maxSide: maxSide)
        guard e.s0 != nil || e.s1 != nil else { return nil }
        return recognition(from: scores(e), elapsedMs: elapsedMs(t0))
    }

    /// 文件入口（评估工具用）
    static func recognize(url: URL) -> PatternRecognition? {
        guard isAvailable else { return nil }
        let t0 = DispatchTime.now()
        let e = embed(url: url)
        guard e.s0 != nil || e.s1 != nil else { return nil }
        return recognition(from: scores(e), elapsedMs: elapsedMs(t0))
    }
}

#if canImport(UIKit)
import UIKit

extension PatternRecognizer {
    /// UIImage 便捷接口：要求方向已摆正（.up），否则先经 ImageStore.downscaled / normalized 处理
    static func recognize(_ image: UIImage) -> PatternRecognition? {
        guard let cg = image.cgImage else { return nil }
        return recognize(cgImage: cg)
    }
}
#endif
