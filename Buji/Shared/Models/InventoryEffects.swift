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
            let deducted = usage.discardRemaining ? usage.areaCm2 + usage.discardedAreaCm2 : usage.areaCm2
            fabric.remainingAreaCm2 = max(0, fabric.remainingAreaCm2 - deducted)
            if usage.discardRemaining {
                fabric.isDiscarded = true
                fabric.discardedAt = Date()
            }
        }
        for usage in supplyUsages {
            guard let supply = context.supply(id: usage.supplyID) else { continue }
            supply.stockQuantity = max(0, supply.stockQuantity - usage.quantity)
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
            let returned = usage.discardRemaining ? usage.areaCm2 + usage.discardedAreaCm2 : usage.areaCm2
            fabric.remainingAreaCm2 = min(fabric.originalAreaCm2, fabric.remainingAreaCm2 + returned)
            if usage.discardRemaining, !stillDiscarded.contains(usage.fabricID) {
                fabric.isDiscarded = false
                fabric.discardedAt = nil
            }
        }
        for usage in supplyUsages {
            guard let supply = context.supply(id: usage.supplyID) else { continue }
            supply.stockQuantity += usage.quantity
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
