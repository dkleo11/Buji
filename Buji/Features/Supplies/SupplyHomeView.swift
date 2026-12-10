import SwiftUI
import SwiftData

/// 辅料 tab 根视图：顶部按分类筛选，下面按单位分「按米计 / 按个计」两组列出辅料
struct SupplyHomeView: View {
    @Query(sort: \Supply.createdAt, order: .reverse) private var supplies: [Supply]
    @Environment(\.modelContext) private var context

    /// nil = 全部（不筛选）
    @State private var selectedCategory: SupplyCategory?

    @State private var showCalculator = false
    @State private var showAddForm = false
    @State private var editingSupply: Supply?
    @State private var pendingDelete: Supply?
    @State private var toast: String?
    /// 失败提示用红色，绿底对勾会让人以为清空成功了
    @State private var toastStyle: ToastStyle = .success

    /// 筛选后的辅料；列表数量、分组、库存价值都以它为准，避免和头部「共 N 种」互相矛盾
    private var filteredSupplies: [Supply] {
        guard let selectedCategory else { return supplies }
        return supplies.filter { $0.categoryValue == selectedCategory }
    }
    private var meterSupplies: [Supply] { filteredSupplies.filter { $0.unitValue == .meter } }
    private var pieceSupplies: [Supply] { filteredSupplies.filter { $0.unitValue == .piece } }
    private var filteredValue: Double {
        let total = filteredSupplies.reduce(0) { $0 + $1.stockCost }
        return total.isFinite ? total : 0
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                categoryFilterBar
                Group {
                    if supplies.isEmpty {
                        VStack {
                            Spacer(minLength: 0)
                            EmptyStateView(icon: "scissors", title: "还没有辅料", message: "纽扣、拉链、花边、线……都可以记在这里算成本")
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if filteredSupplies.isEmpty {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            EmptyStateView(
                                icon: "line.3.horizontal.decrease.circle",
                                title: "没有「\(selectedCategory?.rawValue ?? "")」辅料",
                                message: "换个分类看看，或者新增一条辅料"
                            )
                            Button("显示全部辅料") {
                                withAnimation(.easeInOut(duration: 0.2)) { selectedCategory = nil }
                            }
                            .buttonStyle(.bordered)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        supplyList
                    }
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

    // MARK: - 分类筛选

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedCategory = nil }
                } label: {
                    FabricChipLabel(title: "全部", symbol: "square.grid.2x2", selected: selectedCategory == nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("筛选：全部")
                .accessibilityAddTraits(selectedCategory == nil ? .isSelected : [])

                ForEach(SupplyCategory.allCases) { category in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            // 再点一次已选中的分类 = 取消筛选回「全部」
                            selectedCategory = selectedCategory == category ? nil : category
                        }
                    } label: {
                        FabricChipLabel(
                            title: category.rawValue,
                            symbol: category.symbol,
                            selected: selectedCategory == category
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("筛选：\(category.rawValue)")
                    .accessibilityAddTraits(selectedCategory == category ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - 列表

    private var supplyList: some View {
        List {
            Section {
                HStack {
                    Text(selectedCategory.map { "「\($0.rawValue)」共 \(filteredSupplies.count) 种" } ?? "共 \(filteredSupplies.count) 种")
                    Spacer()
                    Text("库存价值 \(Fmt.money(filteredValue))")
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
                SupplyThumbnail(data: supply.photoData)
                VStack(alignment: .leading, spacing: 4) {
                    Text(supply.name)
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        Text(supply.categoryValue.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.accent.opacity(0.12)))
                            .foregroundStyle(Theme.accent)
                        Text(supply.priceLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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

/// 列表行左侧 44pt 圆角缩略图：解码走 ThumbnailLoader（后台解码 + 照片内容哈希缓存），
/// 无照片、还没解出来或解码失败时显示灰底 photo 占位，解完淡入
private struct SupplyThumbnail: View {
    let data: Data?

    /// 缩略图 44pt（@3x → 132px），沿用原实现 100 的解码粒度
    private static let maxSide: CGFloat = 100

    /// 已解好的图和它的 key：换照片 / 行复用导致 key 变时，旧图立刻作废
    @State private var image: UIImage?
    @State private var imageKey: String?

    var body: some View {
        Color.clear
            .frame(width: 44, height: 44)
            .overlay { photo }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            // key 绑照片内容哈希：换照片、行复用都会换 key 重跑；行消失时 SwiftUI 取消任务，不再回填
            .task(id: loadKey) { await load() }
    }

    /// 当前照片 + 目标尺寸对应的缓存 key（没有照片时 nil）
    private var loadKey: String? {
        guard let data else { return nil }
        return ThumbnailKey.make(data, maxSide: Self.maxSide)
    }

    /// 当前该显示的图：优先本行解好的，其次是缓存里已整备好的（滚动回来首帧直接出图，不闪占位）
    private var displayImage: UIImage? {
        guard let key = loadKey else { return nil }
        if imageKey == key, let image { return image }
        return ThumbnailLoader.shared.cachedImage(forKey: key)
    }

    /// 解码在后台跑，主线程只负责回填：命中缓存直接显示，未命中先占位、解完淡入
    private func load() async {
        guard let data, let key = loadKey else {
            image = nil
            imageKey = nil
            return
        }
        if let hit = ThumbnailLoader.shared.cachedImage(forKey: key) {
            image = hit
            imageKey = key
            return
        }
        // 换照片 / 换行：旧图立即作废，解码期间显示占位
        image = nil
        imageKey = key
        let decoded = await ThumbnailLoader.shared.image(
            forKey: key, data: data, maxSide: Self.maxSide
        )
        // 行消失或被复用：任务已取消，结果不能回填（否则会显示到别的行上）
        guard !Task.isCancelled else { return }
        image = decoded
    }

    @ViewBuilder
    private var photo: some View {
        let shown = displayImage    // 只算一次 key，避免 if 分支和 animation 各算一遍
        ZStack {
            // 占位底一直在：淡入过程中不会透出行的背景
            Color(uiColor: .secondarySystemFill)
            Image(systemName: "photo")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .opacity(shown == nil ? 1 : 0)
            if let image = shown {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        // 有照片、还没解出来（或在解 / 解失败）：灰底 + 图标；解完淡入
        .animation(.easeOut(duration: 0.22), value: shown != nil)
    }
}
