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
        // 两个有限值相乘仍可能溢出成 inf（1e308 × 1e308），最终合计必须兜底
        let cost = area * price
        return cost.isFinite ? cost : 0
    }

    /// 废弃碎布的成本
    var discardCost: Double {
        let area = discardedAreaCm2.isFinite ? max(0, discardedAreaCm2) : 0
        let price = pricePerCm2.isFinite ? max(0, pricePerCm2) : 0
        let cost = area * price
        return cost.isFinite ? cost : 0
    }

    var totalCost: Double {
        let total = usageCost + discardCost
        return total.isFinite ? total : 0
    }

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
        let total = qty * price
        return total.isFinite ? total : 0
    }
}

/// 制作日期的合法范围：与备份导入侧 `safeMadeAt` 使用同一组边界。
/// 下界保留「旧衣年份」（1900-01-01），上界为当前 + 10 年（不影响计划中的作品）。
/// 表单限制 DatePicker 并在保存时再夹一次，旧库里已存进越界日期的作品也会被拉回范围。
enum WorkDateBounds {
    /// 1900-01-01（与 DataTransfer.BackupLimits.earliestMadeAt 同值）
    static let earliestMadeAt = Date(timeIntervalSince1970: -2_208_988_800)
    /// 10 年（秒），与 DataTransfer.BackupLimits.maxFutureOffset 同值
    static let maxFutureOffset: TimeInterval = 10 * 365 * 24 * 60 * 60

    /// 上界按当前时刻算，和导入时「导入时刻 + 10 年」口径一致
    static var latestMadeAt: Date { Date().addingTimeInterval(maxFutureOffset) }

    static func clamp(_ date: Date) -> Date {
        // 与导入侧 clampedDate 同构：min(max(date, 下界), 上界)。
        // 不额外做 NaN 分支，保证同一输入在表单与导入得到同一个日期。
        min(max(date, earliestMadeAt), latestMadeAt)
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

    /// 布料成本 = Σ 用掉面积 × 单价。
    /// 单条成本已夹过，但多条相加仍可能溢出成 inf；列表 / 详情直接读这个值，最终再兜一次底
    var fabricCost: Double {
        let total = fabricUsages.reduce(0) { $0 + $1.usageCost }
        return total.isFinite ? total : 0
    }

    /// 废弃损耗 = Σ 废弃的剩余面积 × 单价
    var scrapCost: Double {
        let total = fabricUsages.reduce(0) { $0 + $1.discardCost }
        return total.isFinite ? total : 0
    }

    /// 辅料成本
    var supplyCost: Double {
        let total = supplyUsages.reduce(0) { $0 + $1.cost }
        return total.isFinite ? total : 0
    }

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
