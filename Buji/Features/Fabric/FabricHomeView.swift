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

                summary(list)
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
                if newMode != .all { isReordering = false }
            }
            .onChange(of: sortKey) { _, newKey in
                if newKey != .custom { isReordering = false }
            }
            // 库里的布料增删（比如去设置页清空）时退出编辑态，避免排序列表还拿着已删除的对象
            .onChange(of: fabrics.count) { _, _ in
                if isReordering {
                    isReordering = false
                    // 快照里全是 Fabric 引用，留着会一直持有（可能已删除的）对象
                    reorderItems = []
                }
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

    /// 「编辑」进入拖动排序；编辑态变成 accent 底白字的「完成」，只是退出编辑态，顺序早已保存
    private var reorderButton: some View {
        Button {
            if isReordering {
                isReordering = false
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

    private var chipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    let selected = chip.id == selectedChipID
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
    /// （自定义 = Fabric.sortOrder 名次），「按颜色 / 按花纹」按 chip 过滤且固定录入时间倒序；已废弃永远排在最后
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

    private func summary(_ list: [Fabric]) -> some View {
        let usable = list.filter { !$0.isDiscarded }
        let value = usable.reduce(0) { $0 + $1.remainingValue }
        return Text("共 \(list.count) 块 · 可用 \(usable.count) 块 · 剩余价值 \(Fmt.money(value))")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func content(_ list: [Fabric]) -> some View {
        if isReordering {
            // 自定义排序编辑态：内容区换成可拖动的编辑列表，顺序以快照 reorderItems 为准
            FabricReorderList(items: $reorderItems)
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
                EmptyStateView(
                    icon: "plus.square",
                    title: "还没有布料",
                    message: "点右上角 + 拍一张布料照片，自动识别颜色和花纹"
                )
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
        } else if !hasSearchText && activeChip == nil {
            EmptyStateView(
                icon: "plus.square",
                title: "还没有布料",
                message: "点右上角 + 拍一张布料照片，自动识别颜色和花纹"
            )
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
