import SwiftUI
import UIKit

/// 「全部布料」页的排列方式（rawValue 持久化到 UserDefaults，键 fabric.all.layout）
enum FabricAllLayout: String, CaseIterable, Identifiable {
    /// 两列卡片网格，默认
    case grid
    /// 一行一块布的列表
    case list

    var id: String { rawValue }

    var title: String { self == .grid ? "网格" : "列表" }

    /// 胶囊按钮上的图标显示的是「点一下会切到的那个排列」：网格态显示列表图标，列表态显示网格图标
    var toggleIcon: String { self == .grid ? "list.bullet" : "square.grid.2x2" }

    var toggleLabel: String { self == .grid ? "切换为列表排列" : "切换为网格排列" }
}

// MARK: - 列表排列

/// 「全部布料」列表排列：一行一块布，点行进详情；筛选、搜索、summary 都由父视图负责
struct FabricListLayout: View {
    let fabrics: [Fabric]

    var body: some View {
        List(fabrics) { fabric in
            NavigationLink(value: fabric) {
                FabricListRow(fabric: fabric)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

/// 列表行：56×56 缩略图 | 名称 + 「● 色名 · 花纹 · 剩余 N cm²」 | 价格
struct FabricListRow: View {
    let fabric: Fabric

    var body: some View {
        HStack(spacing: 12) {
            FabricThumbnailView(fabric: fabric)

            VStack(alignment: .leading, spacing: 3) {
                Text(fabric.name)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle()
                        .fill(fabric.swatchColor)
                        .frame(width: 10, height: 10)
                    Text("\(fabric.colorName) · \(fabric.pattern) · 剩余 \(Fmt.area(fabric.remainingAreaCm2))")
                        .lineLimit(1)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Text(Fmt.money(fabric.price))
                .font(.subheadline)
                .lineLimit(1)
                .layoutPriority(1)
        }
    }
}

// MARK: - 缩略图

/// 列表行 / 编辑排序行共用的小缩略图。解码走 ThumbnailLoader（后台解码 + 内容哈希缓存），
/// 没有照片时用主色色块 + 色名占位，已废弃的在左上角标出来，和网格卡片一样
struct FabricThumbnailView: View {
    let fabric: Fabric
    var side: CGFloat = 56
    var cornerRadius: CGFloat = 8

    /// 行内缩略图最大 56pt，解码到 60pt（@3x → 180px）即可，不像卡片那样解到 540px
    private static let maxSide: CGFloat = 60

    /// 已解好的图和它的 key：行复用 / 换照片时 key 变，旧图立刻作废
    @State private var image: UIImage?
    @State private var imageKey: String?

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            .overlay { photo }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(alignment: .topLeading) {
                if fabric.isDiscarded {
                    Text("已废弃")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.gray.opacity(0.85)))
                        .padding(3)
                }
            }
            // key 绑照片内容哈希：换照片、行复用都会换 key 重跑；行消失时 SwiftUI 取消任务，不再回填
            .task(id: loadKey) { await load() }
    }

    /// 当前照片 + 目标尺寸对应的缓存 key（没有照片时 nil）
    private var loadKey: String? {
        guard let data = fabric.photoData else { return nil }
        return ThumbnailKey.make(data, maxSide: Self.maxSide)
    }

    /// 当前该显示的图：优先本行解好的，其次是缓存里已经整备好的（滚动回来首帧直接出图，不闪占位）
    private var displayImage: UIImage? {
        guard let key = loadKey else { return nil }
        if imageKey == key, let image { return image }
        return ThumbnailLoader.shared.cachedImage(forKey: key)
    }

    /// 解码在后台跑，主线程只负责回填：命中缓存直接显示，未命中先占位、解完淡入
    private func load() async {
        guard let data = fabric.photoData, let key = loadKey else {
            image = nil
            imageKey = nil
            return
        }
        if let hit = ThumbnailLoader.shared.cachedImage(forKey: key) {
            image = hit
            imageKey = key
            return
        }
        // 换照片 / 行复用：旧图立即作废，解码期间显示占位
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
        if fabric.photoData == nil {
            // 没有照片：主色色块 + 色名（和原来一致）
            ZStack {
                fabric.swatchColor
                Text(fabric.colorName)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(fabric.swatchColor.relativeBrightness > 0.6 ? Color.black : Color.white)
                    .lineLimit(1)
                    .padding(.horizontal, 2)
            }
        } else {
            ZStack {
                // 占位底一直在：淡入过程中不会透出行的背景
                Color(uiColor: .secondarySystemFill)
                Image(systemName: "photo")
                    .font(.system(size: max(12, side * 0.32)))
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
