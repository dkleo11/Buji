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
        if let data = work.photoData, let image = WorkThumbnail.image(for: data, key: work.id) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Theme.accent.opacity(0.15))
                Image(systemName: "paintbrush")
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 48, height: 48)
        }
    }
}

/// 列表缩略图缓存：同一张照片不重复解码；照片换了（hash 变了）自动失效
@MainActor
private enum WorkThumbnail {
    private static var cache: [UUID: (hash: Int, image: UIImage)] = [:]

    static func image(for data: Data, key: UUID) -> UIImage? {
        let hash = data.hashValue
        if let cached = cache[key], cached.hash == hash {
            return cached.image
        }
        guard let image = ImageStore.thumbnail(from: data, maxSide: 120) else { return nil }
        // 简单上限：作品很多（且都带照片）时不让缩略图无限积累，清空后可见行会重新解码，代价很小
        if cache.count >= 300 { cache.removeAll(keepingCapacity: true) }
        cache[key] = (hash, image)
        return image
    }
}
