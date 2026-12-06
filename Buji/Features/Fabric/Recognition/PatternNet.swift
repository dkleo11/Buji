import Foundation
import CoreML
import Vision

/// 微调后的花纹分类器：一个 Core ML 模型直接吃图吐 7 类概率（ImageType 输入 + ClassifierConfig 输出）。
///
/// 与 `PatternRecognizer`（MobileCLIP 零样本 + 校准器）的区别：编码器和分类头是一起在布料数据上训练的，
/// 不依赖文本原型。加载失败 / 不在包里时返回 nil，调用方退回 PatternRecognizer，再退回系统分类器。
///
/// 模型由 ml/train/train.py（微调）+ ml/train/export_coreml.py（导出）生成，类名顺序 = FabricPattern 的 7 个可识别值。
enum PatternNet {
    static let modelName = "FabricPatternNet"
    /// 送入模型前的最长边（之后 Vision .centerCrop 到模型输入尺寸）
    static let inputMaxSide = 512

    private static let lock = NSLock()
    private static var loaded: VNCoreMLModel?
    private static var overrideURL: URL?

    /// 命令行验证工具用：直接指向 .mlpackage（会先 MLModel.compileModel）
    static func setModelURL(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        overrideURL = url
        loaded = nil
    }

    /// 模型按需下载完成后调用：清缓存，下次加载走新位置
    static func invalidateCache() {
        lock.lock()
        loaded = nil
        lock.unlock()
    }

    /// 整个进程只加载一次；不在包里 / 编译失败都返回 nil
    static var model: VNCoreMLModel? {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        let url: URL?
        if let o = overrideURL {
            url = o
        } else {
            url = ModelStore.installedModelURL(named: modelName)
                ?? Bundle.main.url(forResource: modelName, withExtension: "mlmodelc")
                ?? Bundle.main.url(forResource: modelName, withExtension: "mlpackage")
        }
        var compiled = url
        if let url, url.pathExtension == "mlpackage" {
            guard let c = try? MLModel.compileModel(at: url) else { return nil }
            compiled = c
        }
        guard let compiled else { return nil }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        guard let ml = try? MLModel(contentsOf: compiled, configuration: cfg),
              let vn = try? VNCoreMLModel(for: ml) else { return nil }
        loaded = vn
        return vn
    }

    static var isAvailable: Bool { model != nil }

    /// 7 类概率（顺序 = PatternPrototypes.classes）；模型不可用或输出格式不对返回 nil
    static func probabilities(cgImage: CGImage, maxSide: Int = inputMaxSide) -> [Double]? {
        guard let m = model else { return nil }
        let small = cgImage.downscaled(maxSide: maxSide)
        return probabilities(VNImageRequestHandler(cgImage: small, orientation: .up, options: [:]), model: m)
    }

    /// 文件入口（评估工具用；Vision 自己处理 EXIF 方向）
    static func probabilities(url: URL) -> [Double]? {
        guard let m = model else { return nil }
        return probabilities(VNImageRequestHandler(url: url, options: [:]), model: m)
    }

    private static func probabilities(_ handler: VNImageRequestHandler, model: VNCoreMLModel) -> [Double]? {
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .centerCrop
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        // ClassifierConfig 输出：featureValue 是 [类名: 概率] 字典，键 = 导出时给的中文类名
        guard let obs = request.results?.first as? VNCoreMLFeatureValueObservation,
              let dict = obs.featureValue.dictionaryValue as? [String: NSNumber] else { return nil }
        // 7 类概率，顺序 = PatternPrototypes.classes；模型输出里缺了任何一类都说明类名和代码对不上
        let probs: [Double] = PatternPrototypes.classes.map { dict[$0.rawValue]?.doubleValue ?? 0 }
        // 类名对不上时当作不可用（返回 nil 走下一级），而不是给出一份缺类、全 0 的错误结果
        guard PatternPrototypes.classes.allSatisfy({ dict[$0.rawValue] != nil }),
              probs.allSatisfy({ $0 >= 0 && $0.isFinite }) else { return nil }
        return probs
    }

    static func recognition(from probs: [Double], elapsedMs: Double = 0) -> PatternRecognition {
        PatternRecognition(candidates: PatternRecognizer.rank(probs), calibrated: true, elapsedMs: elapsedMs)
    }

    /// App 内主入口：CGImage（已摆正方向）→ 花纹排序。模型不可用返回 nil。
    static func recognize(cgImage: CGImage, maxSide: Int = inputMaxSide) -> PatternRecognition? {
        let t0 = DispatchTime.now()
        guard let p = probabilities(cgImage: cgImage, maxSide: maxSide) else { return nil }
        return recognition(from: p, elapsedMs: elapsedMs(t0))
    }

    static func recognize(url: URL) -> PatternRecognition? {
        let t0 = DispatchTime.now()
        guard let p = probabilities(url: url) else { return nil }
        return recognition(from: p, elapsedMs: elapsedMs(t0))
    }

    private static func elapsedMs(_ t0: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e6
    }
}
