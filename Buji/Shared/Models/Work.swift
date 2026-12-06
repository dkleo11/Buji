import Foundation
import SwiftData

/// 作品用掉的一块布（保存时快照：之后布料改价/改尺寸都不影响历史成本）
struct FabricUsage: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var fabricID: UUID
    var fabricName: String
    /// 用掉的面积 cm²
    var areaCm2: Double
    /// 用掉的长 / 宽 cm（面积 = 长 × 宽）。旧数据没有，只有面积，所以是可选
    var lengthCm: Double?
    var widthCm: Double?
    /// 保存时这块布每 cm² 的成本
    var pricePerCm2: Double
    /// 用完后是否废弃这块布（剩余碎布无法再用）
    var discardRemaining: Bool
    /// 废弃时剩余的面积 cm²（不废弃则为 0）
    var discardedAreaCm2: Double

    /// 本次实际用掉面积的成本
    var usageCost: Double {
        let area = areaCm2.isFinite ? max(0, areaCm2) : 0
        let price = pricePerCm2.isFinite ? max(0, pricePerCm2) : 0
        return area * price
    }

    /// 废弃碎布的成本
    var discardCost: Double {
        let area = discardedAreaCm2.isFinite ? max(0, discardedAreaCm2) : 0
        let price = pricePerCm2.isFinite ? max(0, pricePerCm2) : 0
        return area * price
    }

    var totalCost: Double { usageCost + discardCost }

    /// 「50 × 40 cm（2000 cm²）」；旧数据没有长宽时只显示面积
    var sizeText: String {
        let area = "\(Fmt.number(areaCm2, maxDigits: 0)) cm²"
        guard let lengthCm, let widthCm else { return area }
        return "\(Fmt.number(lengthCm, maxDigits: 1)) × \(Fmt.number(widthCm, maxDigits: 1)) cm（\(area)）"
    }
}

/// 作品用掉的一种辅料（保存时快照）
struct SupplyUsage: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var supplyID: UUID
    var supplyName: String
    /// 「米」或「个」
    var unit: String
    var quantity: Double
    var unitPrice: Double
    /// 保存时实际从库存扣掉的量：用量超过库存时只扣现有库存（quantity 仍记用户填的用量、成本按它算）。
    /// 旧数据没有这个字段（nil），回滚按 quantity 处理。
    var deductedQuantity: Double? = nil

    var cost: Double {
        let qty = quantity.isFinite ? max(0, quantity) : 0
        let price = unitPrice.isFinite ? max(0, unitPrice) : 0
        return qty * price
    }
}

@Model
final class Work {
    @Attribute(.unique) var id: UUID
    var title: String
    /// 制作日期（用户自定义）
    var madeAt: Date
    /// 制作时长，单位分钟；0 = 未记录（默认值必须写在声明处，旧库才能自动轻量迁移）
    var durationMinutes: Int = 0
    var photoData: Data?
    var notes: String
    var fabricUsages: [FabricUsage]
    var supplyUsages: [SupplyUsage]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        madeAt: Date,
        durationMinutes: Int = 0,
        photoData: Data? = nil,
        notes: String = "",
        fabricUsages: [FabricUsage] = [],
        supplyUsages: [SupplyUsage] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.madeAt = madeAt
        self.durationMinutes = durationMinutes
        self.photoData = photoData
        self.notes = notes
        self.fabricUsages = fabricUsages
        self.supplyUsages = supplyUsages
        self.createdAt = createdAt
    }

    // MARK: - 成本（全部基于快照计算）

    /// 布料成本 = Σ 用掉面积 × 单价
    var fabricCost: Double { fabricUsages.reduce(0) { $0 + $1.usageCost } }

    /// 废弃损耗 = Σ 废弃的剩余面积 × 单价
    var scrapCost: Double { fabricUsages.reduce(0) { $0 + $1.discardCost } }

    /// 辅料成本
    var supplyCost: Double { supplyUsages.reduce(0) { $0 + $1.cost } }

    /// 总成本 = 布料 + 废弃损耗 + 辅料
    var totalCost: Double {
        let total = fabricCost + scrapCost + supplyCost
        return total.isFinite ? total : 0
    }

    var totalFabricAreaCm2: Double {
        let total = fabricUsages.reduce(0) { $0 + ($1.areaCm2.isFinite ? max(0, $1.areaCm2) : 0) }
        return total.isFinite ? total : 0
    }

    var hasScrap: Bool { scrapCost > 0 }
}
