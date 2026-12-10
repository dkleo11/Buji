import SwiftUI

/// 「标签 …… 数字框 单位」一行，辅料表单 / 计算器 / 作品表单共用
struct NumberInputRow: View {
    let label: String
    @Binding var value: Double
    var unit: String? = nil
    /// 输入不合法时标红
    var invalid: Bool = false

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            DecimalField(title: "", value: $value, unit: unit)
                .foregroundStyle(invalid ? Color.red : Color.primary)
                .frame(maxWidth: 200)
        }
    }
}

/// 选布弹窗：只列可用且还有剩余面积的布
struct FabricPickerSheet: View {
    let fabrics: [Fabric]
    /// 行内「剩余」显示值。编辑作品时传入表单算出的可用面积：被本作品用光 / 废弃的布库存剩余是 0，
    /// 但保存时会先还回去，实际还能用；不传则显示库存剩余
    var availableArea: ((Fabric) -> Double)? = nil
    let onSelect: (Fabric) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if fabrics.isEmpty {
                    VStack {
                        Spacer(minLength: 0)
                        EmptyStateView(icon: "square.stack.3d.up.fill", title: "没有可用的布料", message: "布料都用完或已废弃了，先去「布料」里添加一块吧")
                        Spacer(minLength: 0)
                    }
                } else {
                    List {
                        ForEach(fabrics) { fabric in
                            Button {
                                onSelect(fabric)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Circle()
                                        .fill(fabric.swatchColor)
                                        .frame(width: 16, height: 16)
                                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(fabric.name)
                                            .foregroundStyle(.primary)
                                        Text("\(fabric.colorName) · \(fabric.patternValue.rawValue) · 剩余 \(Fmt.area(availableArea?(fabric) ?? fabric.remainingAreaCm2))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("选择布料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

/// 选辅料弹窗
struct SupplyPickerSheet: View {
    let supplies: [Supply]
    let onSelect: (Supply) -> Void

    @Environment(\.dismiss) private var dismiss

    /// 与 WorkFormView 的可用量 / 单价口径一致：旧库的负库存、负单价按 0 显示
    private func sanitized(_ v: Double) -> Double { v.isFinite ? max(0, v) : 0 }

    var body: some View {
        NavigationStack {
            Group {
                if supplies.isEmpty {
                    VStack {
                        Spacer(minLength: 0)
                        EmptyStateView(icon: "scissors", title: "还没有辅料", message: "先去「辅料」里添加纽扣、拉链、花边，再来记录用量")
                        Spacer(minLength: 0)
                    }
                } else {
                    List {
                        ForEach(supplies) { supply in
                            Button {
                                onSelect(supply)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(supply.name)
                                            .foregroundStyle(.primary)
                                        Text("\(Fmt.money(sanitized(supply.unitPrice)))/\(supply.unit) · 库存 \(Fmt.number(sanitized(supply.stockQuantity))) \(supply.unit)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("选择辅料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
