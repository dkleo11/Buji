import SwiftUI
import SwiftData

/// 辅料新增 / 编辑（sheet）
struct SupplyFormView: View {
    /// nil = 新增
    let supply: Supply?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var name: String
    @State private var unit: SupplyUnit
    @State private var unitPrice: Double
    @State private var quantity: Double
    @State private var notes: String

    @FocusState private var focusedField: Field?
    @State private var showNameError = false
    /// 防连点：保存到收起动画之间按钮仍可点，重复插入会多一条辅料
    @State private var isSaving = false
    /// 保存失败时告诉用户，而不是静默收起表单丢内容
    @State private var saveError: String?
    /// 点了「取消」后 0.05s 的延时会照常触发 performSave —— 用它挡住「取消却保存了」
    @State private var cancelled = false

    private enum Field { case name, notes }

    init(supply: Supply?) {
        self.supply = supply
        _name = State(initialValue: supply?.name ?? "")
        _unit = State(initialValue: supply?.unitValue ?? .meter)
        _unitPrice = State(initialValue: supply?.unitPrice ?? 0)
        _quantity = State(initialValue: supply?.stockQuantity ?? 0)
        _notes = State(initialValue: supply?.notes ?? "")
    }

    private var stockCost: Double { unitPrice * quantity }

    var body: some View {
        NavigationStack {
            Form {
                Section("辅料") {
                    TextField("名称", text: $name)
                        .focused($focusedField, equals: .name)
                        .submitLabel(.done)
                    Picker("单位", selection: $unit) {
                        ForEach(SupplyUnit.allCases) { u in
                            Text(u.rawValue).tag(u)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("数量与价格") {
                    NumberInputRow(label: "单价", value: $unitPrice, unit: "¥/\(unit.rawValue)")
                    NumberInputRow(label: "现有数量", value: $quantity, unit: unit.rawValue)
                    LabeledContent("库存总成本") {
                        Text(Fmt.money(stockCost))
                            .font(.body.weight(.semibold))
                    }
                }

                Section("备注") {
                    TextField("比如：白色树脂纽扣，买了 50 个", text: $notes, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focusedField, equals: .notes)
                }
            }
            .navigationTitle(supply == nil ? "新增辅料" : "编辑辅料")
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
                }
            }
            .alert("请填写辅料名称", isPresented: $showNameError) {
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
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSaving = false
            showNameError = true
            return
        }
        // 外接键盘 / 粘贴可以输入负数或 inf，单价和数量都不该是
        let price = unitPrice.isFinite ? max(0, unitPrice) : 0
        let qty = quantity.isFinite ? max(0, quantity) : 0
        if let supply {
            supply.name = trimmed
            supply.unitValue = unit
            supply.unitPrice = price
            supply.stockQuantity = qty
            supply.notes = notes
        } else {
            context.insert(Supply(name: trimmed, unit: unit, unitPrice: price, stockQuantity: qty, notes: notes))
        }
        do {
            try context.save()
        } catch {
            // 保存失败时撤回这次改动，保留表单让用户重试
            context.rollback()
            isSaving = false
            saveError = "保存失败，请重试。"
            return
        }
        dismiss()
    }
}
