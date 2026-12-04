import SwiftUI
import SwiftData

/// 辅料成本快速计算（sheet，纯本地状态，不写库）
struct SupplyCostCalculatorView: View {
    @Query(sort: \Supply.createdAt, order: .reverse) private var supplies: [Supply]
    @Environment(\.dismiss) private var dismiss

    /// nil = 手动输入
    @State private var selectedSupplyID: UUID?
    @State private var unit: SupplyUnit = .meter
    @State private var unitPrice: Double = 0
    @State private var quantity: Double = 0

    private var total: Double { unitPrice * quantity }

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
                        Text("= \(Fmt.money(unitPrice))/\(unit.rawValue) × \(Fmt.number(quantity)) \(unit.rawValue)")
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
                unitPrice = supply.unitPrice
            }
        }
    }
}
