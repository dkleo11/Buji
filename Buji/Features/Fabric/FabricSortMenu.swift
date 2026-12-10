import SwiftUI

/// 「全部布料」页的排序字段（rawValue 持久化到 UserDefaults，改名不影响已存的值）
enum FabricSortKey: String, CaseIterable, Identifiable {
    /// 手动拖动的顺序（Fabric.sortOrder），菜单里排第一位
    case custom
    case createdAt
    case name
    case colorCategory
    case pattern
    case price
    case lengthCm
    case remainingAreaCm2
    case remainingValue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: "自定义"
        case .createdAt: "录入时间"
        case .name: "名称"
        case .colorCategory: "颜色分类"
        case .pattern: "花纹"
        case .price: "价格"
        case .lengthCm: "长度"
        case .remainingAreaCm2: "剩余面积"
        case .remainingValue: "剩余价值"
        }
    }
}

/// 升序 / 降序
enum FabricSortOrder: String, CaseIterable, Identifiable {
    case ascending = "asc"
    case descending = "desc"

    var id: String { rawValue }

    var title: String { self == .ascending ? "升序" : "降序" }

    /// 排序按钮文字末尾的箭头
    var arrow: String { self == .ascending ? "↑" : "↓" }
}

/// 排序规则的实现：除「自定义」外，已废弃都在最后；其余按字段比较，同值时录入时间新的在前。
/// 「自定义」按 sortOrder 名次固定升序（升降序开关不参与），同值按录入时间倒序——
/// 新增布料默认 0，没排过时会和第一名并列并靠录入时间排到最前
enum FabricSorting {
    /// 颜色 / 花纹按枚举 allCases 顺序的名次
    private static let colorRank: [FabricColorCategory: Int] = {
        var rank: [FabricColorCategory: Int] = [:]
        for (i, c) in FabricColorCategory.allCases.enumerated() { rank[c] = i }
        return rank
    }()

    private static let patternRank: [FabricPattern: Int] = {
        var rank: [FabricPattern: Int] = [:]
        for (i, p) in FabricPattern.allCases.enumerated() { rank[p] = i }
        return rank
    }()

    static func sorted(_ list: [Fabric], by key: FabricSortKey, order: FabricSortOrder) -> [Fabric] {
        list.sorted { a, b in
            // 「自定义」的名次是用户亲手拖出来的：废弃状态不能参与重排，否则把废弃布拖到中间，
            // 松手后下一次渲染又被弹回末尾（sortOrder 其实已经写库，看着却像没保存）
            if key != .custom, a.isDiscarded != b.isDiscarded { return !a.isDiscarded }
            let r = compare(a, b, key: key)
            if r == .orderedSame {
                // 名次相同（新增布都还是 0）时废弃布仍靠后，保持「废布沉底」的旧观感；
                // 这里只是同值兜底，不影响用户拖出来的名次
                if a.isDiscarded != b.isDiscarded { return !a.isDiscarded }
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.id.uuidString < b.id.uuidString
            }
            if key == .custom { return r == .orderedAscending }
            return order == .ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }

    /// a 排在 b 前面 = .orderedAscending
    private static func compare(_ a: Fabric, _ b: Fabric, key: FabricSortKey) -> ComparisonResult {
        switch key {
        case .custom: return cmp(a.sortOrder, b.sortOrder)
        case .createdAt: return cmp(a.createdAt, b.createdAt)
        case .name: return a.name.localizedStandardCompare(b.name)
        case .colorCategory:
            return cmp(colorRank[a.colorCategoryValue, default: 0], colorRank[b.colorCategoryValue, default: 0])
        case .pattern:
            return cmp(patternRank[a.patternValue, default: 0], patternRank[b.patternValue, default: 0])
        case .price: return cmpNumber(a.price, b.price)
        case .lengthCm: return cmpNumber(a.lengthCm, b.lengthCm)
        case .remainingAreaCm2: return cmpNumber(a.remainingAreaCm2, b.remainingAreaCm2)
        case .remainingValue: return cmpNumber(a.remainingValue, b.remainingValue)
        }
    }

    /// Double 专用比较：NaN / inf 与任何值都「相等」，会把「同值」传染给所有元素，
    /// 比较器因此失去传递性（A=NaN 时 A≈B、A≈C，但 B≠C，同一组数据换个输入顺序排出来不同）。
    /// 旧版本写进库的脏值统一按 0 参与排序，正常值行为不变
    private static func cmpNumber(_ a: Double, _ b: Double) -> ComparisonResult {
        cmp(a.isFinite ? a : 0, b.isFinite ? b : 0)
    }

    private static func cmp<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        if a < b { return .orderedAscending }
        if a > b { return .orderedDescending }
        return .orderedSame
    }
}

// MARK: - 视图

/// 工具栏胶囊按钮的统一外观：secondarySystemFill 底、primary 字
struct FabricPillModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.subheadline)
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(uiColor: .secondarySystemFill), in: Capsule())
    }
}

extension View {
    func fabricPill() -> some View { modifier(FabricPillModifier()) }
}

/// 排序按钮：导航栏里的 arrow.up.arrow.down 图标，点开是「排序方式」「顺序」两个 Picker 的菜单，选择即时生效
struct FabricSortMenu: View {
    @Binding var key: FabricSortKey
    @Binding var order: FabricSortOrder

    var body: some View {
        Menu {
            Picker("排序方式", selection: $key) {
                ForEach(FabricSortKey.allCases) { Text($0.title).tag($0) }
            }
            // 自定义 = 手动拖动的名次，固定升序，升降序开关没有意义，不显示
            if key != .custom {
                Divider()
                Picker("顺序", selection: $order) {
                    ForEach(FabricSortOrder.allCases) { Text($0.title).tag($0) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down")
                Text(key == .custom ? key.title : "\(key.title) \(order.arrow)")
            }
            .fabricPill()
            // Menu 会给 label 染 accent 色并加内边距，这里统一成和「筛选」按钮一样的中性胶囊
            .tint(.primary)
        }
        .buttonStyle(.plain)
    }
}
