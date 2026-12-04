import SwiftUI

/// 布料网格卡片：1:1 照片（无照片用色块）+ 右下角价格胶囊，下方名称与「● 深蓝 · 纯色」
struct FabricCardView: View {
    let fabric: Fabric

    /// 缩略图内存缓存（key 是照片 Data，按内容比较）
    private static let cache: NSCache<NSData, UIImage> = {
        let c = NSCache<NSData, UIImage>()
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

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
    }

    @ViewBuilder
    private var photo: some View {
        if let data = fabric.photoData, let image = Self.thumbnail(for: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                fabric.swatchColor
                Text(fabric.colorName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(fabric.swatchColor.relativeBrightness > 0.6 ? Color.black : Color.white)
            }
        }
    }

    private static func thumbnail(for data: Data) -> UIImage? {
        let key = data as NSData
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = ImageStore.thumbnail(from: data, maxSide: 180) else { return nil }
        cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
}
