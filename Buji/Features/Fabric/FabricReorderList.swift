import SwiftUI
import SwiftData

/// 自定义排序的编辑列表：右侧系统拖动手柄排序，每次移动立刻把顺序写回 sortOrder 并保存，
/// 所以任何时候退出（「完成」、切排序方式、切浏览页）都已经保留了顺序
struct FabricReorderList: View {
    /// 进入编辑态时 orderedFabrics 的快照，拖动时原位调整
    @Binding var items: [Fabric]
    @Environment(\.modelContext) private var context

    var body: some View {
        VStack(spacing: 0) {
            // 说明放在 List 外面：List 行有最小高度，放里面会被撑出一圈空白
            Text("按住右侧 ≡ 拖动调整顺序")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            List {
                ForEach(items) { fabric in
                    FabricReorderRow(fabric: fabric)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8))
                }
                .onMove(perform: move)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
        }
    }

    /// 不提供 onDelete，编辑态只会出现拖动手柄，不会出现删除控件
    private func move(from source: IndexSet, to destination: Int) {
        let before = items
        items.move(fromOffsets: source, toOffset: destination)
        for (index, fabric) in items.enumerated() {
            fabric.sortOrder = index
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            // rollback 只把 sortOrder 恢复成移动前的值，@Binding 的快照仍是拖动后的顺序：
            // 不同步回来的话界面显示的顺序和库里不一致（退出编辑再进来会「跳回原位」）
            items = before
        }
    }
}

/// 编辑排序的行：缩略图 + 名称 + 「色名 · 花纹」，右侧手柄由系统在编辑态自动加
struct FabricReorderRow: View {
    let fabric: Fabric

    var body: some View {
        HStack(spacing: 12) {
            FabricThumbnailView(fabric: fabric, side: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(fabric.name)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(fabric.colorName) · \(fabric.pattern)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}
