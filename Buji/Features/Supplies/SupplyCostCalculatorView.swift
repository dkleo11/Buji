import SwiftUI
import SwiftData

/// 成本计算器的数值口径：非有限 / 负数按 0，乘积溢出按 0。
/// 单价可能来自旧库（手改备份 / 老版本）里带 NaN、inf 或负数的 Supply；
/// 数量也可能被外接键盘 / 粘贴输成负数——直接相乘会把「¥-50」「¥0（NaN 兜底）」
/// 和输入框里的数字对不上地显示出来。
enum SupplyCostMath {
    static func nonNegative(_ v: Double) -> Double {
        v.isFinite ? max(0, v) : 0
    }

    static func total(unitPrice: Double, quantity: Double) -> Double {
        let value = nonNegative(unitPrice) * nonNegative(quantity)
        return value.isFinite ? value : 0
    }
}

/// 辅料成本快速计算（sheet，纯本地状态，不写库）
struct SupplyCostCalculatorView: View {
    @Query(sort: \Supply.createdAt, order: .reverse) private var supplies: [Supply]
    @Environment(\.dismiss) private var dismiss

    /// nil = 手动输入
    @State private var selectedSupplyID: UUID?
    @State private var unit: SupplyUnit = .meter
    @State private var unitPrice: Double = 0
    @State private var quantity: Double = 0

    private var total: Double {
        SupplyCostMath.total(unitPrice: unitPrice, quantity: quantity)
    }

    /// 等式里的乘数：与 total 用同一份净化值；显示用精确回显，
    /// 避免四舍五入把 0.004 显示成 0、0.005 显示成 0.01，导致「成本」与等式对不上
    private var shownUnitPrice: Double { SupplyCostMath.nonNegative(unitPrice) }
    private var shownQuantity: Double { SupplyCostMath.nonNegative(quantity) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("从辅料中选择", selection: $selectedSupplyID) {
                        Text("手动输入").tag(UUID?.none)
                        ForEach(supplies) { supply in
                            Text(supply.name).tag(Optional(supply.id))
                        }
                    }
                }

                Section("计算") {
                    Picker("单位", selection: $unit) {
                        ForEach(SupplyUnit.allCases) { u in
                            Text(u.rawValue).tag(u)
                        }
                    }
                    .pickerStyle(.segmented)
                    // 换了辅料就重建这一行，让数字框重新读入带出的单价
                    NumberInputRow(label: "单价", value: $unitPrice, unit: "¥/\(unit.rawValue)")
                        .id("price-\(selectedSupplyID?.uuidString ?? "manual")")
                    NumberInputRow(label: "数量", value: $quantity, unit: unit.rawValue)
                }

                Section {
                    VStack(spacing: 6) {
                        Text("成本 " + Fmt.money(total))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.accent)
                        Text("= ¥\(Fmt.precise(shownUnitPrice))/\(unit.rawValue) × \(Fmt.precise(shownQuantity)) \(unit.rawValue)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Theme.accent.opacity(0.1))
                }
            }
            .navigationTitle("计算器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: selectedSupplyID) { _, newID in
                guard let supply = supplies.first(where: { $0.id == newID }) else { return }
                unit = supply.unitValue
                // 旧库的单价可能是 NaN / inf / 负数；直接绑定会让输入框和成本失真
                unitPrice = SupplyCostMath.nonNegative(supply.unitPrice)
            }
        }
    }
}
