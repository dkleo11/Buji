import SwiftUI
import SwiftData

/// 辅料 tab 根视图：按单位分「按米计 / 按个计」两组列出所有辅料
struct SupplyHomeView: View {
    @Query(sort: \Supply.createdAt, order: .reverse) private var supplies: [Supply]
    @Environment(\.modelContext) private var context

    @State private var showCalculator = false
    @State private var showAddForm = false
    @State private var editingSupply: Supply?
    @State private var pendingDelete: Supply?
    @State private var toast: String?
    /// 失败提示用红色，绿底对勾会让人以为清空成功了
    @State private var toastStyle: ToastStyle = .success

    private var meterSupplies: [Supply] { supplies.filter { $0.unitValue == .meter } }
    private var pieceSupplies: [Supply] { supplies.filter { $0.unitValue == .piece } }
    private var totalValue: Double {
        let total = supplies.reduce(0) { $0 + $1.stockCost }
        return total.isFinite ? total : 0
    }

    var body: some View {
        NavigationStack {
            Group {
                if supplies.isEmpty {
                    VStack {
                        Spacer(minLength: 0)
                        EmptyStateView(icon: "scissors", title: "还没有辅料", message: "纽扣、拉链、花边、线……都可以记在这里算成本")
                        Spacer(minLength: 0)
                    }
                } else {
                    supplyList
                }
            }
            .navigationTitle("辅料")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showCalculator = true
                    } label: {
                        Label("计算器", systemImage: "plus.forwardslash.minus")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddForm = true
                    } label: {
                        Label("新增辅料", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showCalculator) {
                SupplyCostCalculatorView()
            }
            .sheet(isPresented: $showAddForm) {
                SupplyFormView(supply: nil)
            }
            .sheet(item: $editingSupply) { supply in
                SupplyFormView(supply: supply)
            }
            .toast($toast, style: toastStyle)
        }
    }

    // MARK: - 列表

    private var supplyList: some View {
        List {
            Section {
                HStack {
                    Text("共 \(supplies.count) 种")
                    Spacer()
                    Text("库存价值 \(Fmt.money(totalValue))")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }

            if !meterSupplies.isEmpty {
                Section("按米计") {
                    ForEach(meterSupplies) { supply in
                        supplyRow(supply)
                    }
                }
            }

            if !pieceSupplies.isEmpty {
                Section("按个计") {
                    ForEach(pieceSupplies) { supply in
                        supplyRow(supply)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        // 确认框必须挂在 List 外层：挂在行内时，左滑动作结束会重建/回收那一行，
        // 行上的 confirmationDialog 失去宿主，isPresented 被复位，弹窗就「闪一下」消失。
        .confirmationDialog(
            "删除「\(pendingDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { supply in
            Button("删除", role: .destructive) {
                delete(supply)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("删除后无法恢复。作品里记过的辅料成本是快照，不受影响。")
        }
    }

    private func supplyRow(_ supply: Supply) -> some View {
        Button {
            editingSupply = supply
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(supply.name)
                        .foregroundStyle(.primary)
                    Text(supply.priceLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("库存 \(Fmt.number(supply.stockQuantity)) \(supply.unit) · \(Fmt.money(supply.stockCost))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDelete = supply
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    // MARK: - 操作

    private func delete(_ supply: Supply) {
        let name = supply.name
        pendingDelete = nil
        context.delete(supply)
        do {
            try context.save()
            toastStyle = .success
            toast = "已删除「\(name)」"
        } catch {
            // 删除没写进库就撤回，别让已删对象留在 context 里被下一次 save 写盘
            context.rollback()
            toastStyle = .failure
            toast = "删除失败，请重试"
        }
    }
}
