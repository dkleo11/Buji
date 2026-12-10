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

    /// 模型缓存状态机：锁只保护「指针 / 失败标记 / 代际」，真实的 MLModel 加载在锁外进行。
    /// 旧实现把 `MLModel.compileModel` + `MLModel(contentsOf:)`（165 MB 权重）整段放在
    /// NSLock 里：后台首次识别加载模型期间，主线程在安装完成 / 删除模型时调用的
    /// `invalidateCache()` 会一直等这把锁，界面最长冻结一次模型加载的时间。
    /// NSCondition 额外承担 inFlight 去重：同代际只让一个线程加载，其余线程等它完成后再查缓存，
    /// 避免并发首用把 165 MB 权重并行加载多份。
    private static let lock = NSCondition()
    private static var loaded: VNCoreMLModel?
    private static var loadFailed = false
    private static var overrideURL: URL?
    /// 缓存代际：`setModelURL` / `invalidateCache` 递增。锁外加载开始时记下代际，
    /// 加载结束时代际已经变了（模型位置更新过）就不写缓存——旧路径加载出的模型
    /// 不能冒充新路径的缓存，失败结论同理。
    private static var generation = 0
    /// 正在锁外加载的代际；nil = 没有加载在进行。等待者靠它去重。
    private static var loadingGeneration: Int?

    /// 命令行验证工具用：直接指向 .mlpackage（会先 MLModel.compileModel）
    static func setModelURL(_ url: URL) {
        lock.lock()
        overrideURL = url
        loaded = nil
        loadFailed = false
        generation += 1
        // 等在旧加载上的线程醒来后按新代际重新判断（不会把旧结果写进缓存）
        lock.broadcast()
        lock.unlock()
    }

    /// 模型按需下载完成后调用：清缓存，下次加载走新位置。
    /// 只清指针 / 失败标记，不等待正在进行的加载（加载在锁外跑）。
    static func invalidateCache() {
        lock.lock()
        loaded = nil
        loadFailed = false
        generation += 1
        lock.broadcast()
        lock.unlock()
    }

    /// 整个进程只加载一次；不在包里 / 编译失败都返回 nil（失败结论同样缓存，不再重复读盘）。
    /// 双重检查：锁内查缓存 → 锁外解析路径并加载 → 回锁写缓存。
    static var model: VNCoreMLModel? {
        lock.lock()
        while true {
            if let loaded {
                lock.unlock()
                return loaded
            }
            if loadFailed {
                lock.unlock()
                return nil
            }
            // 同代际已有线程在锁外加载：等它结束，再回循环顶部查缓存 / 失败标记
            if loadingGeneration == generation {
                lock.wait()
                continue
            }
            break
        }
        let gen = generation
        let override = overrideURL
        loadingGeneration = gen
        lock.unlock()

        // 锁外：Bundle 查找 / stat 安装目录 / compile / 加载都不占锁
        let url = resolvedURL(override: override)
        let vn = loadModel(at: url)

        lock.lock()
        // 只有仍是本次加载才清 inFlight（期间可能已有新代际的加载接手）
        if loadingGeneration == gen { loadingGeneration = nil }
        if generation == gen {
            if let vn { loaded = vn } else { loadFailed = true }
        }
        let result = vn
        lock.broadcast()
        lock.unlock()
        return result
    }

    static var isAvailable: Bool { model != nil }

    /// 解析模型路径（锁外调用；overrideURL 已在锁内拷贝）
    private static func resolvedURL(override: URL?) -> URL? {
        if let override { return override }
        return ModelStore.installedModelURL(named: modelName)
            ?? Bundle.main.url(forResource: modelName, withExtension: "mlmodelc")
            ?? Bundle.main.url(forResource: modelName, withExtension: "mlpackage")
    }

    /// 真正读盘 / 编译 / 加载（锁外调用）。失败返回 nil，由调用方决定是否缓存。
    private static func loadModel(at url: URL?) -> VNCoreMLModel? {
        guard let url else { return nil }
        var compiled = url
        if url.pathExtension == "mlpackage" {
            guard let c = try? MLModel.compileModel(at: url) else { return nil }
            compiled = c
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        guard let ml = try? MLModel(contentsOf: compiled, configuration: cfg),
              let vn = try? VNCoreMLModel(for: ml) else { return nil }
        return vn
    }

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
