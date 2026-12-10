import SwiftUI
import SwiftData

/// 布料颜色分类（「按颜色」浏览与筛选用的 11 个大类）
enum FabricColorCategory: String, CaseIterable, Identifiable {
    case red = "红"
    case orange = "橙"
    case yellow = "黄"
    case green = "绿"
    case blue = "蓝"
    case purple = "紫"
    case pink = "粉"
    case brown = "棕"
    case black = "黑"
    case white = "白"
    case gray = "灰"

    var id: String { rawValue }

    /// 分类的代表色，用于筛选 chip 和分组标题的色点
    var swatchHex: String {
        switch self {
        case .red: "#D6453D"
        case .orange: "#F28C28"
        case .yellow: "#F2C94C"
        case .green: "#4CAF50"
        case .blue: "#3F7FD5"
        case .purple: "#8E5BD3"
        case .pink: "#F28CB1"
        case .brown: "#8B5A2B"
        case .black: "#1C1C1E"
        case .white: "#F5F5F0"
        case .gray: "#9A9A9A"
        }
    }

    /// 由 HSB 归到 11 个分类之一。hue 0~360，saturation / brightness 0~1。
    static func categorize(hue: Double, saturation: Double, brightness: Double) -> FabricColorCategory {
        if saturation < 0.12 {
            if brightness > 0.85 { return .white }
            if brightness < 0.22 { return .black }
            return .gray
        }
        let h = ((hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        switch h {
        case ..<15, 345...:
            if saturation < 0.35, brightness > 0.8 { return .pink }
            if brightness < 0.45, saturation < 0.75 { return .brown }
            return .red
        case 15..<45:
            if brightness < 0.6 || saturation < 0.55 { return .brown }
            return .orange
        case 45..<70:
            if brightness < 0.55 { return .brown }
            return .yellow
        case 70..<170:
            return .green
        case 170..<255:
            return .blue
        case 255..<290:
            return .purple
        default:
            return .pink
        }
    }
}

/// 布料花纹分类
enum FabricPattern: String, CaseIterable, Identifiable {
    case solid = "纯色"
    case stripe = "条纹"
    case plaid = "格纹"
    case dot = "波点"
    case floral = "碎花"
    case geometric = "几何"
    case print = "印花"
    case other = "其他"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .solid: "circle.fill"
        case .stripe: "line.3.horizontal"
        case .plaid: "squares.leading.rectangle"
        case .dot: "circle.grid.3x3"
        case .floral: "camera.macro"
        case .geometric: "triangle"
        case .print: "photo"
        case .other: "square.dashed"
        }
    }
}

@Model
final class Fabric {
    @Attribute(.unique) var id: UUID
    var name: String
    var photoData: Data?
    /// 主色 "#RRGGBB"
    var colorHex: String
    /// 主色中文名，如「深蓝」
    var colorName: String
    /// FabricColorCategory.rawValue
    var colorCategory: String
    /// FabricPattern.rawValue
    var pattern: String
    /// 这块布买来花的总钱数（元）
    var price: Double
    /// 原始长度（cm）
    var lengthCm: Double
    /// 原始宽度（cm）
    var widthCm: Double
    /// 当前剩余可用面积（cm²）
    var remainingAreaCm2: Double
    /// 是否已废弃（碎布无法再使用）
    var isDiscarded: Bool
    var discardedAt: Date?
    var notes: String
    var createdAt: Date
    /// 自定义排序的名次，越小越靠前；只在排序方式=自定义时生效。
    /// 声明处必须带默认值：SwiftData 自动轻量迁移靠它给旧数据补 0，写在 init 参数里不够
    var sortOrder: Int = 0

    init(
        id: UUID = UUID(),
        name: String,
        photoData: Data? = nil,
        colorHex: String,
        colorName: String,
        colorCategory: FabricColorCategory,
        pattern: FabricPattern,
        price: Double,
        lengthCm: Double,
        widthCm: Double,
        remainingAreaCm2: Double? = nil,
        isDiscarded: Bool = false,
        notes: String = "",
        createdAt: Date = Date(),
        sortOrder: Int = 0
    ) {
        self.id = id
        self.name = name
        self.photoData = photoData
        self.colorHex = colorHex
        self.colorName = colorName
        self.colorCategory = colorCategory.rawValue
        self.pattern = pattern.rawValue
        self.price = price
        self.lengthCm = lengthCm
        self.widthCm = widthCm
        // 剩余面积也是派生入口：旧库 / 手改数据可能带 NaN、inf 或负数（或由 NaN 长宽算出来），
        // 落库前先归一成有限非负数，避免列表、排序和「剩余价值」读到脏值
        let rawRemaining = remainingAreaCm2 ?? lengthCm * widthCm
        self.remainingAreaCm2 = rawRemaining.isFinite ? max(0, rawRemaining) : 0
        self.isDiscarded = isDiscarded
        self.discardedAt = nil
        self.notes = notes
        self.createdAt = createdAt
        self.sortOrder = sortOrder
    }

    // MARK: - 派生值（不存库）

    /// 原面积：旧库 / 手改备份可能带 NaN 或负长宽，派生值一律算成有限非负数，
    /// 否则 NaN 会顺着成本、剩余价值一路污染到列表合计（显示 0 或异常数值）
    var originalAreaCm2: Double {
        guard lengthCm.isFinite, widthCm.isFinite else { return 0 }
        // 两个有限数相乘仍可能溢出成 inf（如 1e200 × 1e200）。导入与表单对「面积溢出」
        // 的口径都是 0；这里保持一致，别让 inf 顺着已用面积进入后续派生值
        let area = lengthCm * widthCm
        return area.isFinite ? max(0, area) : 0
    }

    /// 每 cm² 的成本
    var pricePerCm2: Double {
        let area = originalAreaCm2
        guard area > 0, price.isFinite else { return 0 }
        // 面积可小到 1e-308、价格可大到 1e308，商会溢出成 inf；
        // 非有限的单价不能流进剩余价值 / 详情页
        let value = max(0, price) / area
        return value.isFinite ? value : 0
    }

    var usedAreaCm2: Double {
        let remaining = remainingAreaCm2.isFinite ? max(0, remainingAreaCm2) : 0
        return max(0, originalAreaCm2 - remaining)
    }

    /// 剩余部分还值多少钱
    var remainingValue: Double {
        let remaining = remainingAreaCm2.isFinite ? max(0, remainingAreaCm2) : 0
        // 两个有限非负数相乘同样可能溢出（手改库的剩余面积可以任意大）
        let value = remaining * pricePerCm2
        return value.isFinite ? max(0, value) : 0
    }

    var colorCategoryValue: FabricColorCategory {
        get { FabricColorCategory(rawValue: colorCategory) ?? .gray }
        set { colorCategory = newValue.rawValue }
    }

    var patternValue: FabricPattern {
        get { FabricPattern(rawValue: pattern) ?? .other }
        set { pattern = newValue.rawValue }
    }

    var swatchColor: Color { Color(hex: colorHex) }
}
