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

    @FocusState private var focusedField: Field?

    private enum Field { case title, notes }

    init(work: Work?) {
        self.work = work
        _title = State(initialValue: work?.title ?? "")
        _madeAt = State(initialValue: work?.madeAt ?? Date())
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

    // MARK: - 查库（草稿只存 id，这里按 id 找对象取实时数据）

    private func fabric(for id: UUID) -> Fabric? { fabrics.first { $0.id == id } }
    private func supply(for id: UUID) -> Supply? { supplies.first { $0.id == id } }

    /// 编辑时：本作品原先从这块布扣掉的面积（保存前 revertFromInventory 会还回去的量）。
    /// 「用后废弃」的行连废弃掉的余料一起算：applyToInventory 扣的是 areaCm2 + discardedAreaCm2，
    /// 这里少算 discardedAreaCm2 的话，被本作品废弃的布在表单里可用面积就只剩本行用量，
    /// 余料预览变成 0、用量也加不上去，而保存时快照却按整块布算，前后对不上。
    private func areaAlreadyUsed(_ fabricID: UUID) -> Double {
        (work?.fabricUsages ?? [])
            .filter { $0.fabricID == fabricID }
            .reduce(0) { $0 + $1.areaCm2 + ($1.discardRemaining ? $1.discardedAreaCm2 : 0) }
    }

    /// 这次能用到的面积 = 当前剩余 + 本作品原先扣掉的，上限是布料原面积
    /// （与 revertFromInventory 的 min(originalAreaCm2, …) 一致，保存时快照就是按还回去后的剩余算的）。
    /// 布料已被删时无从得知原面积，只退回本作品原先扣掉的量。
    /// 库里的值若因旧版本 bug 出现过 NaN / inf，一律按 0，别让非有限值污染校验和快照。
    private func availableArea(for fabricID: UUID) -> Double {
        let returned = areaAlreadyUsed(fabricID)
        guard let fabric = fabric(for: fabricID) else {
            return returned.isFinite ? max(0, returned) : 0
        }
        let base = fabric.remainingAreaCm2.isFinite ? fabric.remainingAreaCm2 : 0
        let original = fabric.originalAreaCm2.isFinite ? fabric.originalAreaCm2 : 0
        let value = min(original, base + returned)
        return value.isFinite ? max(0, value) : 0
    }

    private func quantityAlreadyUsed(_ supplyID: UUID) -> Double {
        (work?.supplyUsages ?? [])
            .filter { $0.supplyID == supplyID }
            .reduce(0) { $0 + $1.quantity }
    }

    private func availableQuantity(for supplyID: UUID) -> Double {
        // 旧版本 / 手改备份可能把 NaN / inf / 负数写进库存，非有限值按 0，别让它污染「超库存」提示
        let stock = supply(for: supplyID)?.stockQuantity ?? 0
        let base = stock.isFinite ? max(0, stock) : 0
        let returned = quantityAlreadyUsed(supplyID)
        let value = base + (returned.isFinite ? max(0, returned) : 0)
        return value.isFinite ? value : 0
    }

    /// 选布弹窗只列可用且还有剩余的布。编辑时本作品正在用的布始终可选：
    /// 它的剩余可能正是被本作品扣成 0 的，或者就是被本作品「用后废弃」的，移除一行再加回来时不能消失
    private func isSelectable(_ fabric: Fabric) -> Bool {
        let usedByThisWork = work?.fabricUsages.contains { $0.fabricID == fabric.id } ?? false
        return usedByThisWork || (!fabric.isDiscarded && fabric.remainingAreaCm2 > 0)
    }

    /// 布料 / 辅料已被删掉时，退回原快照里的数据，不让成本凭空变成 0
    private func originalFabricUsage(_ draft: FabricDraft) -> FabricUsage? {
        work?.fabricUsages.first { $0.fabricID == draft.fabricID }
    }
    private func originalSupplyUsage(_ draft: SupplyDraft) -> SupplyUsage? {
        work?.supplyUsages.first { $0.supplyID == draft.supplyID }
    }

    private func fabricName(_ draft: FabricDraft) -> String {
        fabric(for: draft.fabricID)?.name ?? originalFabricUsage(draft)?.fabricName ?? "已删除的布料"
    }
    private func pricePerCm2(_ draft: FabricDraft) -> Double {
        // 编辑已有作品时沿用保存时的价格快照：布料之后改价不该改写历史作品成本。
        // 同一块布的所有草稿共用该作品的第一条快照价，保证行间一致；新增的布才用当前价。
        if let original = work?.fabricUsages.first(where: { $0.fabricID == draft.fabricID }) {
            return original.pricePerCm2.isFinite ? max(0, original.pricePerCm2) : 0
        }
        let current = fabric(for: draft.fabricID)?.pricePerCm2 ?? 0
        return current.isFinite ? max(0, current) : 0
    }
    private func supplyName(_ draft: SupplyDraft) -> String {
        supply(for: draft.supplyID)?.name ?? originalSupplyUsage(draft)?.supplyName ?? "已删除的辅料"
    }
    private func supplyUnit(_ draft: SupplyDraft) -> String {
        supply(for: draft.supplyID)?.unit ?? originalSupplyUsage(draft)?.unit ?? ""
    }
    private func supplyPrice(_ draft: SupplyDraft) -> Double {
        supply(for: draft.supplyID)?.unitPrice ?? originalSupplyUsage(draft)?.unitPrice ?? 0
    }

    // MARK: - 成本预览

    /// 本作品在这块布上一共要用掉多少面积（多行草稿合计）
    private func usedArea(for fabricID: UUID) -> Double {
        fabricDrafts.filter { $0.fabricID == fabricID }.reduce(0) { $0 + $1.areaCm2 }
    }

    /// 同一块布的余料只归属第一行勾了「用后废弃」的草稿：多行重复勾选不能把同一份余料计两次成本
    private func ownsScrap(_ draft: FabricDraft) -> Bool {
        fabricDrafts.first { $0.fabricID == draft.fabricID && $0.discard }?.id == draft.id
    }

    /// 「用后废弃」计入成本的余料面积 = 这次能用的面积 − 这块布所有草稿的合计用量
    private func scrapArea(_ draft: FabricDraft) -> Double {
        guard draft.discard, ownsScrap(draft) else { return 0 }
        return max(0, availableArea(for: draft.fabricID) - usedArea(for: draft.fabricID))
    }

    private var fabricCost: Double {
        fabricDrafts.reduce(0) { $0 + $1.areaCm2 * pricePerCm2($1) }
    }
    private var scrapCost: Double {
        fabricDrafts.reduce(0) { $0 + scrapArea($1) * pricePerCm2($1) }
    }
    private var supplyCost: Double {
        supplyDrafts.reduce(0) { $0 + $1.quantity * supplyPrice($1) }
    }
    private var totalCost: Double { fabricCost + scrapCost + supplyCost }

    // MARK: - 校验

    /// 同一块布被多行草稿引用时，按合计面积判断是否超出。
    /// 留 1e-6 cm² 容差：剩余面积是 Double 减出来的，用户照着精确值输入（如 54.54）时实际 Double 可能小 1e-14，
    /// 不该因此被判「超出剩余面积」而无法保存。
    private static let areaTolerance = 1e-6

    private var overUsedFabricIDs: Set<UUID> {
        let totals = Dictionary(grouping: fabricDrafts, by: \.fabricID)
            .mapValues { $0.reduce(0) { $0 + $1.areaCm2 } }
        return Set(totals.filter { $0.value > availableArea(for: $0.key) + Self.areaTolerance }.keys)
    }

    private func invalidReason(_ draft: FabricDraft) -> String? {
        guard draft.lengthCm.isFinite, draft.lengthCm > 0,
              draft.widthCm.isFinite, draft.widthCm > 0 else {
            return "请输入大于 0 的长和宽"
        }
        if overUsedFabricIDs.contains(draft.fabricID) {
            return "超出了这块布的剩余面积"
        }
        return nil
    }

    private func isInvalid(_ draft: FabricDraft) -> Bool {
        invalidReason(draft) != nil
    }

    private var hasInvalidFabricInput: Bool {
        fabricDrafts.contains { isInvalid($0) }
    }

    // MARK: - 视图

    var body: some View {
        NavigationStack {
            Form {
                basicSection
                fabricSection
                supplySection
                costSection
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
                        .disabled(hasInvalidFabricInput)
                }
            }
            .alert("请给作品起个名字", isPresented: $showTitleError) {
                Button("好", role: .cancel) {}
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
                    availableArea: { (f: Fabric) in availableArea(for: f.id) }
                ) { fabric in
                    fabricDrafts.append(FabricDraft(fabricID: fabric.id))
                }
            }
            .sheet(isPresented: $showSupplyPicker) {
                SupplyPickerSheet(supplies: supplies) { supply in
                    supplyDrafts.append(SupplyDraft(supplyID: supply.id))
                }
            }
            .onChange(of: photoData, initial: true) { _, data in
                photoPreview = data.flatMap { ImageStore.thumbnail(from: $0, maxSide: 120) }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                // 立即清空选择：同一张图再选一次也能重新触发；同时给本次任务编号
                photoItem = nil
                photoTaskSeq &+= 1
                let seq = photoTaskSeq
                Task { @MainActor in
                    guard let data = try? await item.loadTransferable(type: Data.self) else {
                        if seq == photoTaskSeq { photoError = "照片读取失败，请重新选择。" }
                        return
                    }
                    // 相册原图动辄几千万像素：解码 + 摆正 + 缩到 1200 都放后台，
                    // 在主线程做会卡住整屏、内存峰值也高（与布料表单同一处理）
                    let jpeg = await Task.detached(priority: .userInitiated) { () -> Data? in
                        guard let image = UIImage(data: data) else { return nil }
                        return ImageStore.jpegData(from: image)
                    }.value
                    // 期间又选了一张：这次的结果已过期，丢弃，别覆盖新图
                    guard seq == photoTaskSeq else { return }
                    guard let jpeg else {
                        photoError = "照片处理失败，请重新选择。"
                        return
                    }
                    photoData = jpeg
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
            DatePicker("制作日期", selection: $madeAt, displayedComponents: .date)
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

    private var fabricSection: some View {
        Section {
            if fabricDrafts.isEmpty {
                Text("还没有添加用布")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach($fabricDrafts) { $draft in
                FabricDraftRow(
                    draft: $draft,
                    name: fabricName(draft),
                    pricePerCm2: pricePerCm2(draft),
                    availableArea: availableArea(for: draft.fabricID),
                    scrapArea: scrapArea(draft),
                    invalid: isInvalid(draft),
                    invalidHint: invalidReason(draft)
                )
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        fabricDrafts.removeAll { $0.id == draft.id }
                    } label: {
                        Label("移除", systemImage: "trash")
                    }
                }
            }
            Button {
                showFabricPicker = true
            } label: {
                Label("添加用布", systemImage: "plus")
            }
        } header: {
            Text("用布")
        } footer: {
            if hasInvalidFabricInput {
                Text("有标红的长 / 宽不合法（长 × 宽需大于 0，且不能超过这块布的剩余面积），调整后才能保存")
            }
        }
    }

    // MARK: 辅料

    private var supplySection: some View {
        Section {
            if supplyDrafts.isEmpty {
                Text("还没有添加辅料")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach($supplyDrafts) { $draft in
                SupplyDraftRow(
                    draft: $draft,
                    name: supplyName(draft),
                    unit: supplyUnit(draft),
                    unitPrice: supplyPrice(draft),
                    availableQuantity: availableQuantity(for: draft.supplyID)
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

    private var costSection: some View {
        Section("成本") {
            LabeledContent("布料", value: Fmt.money(fabricCost))
            LabeledContent("废弃损耗", value: Fmt.money(scrapCost))
            LabeledContent("辅料", value: Fmt.money(supplyCost))
            LabeledContent {
                Text(Fmt.money(totalCost))
                    .font(.body.weight(.semibold))
            } label: {
                Text("合计")
                    .font(.body.weight(.semibold))
            }
        }
    }

    // MARK: - 保存

    private func save() {
        guard !isSaving else { return }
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
        guard !hasInvalidFabricInput else {
            isSaving = false
            return
        }

        if let work {
            // 先把旧用量还回库存，再按新的草稿重新扣
            work.revertFromInventory(context: context)
            work.title = trimmed
            work.madeAt = madeAt
            work.durationMinutes = totalDurationMinutes
            work.notes = notes
            work.photoData = photoData
            work.fabricUsages = makeFabricUsages()
            work.supplyUsages = makeSupplyUsages()
            work.applyToInventory(context: context)
        } else {
            let newWork = Work(
                title: trimmed,
                madeAt: madeAt,
                durationMinutes: totalDurationMinutes,
                photoData: photoData,
                notes: notes,
                fabricUsages: makeFabricUsages(),
                supplyUsages: makeSupplyUsages()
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
    private func makeFabricUsages() -> [FabricUsage] {
        let usedByFabric = Dictionary(grouping: fabricDrafts, by: \.fabricID)
            .mapValues { drafts in drafts.reduce(0) { $0 + $1.areaCm2 } }
        return fabricDrafts.map { draft in
            let discarded: Double
            if draft.discard, ownsScrap(draft) {
                if let fabric = fabric(for: draft.fabricID) {
                    // 剩余面积可能是旧库留下的非有限值，按 0 处理，别让废弃成本算成 NaN
                    let remaining = fabric.remainingAreaCm2.isFinite ? max(0, fabric.remainingAreaCm2) : 0
                    discarded = max(0, remaining - (usedByFabric[draft.fabricID] ?? 0))
                } else {
                    // 布料已被删掉，剩余面积无从得知：沿用原快照里的废弃面积，不让损耗成本凭空变成 0
                    discarded = originalFabricUsage(draft)?.discardedAreaCm2 ?? 0
                }
            } else {
                discarded = 0
            }
            // 负长宽相乘会得正面积、绕过表单校验；非有限值也会污染成本计算。写快照前再夹一次
            let length = draft.lengthCm.isFinite ? max(0, draft.lengthCm) : 0
            let width = draft.widthCm.isFinite ? max(0, draft.widthCm) : 0
            let unitPrice = pricePerCm2(draft)
            let price = unitPrice.isFinite ? max(0, unitPrice) : 0
            return FabricUsage(
                fabricID: draft.fabricID,
                fabricName: fabricName(draft),
                areaCm2: length * width,
                lengthCm: length,
                widthCm: width,
                pricePerCm2: price,
                discardRemaining: draft.discard,
                discardedAreaCm2: discarded.isFinite ? max(0, discarded) : 0
            )
        }
    }

    private func makeSupplyUsages() -> [SupplyUsage] {
        supplyDrafts.map { draft in
            // 外接键盘能输入负数 / inf：数量无意义，按 0 记，避免成本为负、库存反向增加
            let quantity = draft.quantity.isFinite ? max(0, draft.quantity) : 0
            // 单价同理：历史库 / 手改备份里的非有限值不能让整件作品成本变成 NaN
            let rawPrice = supplyPrice(draft)
            let unitPrice = rawPrice.isFinite ? max(0, rawPrice) : 0
            return SupplyUsage(
                supplyID: draft.supplyID,
                supplyName: supplyName(draft),
                unit: supplyUnit(draft),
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
            if draft.quantity > availableQuantity {
                Text("超过了现有库存（\(Fmt.number(availableQuantity)) \(unit)），仍可保存，库存会记为 0")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }
}
