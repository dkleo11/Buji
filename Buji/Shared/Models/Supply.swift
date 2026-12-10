import Foundation
import SwiftData

/// 辅料计量单位：按米 或 按个
enum SupplyUnit: String, CaseIterable, Identifiable {
    case meter = "米"
    case piece = "个"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .meter: "ruler"
        case .piece: "number"
        }
    }

    static func from(_ raw: String) -> SupplyUnit { SupplyUnit(rawValue: raw) ?? .piece }
}

/// 辅料分类：扣子、花边、拉链、松紧带、布衬、填充物、其他
enum SupplyCategory: String, CaseIterable, Identifiable {
    case button = "扣子"
    case lace = "花边"
    case zipper = "拉链"
    case elastic = "松紧带"
    case interlining = "布衬"
    case filling = "填充物"
    case other = "其他"

    var id: String { rawValue }

    /// 分类的代表图标（筛选项与行内标记用）
    var symbol: String {
        switch self {
        case .button: "circle.grid.3x3.fill"
        case .lace: "laurel.leading"
        case .zipper: "rectangle.split.3x1"
        case .elastic: "arrow.left.and.right"
        case .interlining: "square.stack.3d.up"
        case .filling: "cloud.fill"
        case .other: "square.dashed"
        }
    }
}

@Model
final class Supply {
    @Attribute(.unique) var id: UUID
    var name: String
    /// SupplyUnit.rawValue：「米」或「个」
    var unit: String
    /// 单价（元 / 单位）
    var unitPrice: Double
    /// 现有数量（按单位计）
    var stockQuantity: Double
    var notes: String
    var createdAt: Date
    /// SupplyCategory.rawValue：扣子/花边/拉链/松紧带/布衬/填充物/其他。
    /// 声明处必须带默认值：SwiftData 自动轻量迁移靠它给旧数据补齐「其他」
    var category: String = SupplyCategory.other.rawValue
    /// 辅料照片（选图时已压成 JPEG，长边 ≤ 1200）
    var photoData: Data? = nil

    init(
        id: UUID = UUID(),
        name: String,
        unit: SupplyUnit,
        unitPrice: Double,
        stockQuantity: Double,
        notes: String = "",
        createdAt: Date = Date(),
        category: SupplyCategory = .other,
        photoData: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.unit = unit.rawValue
        self.unitPrice = unitPrice
        self.stockQuantity = stockQuantity
        self.notes = notes
        self.createdAt = createdAt
        self.category = category.rawValue
        self.photoData = photoData
    }

    var unitValue: SupplyUnit {
        get { SupplyUnit.from(unit) }
        set { unit = newValue.rawValue }
    }

    /// 未知 rawValue（旧库被手改 / 未来新增分类）回退「其他」
    var categoryValue: SupplyCategory {
        get { SupplyCategory(rawValue: category) ?? .other }
        set { category = newValue.rawValue }
    }

    /// 现有的库存总成本（非有限值按 0，避免 NaN 污染列表合计）
    var stockCost: Double {
        let qty = stockQuantity.isFinite ? max(0, stockQuantity) : 0
        let price = unitPrice.isFinite ? max(0, unitPrice) : 0
        let total = qty * price
        // 两个有限值相乘仍可能溢出成 inf（手改库 / 粘贴 1e308），列表合计必须兜底
        return total.isFinite ? total : 0
    }

    /// 用掉 quantity 个单位的花费
    func cost(for quantity: Double) -> Double {
        let qty = quantity.isFinite ? max(0, quantity) : 0
        let price = unitPrice.isFinite ? max(0, unitPrice) : 0
        let total = price * qty
        return total.isFinite ? total : 0
    }

    /// 「¥3.5/米」
    var priceLabel: String { Fmt.money(unitPrice) + "/" + unit }
}
