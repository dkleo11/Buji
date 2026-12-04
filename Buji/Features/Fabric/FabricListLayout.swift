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

/// 列表行 / 编辑排序行共用的小缩略图。解码方式和 FabricCardView 一致
/// （ImageStore.thumbnail + 以照片 Data 为键的 NSCache），没有照片时用主色色块 + 色名占位，
/// 已废弃的在左上角标出来，和网格卡片一样
struct FabricThumbnailView: View {
    let fabric: Fabric
    var side: CGFloat = 56
    var cornerRadius: CGFloat = 8

    /// 缩略图内存缓存（key 是照片 Data，按内容比较）；小图占内存少，32MB 足够
    private static let cache: NSCache<NSData, UIImage> = {
        let c = NSCache<NSData, UIImage>()
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()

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
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(fabric.swatchColor.relativeBrightness > 0.6 ? Color.black : Color.white)
                    .lineLimit(1)
                    .padding(.horizontal, 2)
            }
        }
    }

    /// 行内缩略图最大 56pt，解码到 180px（@3x 够用）即可，不像卡片那样解到 540px
    private static func thumbnail(for data: Data) -> UIImage? {
        let key = data as NSData
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = ImageStore.thumbnail(from: data, maxSide: 60) else { return nil }
        cache.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
}
