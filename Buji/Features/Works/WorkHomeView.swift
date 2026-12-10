import SwiftUI
import SwiftData
import UIKit

/// 作品 tab 根视图：按制作月份分组，倒序
struct WorkHomeView: View {
    @Query(sort: \Work.madeAt, order: .reverse) private var works: [Work]

    @State private var showAddForm = false

    private struct MonthGroup: Identifiable {
        let month: Date
        let works: [Work]
        var id: Date { month }
        var cost: Double { works.reduce(0) { $0 + $1.totalCost } }
        /// 饱和相加：durationMinutes 可能是 Int.max（时长输入超大数时的存值），两件这样的作品同月时直接 + 会整数溢出崩溃
        var durationMinutes: Int {
            works.reduce(0) { total, work in
                let (sum, overflow) = total.addingReportingOverflow(work.durationMinutes)
                return overflow ? Int.max : sum
            }
        }
    }

    private var monthGroups: [MonthGroup] {
        let calendar = Calendar.current
        let byMonth = Dictionary(grouping: works) {
            calendar.dateComponents([.year, .month], from: $0.madeAt)
        }
        return byMonth
            .compactMap { entry -> MonthGroup? in
                guard let month = calendar.date(from: entry.key) else { return nil }
                return MonthGroup(month: month, works: entry.value)
            }
            .sorted { $0.month > $1.month }
    }

    private var totalCost: Double { works.reduce(0) { $0 + $1.totalCost } }

    var body: some View {
        NavigationStack {
            Group {
                if works.isEmpty {
                    VStack {
                        Spacer(minLength: 0)
                        EmptyStateView(icon: "paintbrush", title: "还没有作品", message: "做完一件手工，记下用了多少布和辅料，算算花了多少钱")
                        Spacer(minLength: 0)
                    }
                } else {
                    workList
                }
            }
            .navigationTitle("作品")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddForm = true
                    } label: {
                        Label("新增作品", systemImage: "plus")
                    }
                }
            }
            .navigationDestination(for: Work.self) { work in
                WorkDetailView(work: work)
            }
            .sheet(isPresented: $showAddForm) {
                WorkFormView(work: nil)
            }
        }
    }

    // MARK: - 列表

    private var workList: some View {
        List {
            Section {
                HStack {
                    Text("共 \(works.count) 件")
                    Spacer()
                    Text("总成本 \(Fmt.money(totalCost))")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }

            ForEach(monthGroups) { group in
                Section {
                    ForEach(group.works) { work in
                        NavigationLink(value: work) {
                            WorkRowView(work: work)
                        }
                    }
                } header: {
                    Text(Fmt.month(group.month))
                } footer: {
                    HStack {
                        Text("本月成本 \(Fmt.money(group.cost))")
                        Spacer()
                        if let duration = Fmt.duration(group.durationMinutes) {
                            Text("用时 \(duration)")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

// MARK: - 行

private struct WorkRowView: View {
    let work: Work

    /// 第二行：「日期 · 时长 · 用布 · 辅料」，没记时长就不显示这一段
    private var subtitle: String {
        var parts = [Fmt.date(work.madeAt)]
        if let duration = Fmt.duration(work.durationMinutes) {
            parts.append("做了 \(duration)")
        }
        parts.append("用布 \(Fmt.number(work.totalFabricAreaCm2, maxDigits: 0)) cm²")
        parts.append("辅料 \(work.supplyUsages.count) 项")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 3) {
                Text(work.title)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Text(Fmt.money(work.totalCost))
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accent)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var thumbnail: some View {
        WorkThumbnailView(data: work.photoData)
    }
}

/// 作品行左侧 48pt 缩略图：解码走 ThumbnailLoader（后台解码 + 照片内容哈希缓存），
/// 无照片时用主题色画笔占位；有照片但还没解出来时灰底画笔，解完淡入
private struct WorkThumbnailView: View {
    let data: Data?

    /// 行内缩略图 48pt（@3x → 144px），沿用原实现 120 的解码粒度
    private static let maxSide: CGFloat = 120

    /// 已解好的图和它的 key：换照片 / 行复用导致 key 变时，旧图立刻作废
    @State private var image: UIImage?
    @State private var imageKey: String?

    var body: some View {
        Color.clear
            .frame(width: 48, height: 48)
            .overlay { photo }
            .clipShape(RoundedRectangle(cornerRadius: 8))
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
        if data == nil {
            // 没有照片：主题色底 + 画笔，和原来一致
            ZStack {
                Theme.accent.opacity(0.15)
                Image(systemName: "paintbrush")
                    .foregroundStyle(Theme.accent)
            }
        } else {
            ZStack {
                // 占位底一直在：淡入过程中不会透出行的背景
                Color(uiColor: .secondarySystemFill)
                Image(systemName: "paintbrush")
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
}
