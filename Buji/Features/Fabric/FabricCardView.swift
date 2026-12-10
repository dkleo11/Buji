import SwiftUI

/// 布料网格卡片：1:1 照片（无照片用色块）+ 右下角价格胶囊，下方名称与「● 深蓝 · 纯色」
struct FabricCardView: View {
    let fabric: Fabric

    /// 网格卡片缩略图按 180pt 解（@3x → 540px），和原来的缓存粒度一致
    private static let maxSide: CGFloat = 180

    /// 已解好的图和它的 key：换照片时 key 变，旧图立刻作废，不会留在卡片上
    @State private var image: UIImage?
    @State private var imageKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { photo }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .topLeading) {
                    if fabric.isDiscarded {
                        Text("已废弃")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.gray.opacity(0.85)))
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(Fmt.money(fabric.price))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(6)
                }

            Text(fabric.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)

            HStack(spacing: 5) {
                Circle()
                    .fill(fabric.swatchColor)
                    .frame(width: 8, height: 8)
                Text("\(fabric.colorName) · \(fabric.pattern)")
                    .lineLimit(1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        // key 绑照片内容哈希：换照片、行复用都会换 key 重跑；卡片消失时 SwiftUI 取消任务，不再回填
        .task(id: loadKey) { await load() }
    }

    /// 当前照片 + 目标尺寸对应的缓存 key（没有照片时 nil）
    private var loadKey: String? {
        guard let data = fabric.photoData else { return nil }
        return ThumbnailKey.make(data, maxSide: Self.maxSide)
    }

    /// 当前该显示的图：优先用本卡片解好的，其次是缓存里已经有整备好的（滚动回来首帧直接出图，不闪占位）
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
        // 换照片 / 换行：旧图立即作废，解码期间显示占位
        image = nil
        imageKey = key
        let decoded = await ThumbnailLoader.shared.image(
            forKey: key, data: data, maxSide: Self.maxSide
        )
        // 卡片消失或行被复用：任务已取消，结果不能回填（否则会显示到别人的卡片上）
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
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(fabric.swatchColor.relativeBrightness > 0.6 ? Color.black : Color.white)
            }
        } else {
            ZStack {
                // 占位底一直在：淡入过程中不会透出卡片背景
                Color(uiColor: .secondarySystemFill)
                Image(systemName: "photo")
                    .font(.title3)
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
