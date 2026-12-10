import SwiftUI
import SwiftData
import PhotosUI
import UIKit

/// 作品表单里的「一块用布」草稿：只记布料 id 和长宽，面积 = 长 × 宽 自动算；保存时再映射成快照
private struct FabricDraft: Identifiable {
    var id = UUID()
    var fabricID: UUID
    var lengthCm: Double = 0
    var widthCm: Double = 0
    /// 面积 = 长 × 宽。负长宽相乘会得正面积、绕过「面积必须大于 0」的校验，
    /// 所以各自先夹成非负有限值再相乘
    var areaCm2: Double {
        let l = lengthCm.isFinite ? max(0, lengthCm) : 0
        let w = widthCm.isFinite ? max(0, widthCm) : 0
        return l * w
    }
    /// 用完后这块布的剩余部分作废（计入本作品成本）
    var discard: Bool = false

    /// 从已有作品恢复：旧快照没存长宽的，按「长 = 面积、宽 = 1」还原，面积不变
    init(id: UUID = UUID(), fabricID: UUID, lengthCm: Double = 0, widthCm: Double = 0, discard: Bool = false) {
        self.id = id
        self.fabricID = fabricID
        self.lengthCm = lengthCm
        self.widthCm = widthCm
        self.discard = discard
    }

    init(usage: FabricUsage) {
        self.init(
            fabricID: usage.fabricID,
            lengthCm: usage.lengthCm ?? usage.areaCm2,
            widthCm: usage.widthCm ?? 1,
            discard: usage.discardRemaining
        )
    }
}

/// 作品表单里的「一种辅料」草稿
private struct SupplyDraft: Identifiable {
    var id = UUID()
    var supplyID: UUID
    var quantity: Double = 0
}

/// 作品表单预览的只读快照：进入 body 时按当前草稿 + 作品快照一次算好，
/// 之后每行渲染 / 校验只做字典查表。之前每一行都重建全量分组、重扫整个作品快照，
/// 导入上限 5000 行的作品在每次键入时是 O(n²)，会明显卡输入。
private struct WorkFormPreview {
    struct FabricInfo {
        let name: String
        let pricePerCm2: Double
        /// 这次能用到的面积（当前剩余 + 本作品原先扣掉的，上限布料原面积）
        let availableArea: Double
        /// 这块布所有草稿的合计用量
        let usedArea: Double
        /// 保存时库里的剩余面积；布料已被删为 nil（保存沿用旧快照的废弃面积）
        let remainingArea: Double?
        /// 同一块布第一行勾「用后废弃」的草稿 id（余料只归属它）
        let scrapOwnerID: UUID?
        /// 布料已删时保存沿用的旧快照废弃面积（保存时再夹取）
        let discardedAreaFallback: Double?
        /// 合计用量超过可用面积（含 1e-6 容差）
        let overUsed: Bool
    }

    struct SupplyInfo {
        let name: String
        let unit: String
        let unitPrice: Double
        let availableQuantity: Double
        /// 该辅料所有草稿的数量合计（含本行）
        let draftTotalQuantity: Double
    }

    private let fabricByID: [UUID: FabricInfo]
    private let supplyByID: [UUID: SupplyInfo]
    let fabricCost: Double
    let scrapCost: Double
    let supplyCost: Double
    /// 任一行长 / 宽不合法（非有限或 ≤ 0）
    let hasInvalidFabricInput: Bool

    var totalCost: Double {
        let total = fabricCost + scrapCost + supplyCost
        return total.isFinite ? total : 0
    }

    init(
        work: Work?,
        fabricDrafts: [FabricDraft],
        supplyDrafts: [SupplyDraft],
        fabrics: [Fabric],
        supplies: [Supply],
        areaTolerance: Double
    ) {
        let fabricModelByID = Dictionary(fabrics.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let supplyModelByID = Dictionary(supplies.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 作品原快照：每个 fabricID 的第一条用于名称 / 单价；全部行用于「原先扣掉、保存时会还回去」的合计
        var originalFabric: [UUID: FabricUsage] = [:]
        var returnedAreaRaw: [UUID: Double] = [:]
        for usage in work?.fabricUsages ?? [] {
            if originalFabric[usage.fabricID] == nil { originalFabric[usage.fabricID] = usage }
            let discarded = usage.discardRemaining ? usage.discardedAreaCm2 : 0
            returnedAreaRaw[usage.fabricID, default: 0] += usage.areaCm2 + discarded
        }

        var usedAreaByFabric: [UUID: Double] = [:]
        var scrapOwnerByFabric: [UUID: UUID] = [:]
        var hasInvalid = false
        for draft in fabricDrafts {
            usedAreaByFabric[draft.fabricID, default: 0] += draft.areaCm2
            if draft.discard, scrapOwnerByFabric[draft.fabricID] == nil {
                scrapOwnerByFabric[draft.fabricID] = draft.id
            }
            if !(draft.lengthCm.isFinite && draft.lengthCm > 0
                 && draft.widthCm.isFinite && draft.widthCm > 0) {
                hasInvalid = true
            }
        }

        var fabricIDs = Set(fabrics.map(\.id))
        fabricIDs.formUnion(fabricDrafts.map(\.fabricID))
        fabricIDs.formUnion(originalFabric.keys)

        var fabricInfo: [UUID: FabricInfo] = [:]
        for id in fabricIDs {
            let current = fabricModelByID[id]
            let original = originalFabric[id]
            let returned = returnedAreaRaw[id] ?? 0
            let available: Double
            if let current {
                let base = current.remainingAreaCm2.isFinite ? max(0, current.remainingAreaCm2) : 0
                let originalArea = current.originalAreaCm2.isFinite ? max(0, current.originalAreaCm2) : 0
                let value = min(originalArea, base + returned)
                available = value.isFinite ? max(0, value) : 0
            } else {
                available = returned.isFinite ? max(0, returned) : 0
            }
            let used = usedAreaByFabric[id] ?? 0
            // 有原快照就沿用第一条快照价，否则用当前价：与保存时的成本口径一致
            let price: Double
            if let original {
                price = original.pricePerCm2.isFinite ? max(0, original.pricePerCm2) : 0
            } else {
                let currentPrice = current?.pricePerCm2 ?? 0
                price = currentPrice.isFinite ? max(0, currentPrice) : 0
            }
            let remaining = current.map { $0.remainingAreaCm2.isFinite ? max(0, $0.remainingAreaCm2) : 0 }
            fabricInfo[id] = FabricInfo(
                name: current?.name ?? original?.fabricName ?? "已删除的布料",
                pricePerCm2: price,
                availableArea: available,
                usedArea: used,
                remainingArea: remaining,
                scrapOwnerID: scrapOwnerByFabric[id],
                discardedAreaFallback: original?.discardedAreaCm2,
                overUsed: used > available + areaTolerance
            )
        }

        var fabricCost = 0.0
        for draft in fabricDrafts {
            fabricCost += draft.areaCm2 * (fabricInfo[draft.fabricID]?.pricePerCm2 ?? 0)
        }
        var scrapCost = 0.0
        for draft in fabricDrafts {
            guard draft.discard, let info = fabricInfo[draft.fabricID], info.scrapOwnerID == draft.id else { continue }
            scrapCost += max(0, info.availableArea - info.usedArea) * info.pricePerCm2
        }

        // 辅料原快照同样只保留第一条用于名称 / 单价；扣减量按行夹成有限非负后合计
        var originalSupply: [UUID: SupplyUsage] = [:]
        var returnedQuantityBySupply: [UUID: Double] = [:]
        for usage in work?.supplyUsages ?? [] {
            if originalSupply[usage.supplyID] == nil { originalSupply[usage.supplyID] = usage }
            let raw = usage.deductedQuantity ?? usage.quantity
            returnedQuantityBySupply[usage.supplyID, default: 0] += (raw.isFinite ? max(0, raw) : 0)
        }

        var draftQuantityBySupply: [UUID: Double] = [:]
        for draft in supplyDrafts {
            let quantity = draft.quantity.isFinite ? max(0, draft.quantity) : 0
            draftQuantityBySupply[draft.supplyID, default: 0] += quantity
        }

        var supplyIDs = Set(supplies.map(\.id))
        supplyIDs.formUnion(supplyDrafts.map(\.supplyID))
        supplyIDs.formUnion(originalSupply.keys)

        var supplyInfo: [UUID: SupplyInfo] = [:]
        for id in supplyIDs {
            let current = supplyModelByID[id]
            let original = originalSupply[id]
            let stock = current?.stockQuantity ?? 0
            let base = stock.isFinite ? max(0, stock) : 0
            let returned = returnedQuantityBySupply[id] ?? 0
            let value = base + (returned.isFinite ? max(0, returned) : 0)
            let price: Double
            if let original {
                price = original.unitPrice.isFinite ? max(0, original.unitPrice) : 0
            } else {
                let currentPrice = current?.unitPrice ?? 0
                price = currentPrice.isFinite ? max(0, currentPrice) : 0
            }
            supplyInfo[id] = SupplyInfo(
                name: current?.name ?? original?.supplyName ?? "已删除的辅料",
                unit: current?.unit ?? original?.unit ?? "",
                unitPrice: price,
                availableQuantity: value.isFinite ? value : 0,
                draftTotalQuantity: draftQuantityBySupply[id] ?? 0
            )
        }

        var supplyCost = 0.0
        for draft in supplyDrafts {
            let quantity = draft.quantity.isFinite ? max(0, draft.quantity) : 0
            supplyCost += quantity * (supplyInfo[draft.supplyID]?.unitPrice ?? 0)
        }

        self.fabricByID = fabricInfo
        self.supplyByID = supplyInfo
        self.fabricCost = fabricCost.isFinite ? fabricCost : 0
        self.scrapCost = scrapCost.isFinite ? scrapCost : 0
        self.supplyCost = supplyCost.isFinite ? supplyCost : 0
        // 与 invalidReason 口径一致：尺寸不合法，或任一草稿所在布料合计超限，都算有非法输入
        self.hasInvalidFabricInput = hasInvalid || fabricInfo.values.contains { $0.overUsed }
    }

    // MARK: 用布

    func name(for draft: FabricDraft) -> String {
        fabricByID[draft.fabricID]?.name ?? "已删除的布料"
    }

    func pricePerCm2(for draft: FabricDraft) -> Double {
        fabricByID[draft.fabricID]?.pricePerCm2 ?? 0
    }

    func availableArea(for fabricID: UUID) -> Double {
        fabricByID[fabricID]?.availableArea ?? 0
    }

    func remainingArea(for fabricID: UUID) -> Double? {
        fabricByID[fabricID]?.remainingArea
    }

    func usedArea(for fabricID: UUID) -> Double {
        fabricByID[fabricID]?.usedArea ?? 0
    }

    /// 布料已删时沿用旧快照里的废弃面积（保存时再夹一次）
    func discardedAreaFallback(for fabricID: UUID) -> Double? {
        fabricByID[fabricID]?.discardedAreaFallback
    }

    func ownsScrap(_ draft: FabricDraft) -> Bool {
        fabricByID[draft.fabricID]?.scrapOwnerID == draft.id
    }

    func scrapArea(for draft: FabricDraft) -> Double {
        guard draft.discard, ownsScrap(draft), let info = fabricByID[draft.fabricID] else { return 0 }
        return max(0, info.availableArea - info.usedArea)
    }

    func invalidReason(for draft: FabricDraft) -> String? {
        guard draft.lengthCm.isFinite, draft.lengthCm > 0,
              draft.widthCm.isFinite, draft.widthCm > 0 else {
            return "请输入大于 0 的长和宽"
        }
        if fabricByID[draft.fabricID]?.overUsed == true {
            return "超出了这块布的剩余面积"
        }
        return nil
    }

    // MARK: 辅料

    func name(for draft: SupplyDraft) -> String {
        supplyByID[draft.supplyID]?.name ?? "已删除的辅料"
    }

    func unit(for draft: SupplyDraft) -> String {
        supplyByID[draft.supplyID]?.unit ?? ""
    }

    func unitPrice(for draft: SupplyDraft) -> Double {
        supplyByID[draft.supplyID]?.unitPrice ?? 0
    }

    func availableQuantity(for supplyID: UUID) -> Double {
        supplyByID[supplyID]?.availableQuantity ?? 0
    }

    /// 同一辅料其它草稿行的合计用量
    func otherDraftQuantity(for draft: SupplyDraft) -> Double {
        guard let info = supplyByID[draft.supplyID] else { return 0 }
        let own = draft.quantity.isFinite ? max(0, draft.quantity) : 0
        return max(0, info.draftTotalQuantity - own)
    }
}

/// 作品新增 / 编辑（sheet）
struct WorkFormView: View {
    /// nil = 新增
    let work: Work?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @Query(sort: \Fabric.createdAt, order: .reverse) private var fabrics: [Fabric]
    @Query(sort: \Supply.createdAt, order: .reverse) private var supplies: [Supply]

    @State private var title: String
    @State private var madeAt: Date
    /// 制作时长拆成两个输入框：小时 / 分钟（保存时合成 durationMinutes）
    @State private var durationHours: Double
    @State private var durationMinutesPart: Double
    @State private var notes: String
    @State private var photoData: Data?
    @State private var photoPreview: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var fabricDrafts: [FabricDraft]
    @State private var supplyDrafts: [SupplyDraft]

    @State private var showFabricPicker = false
    @State private var showSupplyPicker = false
    @State private var showTitleError = false
    /// 用布行的长 / 宽或用量不合法时不再把「保存」禁用（禁用后点不动、也不知道错在哪）：
    /// 点按给出明确提示，关掉提示后滚到第一行标红的草稿
    @State private var showInvalidFabricAlert = false
    /// 校验失败时记下第一行不合法草稿的 id，供提示关闭后 scrollTo 定位
    @State private var firstInvalidDraftID: UUID?
    /// 防连点：sheet 收起动画期间「保存」仍能点，不加锁会插两条作品、扣两次库存
    @State private var isSaving = false
    /// 保存失败时告诉用户，而不是静默收起表单丢内容
    @State private var saveError: String?
    /// 点了「取消」后 0.05s 的延时会照常触发 performSave —— 用它挡住「取消却保存了」
    @State private var cancelled = false
    /// 选图后解码 / 压缩失败：明确提示，而不是让「选择照片」看起来没反应
    @State private var photoError: String?
    /// 选图任务的序号：连续快速换图时，先发起的任务可能后完成，
    /// 不加序号会让旧图覆盖刚选的新图
    @State private var photoTaskSeq = 0
    /// 照片正在读取 / 压缩：这期间保存会拿到旧照片（新增时干脆没图），必须挡住
    @State private var isProcessingPhoto = false

    @FocusState private var focusedField: Field?

    private enum Field { case title, notes }

    init(work: Work?) {
        self.work = work
        _title = State(initialValue: work?.title ?? "")
        // 旧库可能存过越界日期（R11 之前表单无范围）：打开编辑时先拉回合法区间，避免 DatePicker 显示越界值
        _madeAt = State(initialValue: WorkDateBounds.clamp(work?.madeAt ?? Date()))
        let minutes = work?.durationMinutes ?? 0
        _durationHours = State(initialValue: Double(minutes / 60))
        _durationMinutesPart = State(initialValue: Double(minutes % 60))
        _notes = State(initialValue: work?.notes ?? "")
        _photoData = State(initialValue: work?.photoData)
        _photoPreview = State(initialValue: nil)
        _photoItem = State(initialValue: nil)
        _fabricDrafts = State(initialValue: work?.fabricUsages.map { FabricDraft(usage: $0) } ?? [])
        _supplyDrafts = State(initialValue: work?.supplyUsages.map {
            SupplyDraft(supplyID: $0.supplyID, quantity: $0.quantity)
        } ?? [])
    }

    // MARK: - 预览快照（草稿只存 id，这里按 id 查表取实时数据）

    /// 同一块布被多行草稿引用时，按合计面积判断是否超出。
    /// 留 1e-6 cm² 容差：剩余面积是 Double 减出来的，用户照着精确值输入（如 54.54）时实际 Double 可能小 1e-14，
    /// 不该因此被判「超出剩余面积」而无法保存。
    private static let areaTolerance = 1e-6

    /// 当前表单的只读预览快照：body 里建一次，所有行 / 成本 / 校验共用。
    /// 草稿或作品快照一变，body 重算，快照随之重建一次（O(n)），行内不再重复扫描。
    private var preview: WorkFormPreview {
        WorkFormPreview(
            work: work,
            fabricDrafts: fabricDrafts,
            supplyDrafts: supplyDrafts,
            fabrics: fabrics,
            supplies: supplies,
            areaTolerance: Self.areaTolerance
        )
    }

    /// 选布弹窗只列可用且还有剩余的布。编辑时本作品正在用的布始终可选：
    /// 它的剩余可能正是被本作品扣成 0 的，或者就是被本作品「用后废弃」的，移除一行再加回来时不能消失
    private func isSelectable(_ fabric: Fabric) -> Bool {
        let usedByThisWork = work?.fabricUsages.contains { $0.fabricID == fabric.id } ?? false
        return usedByThisWork || (!fabric.isDiscarded && fabric.remainingAreaCm2 > 0)
    }

    // MARK: - 视图

    /// 标题行的滚动定位锚点（名称校验失败、提示关闭后滚回这里）
    private static let titleAnchor = "work-title-row"

    var body: some View {
        // 预览快照只在这里建一次：所有行 / 成本 / 校验共用，避免每行重建分组、重扫作品快照
        let preview = self.preview
        NavigationStack {
            // ScrollViewReader 仅用于校验失败后的滚动定位；Form 的布局与键盘避让保持原样
            ScrollViewReader { proxy in
                Form {
                    basicSection
                    fabricSection(preview)
                    supplySection(preview)
                    costSection(preview)
                }
                .navigationTitle(work == nil ? "新增作品" : "编辑作品")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            cancelled = true
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存", action: save)
                            // 不合法时保持可点：点按后提示原因并滚到标红的行；
                            // 真正能否保存由 performSave 的校验把关，口径不变
                            .disabled(isProcessingPhoto)
                    }
                }
                .alert("请给作品起个名字", isPresented: $showTitleError) {
                    Button("好", role: .cancel) {
                        // 提示关掉后回到表单顶部的名称行，用户不用自己翻回去找
                        withAnimation { proxy.scrollTo(Self.titleAnchor, anchor: .top) }
                    }
                }
                .alert("用布尺寸不合法", isPresented: $showInvalidFabricAlert) {
                    Button("好", role: .cancel) {
                        // 滚到第一行标红的草稿，红字说明就在那一行里
                        if let id = firstInvalidDraftID {
                            withAnimation { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                } message: {
                    Text("标红的长 / 宽需要长 × 宽大于 0，且合计不超过这块布的剩余面积。")
                }
                .alert("保存失败", isPresented: Binding(
                    get: { saveError != nil },
                    set: { if !$0 { saveError = nil } }
                )) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(saveError ?? "数据没有写入，请重试。")
                }
                .alert("照片处理失败", isPresented: Binding(
                    get: { photoError != nil },
                    set: { if !$0 { photoError = nil } }
                )) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(photoError ?? "")
                }
                .sheet(isPresented: $showFabricPicker) {
                    FabricPickerSheet(
                        fabrics: fabrics.filter { isSelectable($0) },
                        // 用同一份预览快照里的可用面积，不逐行重扫作品用量
                        availableArea: { (f: Fabric) in preview.availableArea(for: f.id) }
                    ) { fabric in
                        fabricDrafts.append(FabricDraft(fabricID: fabric.id))
                    }
                }
                .sheet(isPresented: $showSupplyPicker) {
                    SupplyPickerSheet(supplies: supplies) { supply in
                        supplyDrafts.append(SupplyDraft(supplyID: supply.id))
                    }
                }
                // 预览图改走列表同一条异步解码路径：主线程不再 synchronous 解大图。
                // 命中缓存直接显示；未命中先显示占位，后台解完再回填。
                // .task(id:) 会在 photoData 变化 / 视图消失时取消旧任务，取消后不回填，避免旧图覆盖新图。
                .task(id: photoData) {
                    guard let data = photoData else {
                        photoPreview = nil
                        return
                    }
                    let key = ThumbnailKey.make(data, maxSide: 120)
                    if let cached = ThumbnailLoader.shared.cachedImage(forKey: key) {
                        photoPreview = cached
                        return
                    }
                    photoPreview = nil
                    let image = await ThumbnailLoader.shared.image(forKey: key, data: data, maxSide: 120)
                    guard !Task.isCancelled else { return }
                    photoPreview = image
                }
                .onChange(of: photoItem) { _, item in
                    guard let item else { return }
                    // 立即清空选择：同一张图再选一次也能重新触发；同时给本次任务编号
                    photoItem = nil
                    photoTaskSeq &+= 1
                    let seq = photoTaskSeq
                    // 读取 / 解码 / 压缩完成前保存会把旧照片存进去，先竖旗挡住保存
                    isProcessingPhoto = true
                    Task { @MainActor in
                        guard let data = try? await item.loadTransferable(type: Data.self) else {
                            if seq == photoTaskSeq {
                                isProcessingPhoto = false
                                photoError = "照片读取失败，请重新选择。"
                            }
                            return
                        }
                        // 相册原图动辄几千万像素：解码 + 摆正 + 缩到 1200 都放后台，
                        // 在主线程做会卡住整屏、内存峰值也高（与布料表单同一处理）
                        let jpeg = await Task.detached(priority: .userInitiated) { () -> Data? in
                            guard let image = UIImage(data: data) else { return nil }
                            return ImageStore.jpegData(from: image)
                        }.value
                        // 期间又选了一张（或点了移除）：这次的结果已过期，丢弃，别覆盖新状态
                        guard seq == photoTaskSeq else { return }
                        guard let jpeg else {
                            isProcessingPhoto = false
                            photoError = "照片处理失败，请重新选择。"
                            return
                        }
                        photoData = jpeg
                        isProcessingPhoto = false
                    }
                }
            }
        }
    }

    // MARK: 作品

    private var basicSection: some View {
        Section("作品") {
            HStack(alignment: .top, spacing: 12) {
                photoPreviewView
                VStack(alignment: .leading, spacing: 10) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(photoData == nil ? "选择照片" : "更换照片", systemImage: "photo")
                    }
                    if photoData != nil {
                        Button(role: .destructive) {
                            // 让还在读取 / 压缩的那次选择作废：否则照片移除后，在途任务完成时
                            // 又会把新选的图写回 photoData，看起来「删了又自己回来了」
                            photoTaskSeq &+= 1
                            isProcessingPhoto = false
                            photoData = nil
                        } label: {
                            Label("移除", systemImage: "trash")
                        }
                    }
                    Text("可不选").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 4)

            TextField("标题", text: $title)
                .focused($focusedField, equals: .title)
                .submitLabel(.done)
                .id(Self.titleAnchor)
            // 与备份导入的 madeAt 清洗同一口径：最早 1900-01-01（保留旧衣年份），最晚当前 + 10 年；
            // performSave 里还会再夹一次，旧库越界值也会被拉回范围
            DatePicker(
                "制作日期",
                selection: $madeAt,
                in: WorkDateBounds.earliestMadeAt...WorkDateBounds.latestMadeAt,
                displayedComponents: .date
            )
            durationRow
            TextField("备注", text: $notes, axis: .vertical)
                .lineLimit(2...6)
                .focused($focusedField, equals: .notes)
        }
    }

    /// 「制作时长 …… [小时] [分钟]」——标签在左，两个数字框在右
    private var durationRow: some View {
        HStack(spacing: 8) {
            Text("制作时长")
            Spacer(minLength: 12)
            DecimalField(title: "", value: $durationHours, unit: "小时")
                .frame(width: 104)
            DecimalField(title: "", value: $durationMinutesPart, unit: "分钟")
                .frame(width: 104)
        }
    }

    /// 制作时长上限：按 100 年算（分钟）。与导入清洗同一口径，
    /// 挡住「时长框连打一串 9」存成 Int.max 后在列表合计 / 布局上出怪相
    private static let maxDurationMinutes = 60 * 24 * 365 * 100

    /// 合成总分钟数（小时、分钟各自的小数按整数截断，负数 / NaN / inf 按 0）。
    /// 不能直接写 Int(durationHours)：数字键盘连打 20 个 9 时 Double 超出 Int 范围会直接崩溃，
    /// Int(hours) * 60 在小时数很大时也会整数溢出；所以先在 Double 里截断、合成，再安全转 Int。
    private var totalDurationMinutes: Int {
        let h = durationHours.isFinite ? max(0, durationHours).rounded(.towardZero) : 0
        let m = durationMinutesPart.isFinite ? max(0, durationMinutesPart).rounded(.towardZero) : 0
        let total = h * 60 + m
        // Double(Int.max) 向上取整到 2^63，用 < 才能保证 Int(total) 不陷阱
        guard total.isFinite, total < Double(Int.max) else { return Self.maxDurationMinutes }
        return min(Int(total), Self.maxDurationMinutes)
    }

    @ViewBuilder
    private var photoPreviewView: some View {
        if let photoPreview {
            Image(uiImage: photoPreview)
                .resizable()
                .scaledToFill()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(.secondarySystemFill))
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
            .frame(width: 72, height: 72)
        }
    }

    // MARK: 用布

    private func fabricSection(_ preview: WorkFormPreview) -> some View {
        Section {
            if fabricDrafts.isEmpty {
                Text("还没有添加用布")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach($fabricDrafts) { $draft in
                let reason = preview.invalidReason(for: draft)
                FabricDraftRow(
                    draft: $draft,
                    name: preview.name(for: draft),
                    pricePerCm2: preview.pricePerCm2(for: draft),
                    availableArea: preview.availableArea(for: draft.fabricID),
                    scrapArea: preview.scrapArea(for: draft),
                    invalid: reason != nil,
                    invalidHint: reason
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        fabricDrafts.removeAll { $0.id == draft.id }
                    } label: {
                        Label("移除", systemImage: "trash")
                    }
                }
                // 校验失败后 scrollTo 的锚点（每行草稿自己的 id）
                .id(draft.id)
            }
            Button {
                showFabricPicker = true
            } label: {
                Label("添加用布", systemImage: "plus")
            }
        } header: {
            Text("用布")
        } footer: {
            if preview.hasInvalidFabricInput {
                Text("有标红的长 / 宽不合法（长 × 宽需大于 0，且不能超过这块布的剩余面积），调整后才能保存")
            }
        }
    }

    // MARK: 辅料

    private func supplySection(_ preview: WorkFormPreview) -> some View {
        Section {
            if supplyDrafts.isEmpty {
                Text("还没有添加辅料")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach($supplyDrafts) { $draft in
                SupplyDraftRow(
                    draft: $draft,
                    name: preview.name(for: draft),
                    unit: preview.unit(for: draft),
                    unitPrice: preview.unitPrice(for: draft),
                    availableQuantity: preview.availableQuantity(for: draft.supplyID),
                    otherDraftQuantity: preview.otherDraftQuantity(for: draft)
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        supplyDrafts.removeAll { $0.id == draft.id }
                    } label: {
                        Label("移除", systemImage: "trash")
                    }
                }
            }
            Button {
                showSupplyPicker = true
            } label: {
                Label("添加辅料", systemImage: "plus")
            }
        } header: {
            Text("辅料")
        }
    }

    // MARK: 成本

    private func costSection(_ preview: WorkFormPreview) -> some View {
        Section("成本") {
            LabeledContent("布料", value: Fmt.money(preview.fabricCost))
            LabeledContent("废弃损耗", value: Fmt.money(preview.scrapCost))
            LabeledContent("辅料", value: Fmt.money(preview.supplyCost))
            LabeledContent {
                Text(Fmt.money(preview.totalCost))
                    .font(.body.weight(.semibold))
            } label: {
                Text("合计")
                    .font(.body.weight(.semibold))
            }
        }
    }

    // MARK: - 保存

    private func save() {
        guard !isSaving, !isProcessingPhoto else { return }
        isSaving = true
        // 先收起键盘，让输入法把还没提交的字写进 @State，再读
        focusedField = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard !cancelled else { return }
            performSave()
        }
    }

    private func performSave() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showTitleError = true
            isSaving = false
            return
        }
        // 与 body 共用同一套 O(n) 快照；校验口径、提示文案保持不变
        let preview = self.preview
        guard !preview.hasInvalidFabricInput else {
            isSaving = false
            // 之前是禁用「保存」：用户点不动，而标红行 / footer 提示可能已在屏幕外。
            // 现在可点 → 明确提示原因，关掉提示后滚到第一行标红的草稿
            firstInvalidDraftID = fabricDrafts.first { preview.invalidReason(for: $0) != nil }?.id
            showInvalidFabricAlert = true
            return
        }
        // 设置页「清空作品」后仍停留在已删作品的详情页、又从那里点进编辑时，work 已不在库里。
        // 对已删对象写属性会被静默丢弃，但 revert / apply 仍会按旧用量改库存并写盘——作品没保存，
        // 布料面积和辅料库存却变了。这里如实报错，不假装保存成功
        if let work, work.isDeleted || work.modelContext == nil {
            isSaving = false
            saveError = "这件作品已经被删除，无法保存。"
            return
        }
        // 与导入侧 safeMadeAt 同一口径：保留 1900 年后的旧衣年份，未来最多 10 年
        let madeAt = WorkDateBounds.clamp(self.madeAt)

        if let work {
            // 先把旧用量还回库存，再按新的草稿重新扣
            work.revertFromInventory(context: context)
            work.title = trimmed
            work.madeAt = madeAt
            work.durationMinutes = totalDurationMinutes
            work.notes = notes
            work.photoData = photoData
            work.fabricUsages = makeFabricUsages(preview)
            work.supplyUsages = makeSupplyUsages(preview)
            work.applyToInventory(context: context)
        } else {
            let newWork = Work(
                title: trimmed,
                madeAt: madeAt,
                durationMinutes: totalDurationMinutes,
                photoData: photoData,
                notes: notes,
                fabricUsages: makeFabricUsages(preview),
                supplyUsages: makeSupplyUsages(preview)
            )
            context.insert(newWork)
            newWork.applyToInventory(context: context)
        }
        do {
            try context.save()
        } catch {
            // 保存失败时把库存扣减 / 作品改动一起撤回，否则这些半截改动会留在 context 里被下一次 save 写进库。
            // 不能 dismiss：用户填的整张表单会凭空消失，重新点保存即可再试。
            context.rollback()
            isSaving = false
            saveError = "保存失败，请重试。"
            return
        }
        dismiss()
    }

    /// 必须在 applyToInventory 之前算快照：此时布料剩余面积还是「用之前」的值。
    /// 同一块布的余料只在第一行勾了「用后废弃」的草稿上计一次，与成本预览 scrapArea 一致。
    /// 合计与归属都读 body 同一套快照，保存时不再逐行重扫草稿。
    private func makeFabricUsages(_ preview: WorkFormPreview) -> [FabricUsage] {
        fabricDrafts.map { draft in
            let discarded: Double
            if draft.discard, preview.ownsScrap(draft) {
                if let remaining = preview.remainingArea(for: draft.fabricID) {
                    // 剩余面积可能是旧库留下的非有限值，快照里已按 0 处理，别让废弃成本算成 NaN
                    discarded = max(0, remaining - preview.usedArea(for: draft.fabricID))
                } else {
                    // 布料已被删掉，剩余面积无从得知：沿用原快照里的废弃面积，不让损耗成本凭空变成 0
                    discarded = preview.discardedAreaFallback(for: draft.fabricID) ?? 0
                }
            } else {
                discarded = 0
            }
            // 负长宽相乘会得正面积、绕过表单校验；非有限值也会污染成本计算。写快照前再夹一次
            let length = draft.lengthCm.isFinite ? max(0, draft.lengthCm) : 0
            let width = draft.widthCm.isFinite ? max(0, draft.widthCm) : 0
            let unitPrice = preview.pricePerCm2(for: draft)
            let price = unitPrice.isFinite ? max(0, unitPrice) : 0
            return FabricUsage(
                fabricID: draft.fabricID,
                fabricName: preview.name(for: draft),
                areaCm2: length * width,
                lengthCm: length,
                widthCm: width,
                pricePerCm2: price,
                discardRemaining: draft.discard,
                discardedAreaCm2: discarded.isFinite ? max(0, discarded) : 0
            )
        }
    }

    private func makeSupplyUsages(_ preview: WorkFormPreview) -> [SupplyUsage] {
        supplyDrafts.map { draft in
            // 外接键盘能输入负数 / inf：数量无意义，按 0 记，避免成本为负、库存反向增加
            let quantity = draft.quantity.isFinite ? max(0, draft.quantity) : 0
            // 单价同理：历史库 / 手改备份里的非有限值不能让整件作品成本变成 NaN
            let rawPrice = preview.unitPrice(for: draft)
            let unitPrice = rawPrice.isFinite ? max(0, rawPrice) : 0
            return SupplyUsage(
                supplyID: draft.supplyID,
                supplyName: preview.name(for: draft),
                unit: preview.unit(for: draft),
                quantity: quantity,
                unitPrice: unitPrice
            )
        }
    }
}

// MARK: - 草稿行

private struct FabricDraftRow: View {
    @Binding var draft: FabricDraft
    let name: String
    let pricePerCm2: Double
    let availableArea: Double
    /// 「用后废弃」计入成本的余料面积（由表单按同一块布的合计用量算好传进来，和保存的快照一致）
    let scrapArea: Double
    let invalid: Bool
    /// 校验失败的具体原因（尺寸不合法 / 超出剩余面积）
    let invalidHint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text("剩余 \(Fmt.area(availableArea)) · \(Fmt.pricePerM2(pricePerCm2))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Fmt.money(draft.areaCm2 * pricePerCm2))
                    .font(.body.weight(.semibold))
            }

            // 长 × 宽 自动算面积，不用再手填面积
            HStack(spacing: 12) {
                NumberInputRow(label: "长", value: $draft.lengthCm, unit: "cm", invalid: invalid)
                NumberInputRow(label: "宽", value: $draft.widthCm, unit: "cm", invalid: invalid)
            }
            LabeledContent("面积") {
                Text("= \(Fmt.number(draft.areaCm2, maxDigits: 0)) cm²")
                    .monospacedDigit()
                    .foregroundStyle(invalid ? Color.red : Color.primary)
            }
            if let invalidHint {
                Text(invalidHint)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Toggle("用后废弃这块布", isOn: $draft.discard)
                .font(.subheadline)
            if draft.discard {
                Text("剩余 \(Fmt.number(scrapArea, maxDigits: 0)) cm²（\(Fmt.money(scrapArea * pricePerCm2))）将计入本作品成本")
                    .font(.caption)
                    .foregroundStyle(Theme.scrapColor)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct SupplyDraftRow: View {
    @Binding var draft: SupplyDraft
    let name: String
    let unit: String
    let unitPrice: Double
    let availableQuantity: Double
    /// 同一辅料其它草稿行的合计用量（用于「合计超库存」提示）
    let otherDraftQuantity: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text("\(Fmt.money(unitPrice))/\(unit) · 可用 \(Fmt.number(availableQuantity)) \(unit)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Fmt.money(draft.quantity * unitPrice))
                    .font(.body.weight(.semibold))
            }

            NumberInputRow(label: "数量", value: $draft.quantity, unit: unit)
            let currentQuantity = draft.quantity.isFinite ? max(0, draft.quantity) : 0
            if currentQuantity + otherDraftQuantity > availableQuantity {
                Text("合计超过了现有库存（\(Fmt.number(availableQuantity)) \(unit)），仍可保存，库存会记为 0")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }
}
