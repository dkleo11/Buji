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

    init(
        id: UUID = UUID(),
        name: String,
        unit: SupplyUnit,
        unitPrice: Double,
        stockQuantity: Double,
        notes: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.unit = unit.rawValue
        self.unitPrice = unitPrice
        self.stockQuantity = stockQuantity
        self.notes = notes
        self.createdAt = createdAt
    }

    var unitValue: SupplyUnit {
        get { SupplyUnit.from(unit) }
        set { unit = newValue.rawValue }
    }

    /// 现有的库存总成本（非有限值按 0，避免 NaN 污染列表合计）
    var stockCost: Double {
        let qty = stockQuantity.isFinite ? max(0, stockQuantity) : 0
        let price = unitPrice.isFinite ? max(0, unitPrice) : 0
        return qty * price
    }

    /// 用掉 quantity 个单位的花费
    func cost(for quantity: Double) -> Double {
        let qty = quantity.isFinite ? max(0, quantity) : 0
        let price = unitPrice.isFinite ? max(0, unitPrice) : 0
        return price * qty
    }

    /// 「¥3.5/米」
    var priceLabel: String { Fmt.money(unitPrice) + "/" + unit }
}
