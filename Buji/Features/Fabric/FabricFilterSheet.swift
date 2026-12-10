import SwiftUI

/// 「全部布料」页的筛选条件：颜色组内「或」、花纹组内「或」、两组之间「且」；某组为空 = 该组不限制。
/// 某一组「全选」也等于该组不限制（语义上和空集完全一样），否则无筛选的库会显示成「11 个生效条件」
struct FabricFilter: Equatable {
    var colors: Set<FabricColorCategory> = []
    var patterns: Set<FabricPattern> = []

    /// 真正参与筛选的颜色：全选 11 个 = 不限制，与空集等价
    var effectiveColors: Set<FabricColorCategory> {
        colors.count >= FabricColorCategory.allCases.count ? [] : colors
    }

    /// 真正参与筛选的花纹：全选 8 个 = 不限制，与空集等价
    var effectivePatterns: Set<FabricPattern> {
        patterns.count >= FabricPattern.allCases.count ? [] : patterns
    }

    var isEmpty: Bool { effectiveColors.isEmpty && effectivePatterns.isEmpty }

    /// 生效条件个数（筛选按钮角标用）
    var count: Int { effectiveColors.count + effectivePatterns.count }

    func matches(_ f: Fabric) -> Bool {
        let colorSet = effectiveColors
        let patternSet = effectivePatterns
        return (colorSet.isEmpty || colorSet.contains(f.colorCategoryValue))
            && (patternSet.isEmpty || patternSet.contains(f.patternValue))
    }

    // 点选 / 移除都收进来，调用处的闭包才是 Void（Set.remove 会返回被删元素，直接写在 withAnimation 里会歧义）

    mutating func toggle(_ color: FabricColorCategory) {
        if colors.contains(color) { colors.remove(color) } else { colors.insert(color) }
    }

    mutating func toggle(_ pattern: FabricPattern) {
        if patterns.contains(pattern) { patterns.remove(pattern) } else { patterns.insert(pattern) }
    }

    mutating func remove(_ color: FabricColorCategory) { colors.remove(color) }

    mutating func remove(_ pattern: FabricPattern) { patterns.remove(pattern) }
}

// MARK: - 胶囊标签

/// 筛选胶囊：选中 = accent 底白字，未选中 = secondarySystemFill 底；颜色带色点、花纹带 symbol
struct FabricChipLabel: View {
    let title: String
    var swatchHex: String? = nil
    var symbol: String? = nil
    let selected: Bool
    /// 末尾小图标（如 xmark），用于「生效条件」行
    var trailingSymbol: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let hex = swatchHex {
                Circle()
                    .fill(Color(hex: hex))
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            }
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption2)
            }
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(.caption2.weight(.semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(selected ? Theme.accent : Color(uiColor: .secondarySystemFill), in: Capsule())
    }
}

// MARK: - 生效条件行

/// 「全部布料」工具栏下方：每个生效条件一个胶囊（点击移除），行尾「清除筛选」
struct FabricFilterBar: View {
    @Binding var filter: FabricFilter

    /// 按枚举声明顺序展示（只显示真正生效的条件：整组全选 = 不限制，不出胶囊）
    private var activeColors: [FabricColorCategory] {
        FabricColorCategory.allCases.filter { filter.effectiveColors.contains($0) }
    }
    private var activePatterns: [FabricPattern] {
        FabricPattern.allCases.filter { filter.effectivePatterns.contains($0) }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(activeColors) { c in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { filter.remove(c) }
                    } label: {
                        FabricChipLabel(title: c.rawValue, swatchHex: c.swatchHex, selected: true, trailingSymbol: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除颜色：\(c.rawValue)")
                }
                ForEach(activePatterns) { p in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { filter.remove(p) }
                    } label: {
                        FabricChipLabel(title: p.rawValue, symbol: p.symbol, selected: true, trailingSymbol: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除花纹：\(p.rawValue)")
                }
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { filter = FabricFilter() }
                } label: {
                    Text("清除筛选")
                        .font(.subheadline)
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal)
        }
    }
}

// MARK: - 筛选 sheet

/// 筛选 sheet：颜色 / 花纹两组多选，点选即时生效（绑定父视图 state），「完成」只是关闭
struct FabricFilterSheet: View {
    @Binding var filter: FabricFilter
    @Environment(\.dismiss) private var dismiss

    private let chipColumns = [GridItem(.adaptive(minimum: 76), spacing: 8)]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LazyVGrid(columns: chipColumns, alignment: .leading, spacing: 8) {
                        ForEach(FabricColorCategory.allCases) { c in
                            chip(
                                FabricChipLabel(title: c.rawValue, swatchHex: c.swatchHex, selected: filter.colors.contains(c)),
                                selected: filter.colors.contains(c)
                            ) {
                                filter.toggle(c)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 12, trailing: 16))
                } header: {
                    sectionHeader(
                        "颜色",
                        count: filter.colors.count,
                        total: FabricColorCategory.allCases.count,
                        selectAll: { withAnimation(.easeInOut(duration: 0.2)) { filter.colors = Set(FabricColorCategory.allCases) } },
                        clear: { withAnimation(.easeInOut(duration: 0.2)) { filter.colors = [] } }
                    )
                }

                Section {
                    LazyVGrid(columns: chipColumns, alignment: .leading, spacing: 8) {
                        ForEach(FabricPattern.allCases) { p in
                            chip(
                                FabricChipLabel(title: p.rawValue, symbol: p.symbol, selected: filter.patterns.contains(p)),
                                selected: filter.patterns.contains(p)
                            ) {
                                filter.toggle(p)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 12, trailing: 16))
                } header: {
                    sectionHeader(
                        "花纹",
                        count: filter.patterns.count,
                        total: FabricPattern.allCases.count,
                        selectAll: { withAnimation(.easeInOut(duration: 0.2)) { filter.patterns = Set(FabricPattern.allCases) } },
                        clear: { withAnimation(.easeInOut(duration: 0.2)) { filter.patterns = [] } }
                    )
                }

                Section {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { filter = FabricFilter() }
                    } label: {
                        Text("重置")
                            .font(.body.weight(.medium))
                            // 「整组全选」也是不筛选（filter.isEmpty 为真），但界面上 chip 全亮着，
                            // 按钮跟着变灰会让人以为没法清掉，所以按原始选择判断
                            .foregroundStyle(filter.colors.isEmpty && filter.patterns.isEmpty ? Color.secondary : Theme.accent)
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(filter.colors.isEmpty && filter.patterns.isEmpty)
                }
            }
            .navigationTitle("筛选布料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 零件

    private func chip<Label: View>(_ label: Label, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { label }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 分组标题 + 右侧「全选 / 清除」小按钮（已全选时「全选」置灰，为空时「清除」置灰）
    private func sectionHeader(
        _ title: String,
        count: Int,
        total: Int,
        selectAll: @escaping () -> Void,
        clear: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button("全选", action: selectAll)
                .font(.subheadline)
                .disabled(count == total)
            Button("清除", action: clear)
                .font(.subheadline)
                .disabled(count == 0)
        }
        .textCase(nil)
        .buttonStyle(.borderless)
    }
}
