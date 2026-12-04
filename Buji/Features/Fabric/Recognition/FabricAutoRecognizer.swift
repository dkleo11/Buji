import Foundation
import CoreGraphics

/// 一张布料照片的自动识别结果（颜色 + 花纹），两者互不依赖，任一失败不影响另一个。
struct FabricAutoResult {
    var color: ColorAnalysis?
    var pattern: PatternRecognition?
    /// PatternRecognizer 不可用（模型没进包 / 加载失败）时，用系统分类器的兜底花纹
    var fallbackPattern: FabricPattern?
    /// 花纹识别不可用时为 true（UI 用来提示）
    var patternUnavailable: Bool { pattern == nil && fallbackPattern != nil }
    /// 最终建议的花纹：校准器 top-1，没有就兜底
    var suggestedPattern: FabricPattern? { pattern?.top?.pattern ?? fallbackPattern }
}

/// 选图 / 拍照后的统一后台识别入口：ColorAnalyzer（主色 / 辅色 / 色名）+ 花纹分类器。
/// 花纹优先级：PatternNet（微调模型，在包里才可用）→ PatternRecognizer（MobileCLIP + 校准器）→ 系统分类器兜底。
/// 纯 CPU 同步函数，调用方放到后台线程跑（Task.detached）。
enum FabricAutoRecognizer {
    static func analyze(_ cgImage: CGImage) -> FabricAutoResult {
        let color = ColorAnalyzer.analyze(cgImage)
        let pattern = PatternNet.recognize(cgImage: cgImage) ?? PatternRecognizer.recognize(cgImage: cgImage)
        // 模型不可用 → 退回系统分类器的花纹判断，颜色仍用 ColorAnalyzer
        let fallback: FabricPattern? = pattern == nil ? FabricAnalyzer.analyze(cgImage).pattern : nil
        return FabricAutoResult(color: color, pattern: pattern, fallbackPattern: fallback)
    }
}
