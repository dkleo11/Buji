import SwiftUI
import SwiftData

/// 布料 tab 根视图：全部布料（排序 + 网格 / 列表两种排列 + 多条件筛选）/ 按颜色 / 按花纹
struct FabricHomeView: View {
    private enum BrowseMode: String, CaseIterable, Identifiable {
        case all = "全部布料"
        case byColor = "按颜色"
        case byPattern = "按花纹"
        var id: String { rawValue }
    }

    /// 筛选 chip：颜色分类带色点，花纹分类带 SF symbol
    private struct Chip: Identifiable {
        let id: String
        let title: String
        var swatchHex: String? = nil
        var symbol: String? = nil
        var category: FabricColorCategory? = nil
        var pattern: FabricPattern? = nil
    }

    /// 「全部」时的一个分类小组
    private struct FabricGroup: Identifiable {
        let title: String
        let fabrics: [Fabric]
        var id: String { title }
    }

    /// 编辑排序快照的观察键：一次遍历同时收集「全部对象身份」与「废弃对象身份」。
    /// 两者分开观察：对象增删直接退出编辑；废弃集合变化（含等量互换）重建快照。
    private struct ReorderObservation {
        var allIdentities = Set<ObjectIdentifier>()
        var discardedIdentities = Set<ObjectIdentifier>()
    }

    /// 统计行的一次性结果：共 / 可用 / 剩余价值，避免每个 body 各扫一遍 list
    private struct FabricListSummary {
        let total: Int
        let usable: Int
        let remainingValue: Double
    }

    @Environment(\.modelContext) private var context
    @Query(sort: \Fabric.createdAt, order: .reverse) private var fabrics: [Fabric]

    @State private var mode: BrowseMode = .all
    /// 选中的 chip id；nil = 全部。切换浏览方式后旧 id 对不上任何 chip，自然回到「全部」
    @State private var selectedChipID: String?
    @State private var showDiscarded = false
    @State private var searchText = ""
    @State private var showAddSheet = false

    /// 「全部布料」页：多条件筛选，不持久化
    @State private var filter = FabricFilter()
    @State private var showFilterSheet = false
    /// 「全部布料」页：排序方式与升降序，持久化（UserDefaults 键前缀 fabric.all.）
    @AppStorage("fabric.all.sortKey") private var sortKey: FabricSortKey = .createdAt
    @AppStorage("fabric.all.sortOrder") private var sortOrder: FabricSortOrder = .descending
    /// 「全部布料」页：排列方式（网格 / 列表），持久化，默认网格
    @AppStorage("fabric.all.layout") private var layout: FabricAllLayout = .grid
    /// 自定义排序的编辑态。reorderItems 是进入编辑时 orderedFabrics 的快照，拖动只改这份快照并写回 sortOrder
    @State private var isReordering = false
    @State private var reorderItems: [Fabric] = []

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            let list = orderedFabrics
            // 统计行的「共 / 可用 / 剩余价值」一次遍历算完，正文各分支复用同一份结果
            let listSummary = makeSummary(list)
            // 编辑排序快照的观察键：一次遍历同时得到全部对象身份与废弃对象身份
            let reorderObservation = makeReorderObservation()
            VStack(spacing: 0) {
                Picker("浏览方式", selection: $mode) {
                    ForEach(BrowseMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 4)
                .padding(.bottom, 8)

                switch mode {
                case .all:
                    allToolbar
                        .padding(.bottom, 12)
                    // 有生效条件才显示这一行，不留空白
                    if !filter.isEmpty {
                        FabricFilterBar(filter: $filter)
                            .padding(.bottom, 8)
                    }
                case .byColor, .byPattern:
                    chipBar
                        .padding(.bottom, 12)
                }

                summary(listSummary)
                    .padding(.horizontal)
                    .padding(.bottom, 8)

                content(list)
                    // 空库时 content 是一个固定高度的提示视图（不像 ScrollView / List 那样会吃掉剩余空间），
                    // 不加这层 frame 的话整个 VStack 会缩成内容高度、被导航容器居中，
                    // 搜索栏和分段控件之间就会空出一大段。让内容区占满剩余高度，顶部工具区才会贴着搜索栏。
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(.easeInOut(duration: 0.2), value: filter)
            // 离开「全部布料」页或排序方式不再是自定义时自动退出编辑态（顺序已存进 sortOrder，不会丢）
            .onChange(of: mode) { _, newMode in
                if newMode != .all { exitReorderMode() }
            }
            .onChange(of: sortKey) { _, newKey in
                if newKey != .custom { exitReorderMode() }
            }
            // 筛选 / 搜索生效时看到的只是子集，不允许继续编辑排序：
            // 编辑列表是进入时的全量快照，不会跟着筛选收缩，留着会和统计行 / 筛选胶囊对不上
            .onChange(of: reorderBlocked) { _, blocked in
                if blocked { exitReorderMode() }
            }
            // 显示已废弃开关改变列表组成时，重建编辑列表快照（拖动顺序已即时写库，不会丢）
            .onChange(of: showDiscarded) { _, _ in
                if isReordering { reorderItems = orderedFabrics }
            }
            // 库里的布料对象换了（新增 / 删除 / 外部导入）：排序快照里可能持有已删除对象，
            // 直接退出编辑态最安全（拖动顺序已即时写库）。
            // 用对象身份而不是数量：同一批里增删相抵时 count 不变，会漏报
            .onChange(of: reorderObservation.allIdentities) { _, _ in
                exitReorderMode()
            }
            // 某块布的废弃状态变了（别的 tab 里做作品时「用后废弃」）：编辑列表的组成跟着变。
            // 观察废弃对象的身份集合而不是数量：跨 tab 保存作品可能把 A 恢复、把 B 废弃，
            // 废弃数量不变但组成互换，只盯数量会漏掉，快照就会拿着过期组成继续拖动写库（R11 审计 M5）
            .onChange(of: reorderObservation.discardedIdentities) { _, _ in
                if isReordering { reorderItems = orderedFabrics }
            }
            .navigationTitle("布料")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Toggle("显示已废弃", isOn: $showDiscarded)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                FabricFormView(fabric: nil)
            }
            .sheet(isPresented: $showFilterSheet) {
                FabricFilterSheet(filter: $filter)
            }
            .searchable(text: $searchText, prompt: "搜索名称、颜色或花纹")
            .navigationDestination(for: Fabric.self) { fabric in
                FabricDetailView(fabric: fabric)
            }
        }
    }

    // MARK: - 全部布料：排序 / 排列 / 编辑 / 筛选工具栏

    /// [排序胶囊] [排列方式] [编辑（仅自定义排序）] Spacer [筛选]
    private var allToolbar: some View {
        HStack(spacing: 8) {
            FabricSortMenu(key: $sortKey, order: $sortOrder)
            layoutButton
            // 编辑态下即使切了排序方式也要留着「完成」用来退出
            if sortKey == .custom || isReordering {
                reorderButton
            }
            Spacer()
            filterButton
        }
        .padding(.horizontal)
    }

    /// 排列方式：仅图标胶囊，点一下在网格 / 列表之间切换（图标表示会切到的那种）
    private var layoutButton: some View {
        Button {
            layout = layout == .grid ? .list : .grid
        } label: {
            Image(systemName: layout.toggleIcon)
                .fabricPill()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(layout.toggleLabel)
    }

    /// 筛选或搜索生效时看到的只是子集，不允许编辑排序
    private var reorderBlocked: Bool {
        !filter.isEmpty || hasSearchText
    }

    /// 搜索框里有非空白内容。判断和 orderedFabrics 一致：只输空格不算在搜索
    private var hasSearchText: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 编辑列表快照之外的布：关闭「显示已废弃」时被隐藏的废弃布、筛选/搜索不会走到这里。
    /// 拖动时它们按原名次接在被拖行之后（见 FabricReorderList.move）
    private var reorderOthers: [Fabric] {
        let shown = Set(reorderItems.map { ObjectIdentifier($0) })
        return fabrics.filter { !shown.contains(ObjectIdentifier($0)) }
    }

    /// 退出自定义排序编辑态：拖动已即时写库，退出不会丢顺序；
    /// 快照里全是 Fabric 强引用，一并释放（可能在别处已被删除）
    private func exitReorderMode() {
        guard isReordering else { return }
        isReordering = false
        reorderItems = []
    }

    /// 「编辑」进入拖动排序；编辑态变成 accent 底白字的「完成」，只是退出编辑态，顺序早已保存
    private var reorderButton: some View {
        Button {
            if isReordering {
                exitReorderMode()
            } else {
                reorderItems = orderedFabrics
                isReordering = true
            }
        } label: {
            FabricChipLabel(title: isReordering ? "完成" : "编辑", selected: isReordering)
                // .plain 样式不会自动变淡，置灰要自己来
                .opacity(isReordering || !reorderBlocked ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(!isReordering && reorderBlocked)
        .accessibilityLabel(isReordering ? "完成排序" : "编辑排序")
    }

    /// 有生效条件时图标改为实心，并在右上角叠 accent 数字角标
    private var filterButton: some View {
        Button {
            showFilterSheet = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                Text("筛选")
            }
            .fabricPill()
            .overlay(alignment: .topTrailing) {
                if filter.count > 0 {
                    Text("\(filter.count)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(Theme.accent))
                        .offset(x: 6, y: -6)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filter.isEmpty ? "筛选" : "筛选，已选 \(filter.count) 个条件")
    }

    // MARK: - 筛选 chip

    private var chips: [Chip] {
        var list = [Chip(id: "all", title: "全部")]
        switch mode {
        case .all:
            break // 全部布料页不用 chip，筛选走 FabricFilter
        case .byColor:
            list += FabricColorCategory.allCases.map {
                Chip(id: "c-\($0.rawValue)", title: $0.rawValue, swatchHex: $0.swatchHex, category: $0)
            }
        case .byPattern:
            list += FabricPattern.allCases.map {
                Chip(id: "p-\($0.rawValue)", title: $0.rawValue, symbol: $0.symbol, pattern: $0)
            }
        }
        return list
    }

    private var activeChip: Chip? {
        chips.first { $0.id == selectedChipID }
    }

    /// 当前 chip 是否带实际的分类条件。没点 chip / 点「全部」都算未筛选——
    /// 空状态判断不能只看「有没有 activeChip」，否则空库点一下「全部」会变成「没有匹配的布料」
    private var hasChipFilter: Bool {
        guard let chip = activeChip else { return false }
        return chip.category != nil || chip.pattern != nil
    }

    /// 库里有布，但「显示已废弃」关着、所有布都已废弃：列表为空不是因为库空
    private var onlyDiscardedHidden: Bool {
        !showDiscarded && !fabrics.isEmpty && fabrics.allSatisfy { $0.isDiscarded }
    }

    private var chipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    // 没点过 chip / 旧 chip id 已经不属于当前浏览方式时，一律视为选中「全部」，
                    // 否则首屏或切换浏览方式后没有任何胶囊高亮（列表却显示的是全部）
                    let selected = chip.id == (activeChip?.id ?? "all")
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedChipID = chip.id
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if let hex = chip.swatchHex {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 10, height: 10)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                            }
                            if let symbol = chip.symbol {
                                Image(systemName: symbol)
                                    .font(.caption2)
                            }
                            Text(chip.title)
                                .font(.subheadline)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(selected ? Theme.accent : Color(uiColor: .secondarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(chip.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - 数据

    /// 三页共用：搜索词、废弃开关；「全部布料」页再按筛选条件过滤并按排序方式排序
    /// （自定义 = Fabric.sortOrder 名次，废弃布也按用户拖的名次排），「按颜色 / 按花纹」按 chip 过滤且固定录入时间倒序；已废弃排在最后
    private var orderedFabrics: [Fabric] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let chip: Chip? = mode == .all ? nil : activeChip
        let list = fabrics.filter { f in
            if f.isDiscarded && !showDiscarded { return false }
            if !q.isEmpty {
                let hit = f.name.localizedCaseInsensitiveContains(q)
                    || f.colorName.localizedCaseInsensitiveContains(q)
                    || f.pattern.localizedCaseInsensitiveContains(q)
                if !hit { return false }
            }
            if mode == .all {
                if !filter.matches(f) { return false }
            } else {
                if let c = chip?.category, f.colorCategoryValue != c { return false }
                if let p = chip?.pattern, f.patternValue != p { return false }
            }
            return true
        }
        if mode == .all {
            return FabricSorting.sorted(list, by: sortKey, order: sortOrder)
        }
        return list.sorted { a, b in
            if a.isDiscarded != b.isDiscarded { return !a.isDiscarded }
            return a.createdAt > b.createdAt
        }
    }

    /// 一次遍历收集编辑排序的两个观察键。全部对象身份变化（新增 / 删除 / 外部导入）
    /// 直接退出编辑；废弃对象身份变化时重建快照——只要组成变了就触发，不看数量
    private func makeReorderObservation() -> ReorderObservation {
        var observation = ReorderObservation()
        observation.allIdentities.reserveCapacity(fabrics.count)
        for fabric in fabrics {
            let identity = ObjectIdentifier(fabric)
            observation.allIdentities.insert(identity)
            if fabric.isDiscarded {
                observation.discardedIdentities.insert(identity)
            }
        }
        return observation
    }

    /// 统计行口径保持不变：共 N 块 = list.count；可用 = 未废弃且剩余面积有限为正；
    /// 剩余价值只累加未废弃布的有限值。三者在同一次遍历里算完
    private func makeSummary(_ list: [Fabric]) -> FabricListSummary {
        var usable = 0
        var value: Double = 0
        for fabric in list where !fabric.isDiscarded {
            let remaining = fabric.remainingAreaCm2
            if remaining.isFinite && remaining > 0 { usable += 1 }
            let remainingValue = fabric.remainingValue
            value += remainingValue.isFinite ? remainingValue : 0
        }
        return FabricListSummary(total: list.count, usable: usable, remainingValue: value)
    }

    /// 「按颜色 / 按花纹」时按分类分组；选了某分类只有一组。全部布料页不分组
    private func groups(from list: [Fabric]) -> [FabricGroup] {
        switch mode {
        case .all:
            return []
        case .byColor:
            if let c = activeChip?.category { return [FabricGroup(title: c.rawValue, fabrics: list)] }
            return FabricColorCategory.allCases.compactMap { c in
                let items = list.filter { $0.colorCategoryValue == c }
                return items.isEmpty ? nil : FabricGroup(title: c.rawValue, fabrics: items)
            }
        case .byPattern:
            if let p = activeChip?.pattern { return [FabricGroup(title: p.rawValue, fabrics: list)] }
            return FabricPattern.allCases.compactMap { p in
                let items = list.filter { $0.patternValue == p }
                return items.isEmpty ? nil : FabricGroup(title: p.rawValue, fabrics: items)
            }
        }
    }

    // MARK: - 内容

    private func summary(_ stats: FabricListSummary) -> some View {
        // 「可用」= 未废弃且还有剩余面积；剩余 0 的布仍计入「共 N 块」与价值（价值为 0），
        // 但列入「可用」会让统计看起来和列表对不上。
        // 合计只累加有限值：单条非有限的剩余价值（历史脏数据 / 极端数值）会把整行合计
        // 变成非有限数，Fmt.money 兜底显示 ¥0，看起来像所有布的剩余价值都没了
        Text("共 \(stats.total) 块 · 可用 \(stats.usable) 块 · 剩余价值 \(Fmt.money(stats.remainingValue))")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func content(_ list: [Fabric]) -> some View {
        if isReordering && !reorderItems.isEmpty {
            // 自定义排序编辑态：内容区换成可拖动的编辑列表，顺序以快照 reorderItems 为准。
            // others = 快照外的布（关闭「显示已废弃」时被隐藏的废弃布），拖动时名次顺延到快照之后
            FabricReorderList(items: $reorderItems, others: reorderOthers)
        } else if isReordering {
            // 快照为空（库空 / 全被「显示已废弃」隐藏 / 编辑中库被清空）：没有可拖的行，
            // 显示空状态，别让用户对着一个只有「按住右侧 ≡ 拖动调整顺序」的空白列表发愣
            emptyState
        } else if list.isEmpty {
            emptyState
        } else if mode == .all {
            // 全部布料：不分组，网格 / 列表两种排列共用同一份 orderedFabrics，只换呈现
            switch layout {
            case .grid: flatGrid(list)
            case .list: FabricListLayout(fabrics: list)
            }
        } else {
            groupedGrid(groups(from: list))
        }
    }

    private func flatGrid(_ list: [Fabric]) -> some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(list) { fabric in
                    NavigationLink(value: fabric) {
                        FabricCardView(fabric: fabric)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
    }

    @ViewBuilder
    private func groupedGrid(_ groups: [FabricGroup]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(group.title)
                                .font(.subheadline.weight(.semibold))
                            Text("\(group.fabrics.count) 块")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(group.fabrics) { fabric in
                                NavigationLink(value: fabric) {
                                    FabricCardView(fabric: fabric)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if mode == .all {
            if filter.isEmpty && !hasSearchText {
                if onlyDiscardedHidden {
                    // 库里有布，只是全被「显示已废弃」开关隐藏了：不能谎称「还没有布料」
                    EmptyStateView(
                        icon: "archivebox",
                        title: "没有可显示的布料",
                        message: "已废弃的布料默认隐藏，可在右上角菜单打开「显示已废弃」"
                    )
                } else {
                    EmptyStateView(
                        icon: "plus.square",
                        title: "还没有布料",
                        message: "点右上角 + 拍一张布料照片，自动识别颜色和花纹"
                    )
                }
            } else {
                // 有筛选 / 搜索但没结果：给一个一步回到全部布料的按钮
                ScrollView {
                    VStack(spacing: 14) {
                        EmptyStateView(
                            icon: "magnifyingglass",
                            title: "没有匹配的布料",
                            message: "换个关键词或筛选条件试试"
                        )
                        Button {
                            clearFilterAndSearch()
                        } label: {
                            Text("清除筛选")
                        }
                        .buttonStyle(.bordered)
                        .tint(Theme.accent)
                    }
                }
            }
        } else if !hasSearchText && !hasChipFilter {
            if onlyDiscardedHidden {
                EmptyStateView(
                    icon: "archivebox",
                    title: "没有可显示的布料",
                    message: "已废弃的布料默认隐藏，可在右上角菜单打开「显示已废弃」"
                )
            } else {
                EmptyStateView(
                    icon: "plus.square",
                    title: "还没有布料",
                    message: "点右上角 + 拍一张布料照片，自动识别颜色和花纹"
                )
            }
        } else {
            ScrollView {
                EmptyStateView(
                    icon: "magnifyingglass",
                    title: "没有匹配的布料",
                    message: "换个关键词或筛选条件试试"
                )
            }
        }
    }

    /// 两组条件都清空并清掉搜索词，列表回到全部已导入布料
    private func clearFilterAndSearch() {
        withAnimation(.easeInOut(duration: 0.2)) {
            filter = FabricFilter()
            searchText = ""
        }
    }
}
