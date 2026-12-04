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

    /// 现有库存的总成本
    var stockCost: Double { unitPrice * stockQuantity }

    /// 用掉 quantity 个单位的花费
    func cost(for quantity: Double) -> Double { unitPrice * quantity }

    /// 「¥3.5/米」
    var priceLabel: String { Fmt.money(unitPrice) + "/" + unit }
}
