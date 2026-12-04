import Foundation

/// HSB → 中文颜色名（如「深蓝」「米白」「灰绿」「砖红」），总长不超过 4 个字
enum ColorNaming {
    /// hue 0~360，saturation / brightness 0~1
    static func name(hue: Double, saturation: Double, brightness: Double) -> String {
        let s = saturation
        let b = brightness
        let h = ((hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)

        // 无彩色系：白 / 米白 / 黑 / 浅灰 / 灰 / 深灰
        if s < 0.12 {
            if b > 0.95 { return "白" }
            if b > 0.85 { return "米白" }
            if b < 0.22 { return "黑" }
            if b > 0.65 { return "浅灰" }
            if b < 0.4 { return "深灰" }
            return "灰"
        }

        // 有彩色：先定基色名（棕 / 粉的判定与 FabricColorCategory.categorize 保持一致）
        let base: String
        switch h {
        case ..<15, 345...:
            if b < 0.45 && s < 0.75 {
                base = "棕"
            } else if s < 0.35 && b > 0.8 {
                base = "粉"
            } else if b < 0.6 && s < 0.65 {
                return "砖红"
            } else {
                base = "红"
            }
        case 15..<45:
            base = (b < 0.6 || s < 0.55) ? "棕" : "橙"
        case 45..<70:
            base = b < 0.55 ? "棕" : "黄"
        case 70..<165:
            base = "绿"
        case 165..<195:
            base = "青"
        case 195..<255:
            base = "蓝"
        case 255..<290:
            base = "紫"
        default:
            base = "粉"
        }

        // 低饱和：灰调（灰绿、灰蓝……）；棕色本身已带灰，不再加
        if s < 0.3 && base != "棕" { return "灰" + base }
        // 明度前缀
        if b < 0.45 { return "深" + base }
        if b > 0.8 && s < 0.5 { return "浅" + base }
        return base
    }
}
