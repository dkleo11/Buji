import Foundation
import SwiftData

extension ModelContext {
    func fabric(id: UUID) -> Fabric? {
        var descriptor = FetchDescriptor<Fabric>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? fetch(descriptor).first
    }

    func supply(id: UUID) -> Supply? {
        var descriptor = FetchDescriptor<Supply>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? fetch(descriptor).first
    }

    /// 用过这块布的所有作品（数组字段不能进 #Predicate，取回后在内存里过滤）
    func works(usingFabric fabricID: UUID) -> [Work] {
        let all = (try? fetch(FetchDescriptor<Work>())) ?? []
        return all
            .filter { $0.fabricUsages.contains { $0.fabricID == fabricID } }
            .sorted { $0.madeAt > $1.madeAt }
    }
}

extension Work {
    /// 作品保存后应用到库存：扣布料剩余面积、扣辅料数量、处理「用后废弃」。
    /// 调用方必须先算好 FabricUsage.discardedAreaCm2 快照，再调这个。
    /// 「用后废弃」的碎布面积已经计入作品成本（scrapCost），所以也要从剩余面积里扣掉：
    /// 否则布料只是打上 isDiscarded 标记，剩余面积还在，手动「恢复为可用」就能把已计过成本的碎布再拿来用。
    func applyToInventory(context: ModelContext) {
        for usage in fabricUsages {
            guard let fabric = context.fabric(id: usage.fabricID) else { continue }
            // 旧库 / 手改备份可能带 NaN 或负数：先把参与运算的量都变成有限非负数
            let current = fabric.remainingAreaCm2.isFinite ? max(0, fabric.remainingAreaCm2) : 0
            let area = usage.areaCm2.isFinite ? max(0, usage.areaCm2) : 0
            let scrap = usage.discardRemaining
                ? (usage.discardedAreaCm2.isFinite ? max(0, usage.discardedAreaCm2) : 0)
                : 0
            let deducted = area + scrap
            fabric.remainingAreaCm2 = max(0, current - deducted)
            if usage.discardRemaining {
                fabric.isDiscarded = true
                fabric.discardedAt = Date()
            }
        }
        // 辅料：用量超过现有库存时只扣现有库存，并把「实际扣掉的量」写回快照。
        // 不这么做的话，删/改这件作品时回滚会按用户填的用量全额还回，
        // 库存会反过来凭空变多（库存 3、用量 5 → 扣到 0，再还 5 → 变 5）。
        // 辅料已经被删（设置页「清空辅料」，或手改备份缺这条辅料）时，本次没有从任何库存里扣，
        // 快照必须明确写 0：留 nil 在 revert 里的含义是「旧数据、按 quantity 全额还」，
        // 之后同 id 的辅料重新导入（恢复备份）时，删作品就会把这份用量凭空加回去
        // （清空辅料 → 编辑作品 → 导入旧备份 → 删作品：库存 10 → 14）。
        if !supplyUsages.isEmpty {
            var usages = supplyUsages
            for index in usages.indices {
                let usage = usages[index]
                guard let supply = context.supply(id: usage.supplyID) else {
                    usages[index].deductedQuantity = 0
                    continue
                }
                let stock = supply.stockQuantity.isFinite ? max(0, supply.stockQuantity) : 0
                let wanted = usage.quantity.isFinite ? max(0, usage.quantity) : 0
                let actual = min(stock, wanted)
                usages[index].deductedQuantity = actual
                supply.stockQuantity = max(0, stock - actual)
            }
            supplyUsages = usages
        }
    }

    /// 删除 / 编辑作品前回滚库存：还回面积与数量，撤销由此作品造成的废弃。
    /// 还回的面积同样包含废弃掉的碎布（与 applyToInventory 对称）；min(originalAreaCm2) 兜底，
    /// 旧版本库里废弃时没扣碎布面积的数据也不会被还超额。
    /// 「撤销废弃」前要先看其它作品是否也废弃着同一块布（A 废弃 → 手动恢复 → B 再废弃 → 删 A 的场景）：
    /// 别的作品仍废弃时保留 isDiscarded，否则删 A 会把 B 的废弃状态一起抹掉。
    func revertFromInventory(context: ModelContext) {
        let stillDiscarded = discardedFabricIDsByOtherWorks(context: context)
        for usage in fabricUsages {
            guard let fabric = context.fabric(id: usage.fabricID) else { continue }
            let current = fabric.remainingAreaCm2.isFinite ? max(0, fabric.remainingAreaCm2) : 0
            let area = usage.areaCm2.isFinite ? max(0, usage.areaCm2) : 0
            let scrap = usage.discardRemaining
                ? (usage.discardedAreaCm2.isFinite ? max(0, usage.discardedAreaCm2) : 0)
                : 0
            let returned = area + scrap
            let sum = current + returned
            fabric.remainingAreaCm2 = min(fabric.originalAreaCm2, sum.isFinite ? sum : fabric.originalAreaCm2)
            if usage.discardRemaining, !stillDiscarded.contains(usage.fabricID) {
                fabric.isDiscarded = false
                fabric.discardedAt = nil
            }
        }
        for usage in supplyUsages {
            guard let supply = context.supply(id: usage.supplyID) else { continue }
            let stock = supply.stockQuantity.isFinite ? max(0, supply.stockQuantity) : 0
            // 只还保存时实际扣掉的那部分（旧数据没有该快照时按 quantity）
            let rawReturned = usage.deductedQuantity ?? usage.quantity
            let returned = rawReturned.isFinite ? max(0, rawReturned) : 0
            supply.stockQuantity = stock + returned
        }
    }

    /// 除本作品外，仍把某块布标记为「用后废弃」的作品所占用的布料 id
    private func discardedFabricIDsByOtherWorks(context: ModelContext) -> Set<UUID> {
        let others = (try? context.fetch(FetchDescriptor<Work>())) ?? []
        var ids = Set<UUID>()
        for other in others where other.id != id {
            for usage in other.fabricUsages where usage.discardRemaining {
                ids.insert(usage.fabricID)
            }
        }
        return ids
    }
}
