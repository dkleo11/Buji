import SwiftUI
import SwiftData

/// 布料详情：大图、颜色花纹、尺寸价格、使用情况、备注；菜单里编辑 / 废弃 / 恢复 / 删除
struct FabricDetailView: View {
    let fabric: Fabric

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    /// 作品数组字段进不了 #Predicate，先全取回再按这块布过滤；用 @Query 保证作品增删后这里跟着刷新
    @Query(sort: \Work.madeAt, order: .reverse) private var allWorks: [Work]

    @State private var heroImage: UIImage?
    @State private var showEdit = false
    @State private var showDiscardDialog = false
    @State private var showDeleteDialog = false
    @State private var toast: String?
    /// 失败提示必须配红色感叹号，绿底对勾会让用户以为操作成功了
    @State private var toastStyle: ToastStyle = .success

    private var works: [Work] {
        allWorks.filter { $0.fabricUsages.contains { $0.fabricID == fabric.id } }
    }

    var body: some View {
        Group {
            if isDetached {
                // 这块布已经在别处被删掉了（设置页「清空布料」，或删除后 0.4 秒延迟窗口内又被点开）。
                // 已删除的 SwiftData 对象只能读出陈旧快照、写回也会被静默丢弃，继续显示会误导用户：
                // 这里只渲染占位并立刻退回列表。
                Color.clear
                    .onAppear { dismiss() }
            } else {
                content
            }
        }
    }

    /// 布料是否已不在库里：`isDeleted` 覆盖「删除还没保存」的瞬间，
    /// `modelContext == nil` 覆盖「已删除并已保存」（SwiftData 保存后会把上下文引用置空）
    private var isDetached: Bool {
        fabric.isDeleted || fabric.modelContext == nil
    }

    private var content: some View {
        List {
            Section {
                hero
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                statusRow
            }

            Section("颜色与花纹") {
                LabeledContent("颜色") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(fabric.swatchColor)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                        Text(fabric.colorName)
                    }
                    // 色块是纯装饰，整行读成「颜色：红」而不是「圆圈、红」两个元素
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(fabric.colorName)
                }
                LabeledContent("分类", value: fabric.colorCategory)
                LabeledContent("花纹") {
                    Label(fabric.pattern, systemImage: fabric.patternValue.symbol)
                        // 花纹图标只是语义辅助，读屏只读花纹名，避免念出 SF Symbol 英文名
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(fabric.pattern)
                }
            }

            Section("尺寸与价格") {
                detailRow("尺寸", "\(Fmt.number(fabric.lengthCm)) × \(Fmt.number(fabric.widthCm)) cm")
                detailRow("原面积", Fmt.area(fabric.originalAreaCm2))
                detailRow("总价", Fmt.money(fabric.price))
                detailRow("单价", Fmt.pricePerM2(fabric.pricePerCm2))
            }

            Section("使用情况") {
                detailRow("已用面积", Fmt.area(fabric.usedAreaCm2))
                detailRow("剩余面积", Fmt.area(fabric.remainingAreaCm2))
                detailRow("剩余价值", Fmt.money(fabric.remainingValue))
                usedByWorks
            }

            if !fabric.notes.isEmpty {
                Section("备注") {
                    Text(fabric.notes)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(fabric.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showEdit = true
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    if fabric.isDiscarded {
                        Button {
                            restore()
                        } label: {
                            Label("恢复为可用", systemImage: "arrow.uturn.backward")
                        }
                    } else {
                        Button {
                            showDiscardDialog = true
                        } label: {
                            Label("废弃此布料", systemImage: "archivebox")
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        showDeleteDialog = true
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多操作")
            }
        }
        .sheet(isPresented: $showEdit) {
            FabricFormView(fabric: fabric)
        }
        // 菜单项不是真正的视图，弹窗挂不到按钮上，这里挂到列表由状态驱动
        .confirmationDialog("废弃此布料？", isPresented: $showDiscardDialog, titleVisibility: .visible) {
            Button("废弃", role: .destructive) { discard() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("剩余 \(Fmt.area(fabric.remainingAreaCm2)) 将不再可用，也不会计入任何作品")
        }
        .confirmationDialog("删除这块布料？", isPresented: $showDeleteDialog, titleVisibility: .visible) {
            Button("删除", role: .destructive) { deleteFabric() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复。作品里已经记下的用量不受影响。")
        }
        .toast($toast, style: toastStyle)
        .task(id: fabric.photoData) {
            guard let data = fabric.photoData else {
                heroImage = nil
                return
            }
            let decoded = await Task.detached(priority: .userInitiated) {
                ImageStore.thumbnail(from: data, maxSide: 400)
            }.value
            // 照片被换掉 / 详情页已退出时 `.task(id:)` 会取消旧任务：旧解码结果直接丢弃，
            // 否则旧图会在新任务之后回填，把刚换的照片盖回去
            guard !Task.isCancelled else { return }
            heroImage = decoded
        }
    }

    // MARK: - 顶部

    @ViewBuilder
    private var hero: some View {
        Group {
            if let heroImage {
                Image(uiImage: heroImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    fabric.swatchColor
                    Text(fabric.colorName)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(fabric.swatchColor.relativeBrightness > 0.6 ? Color.black : Color.white)
                        // 4:3 固定框内：大字号下允许换行并整体缩小，避免文字被框裁掉
                        .lineLimit(3)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                        .padding(10)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("布料照片：\(fabric.colorName)，\(fabric.pattern)")
    }

    private var statusRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("状态")
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 8)
            if fabric.isDiscarded {
                // 旧备份 / 早期版本可能只有 isDiscarded、没有 discardedAt：不编造当天日期
                Text(fabric.discardedAt.map { "已废弃 · \(Fmt.date($0))" } ?? "已废弃")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("可用")
                    .foregroundStyle(Theme.accent)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 使用情况

    /// 大字号（AX1–AX5）下 LabeledContent 的「标签 + 数值」挤在一行会把金额/面积压成两行或截断；
    /// ViewThatFits 先按原生左右布局测量，放不下时退化为上下两行。普通字号外观不变。
    private func detailRow(_ title: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            LabeledContent(title, value: value)
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(value)
                    .minimumScaleFactor(0.8)
            }
        }
    }

    private var usedByWorks: some View {
        let list = works
        return VStack(alignment: .leading, spacing: 8) {
            Text("用在了这些作品")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if list.isEmpty {
                Text("还没用过")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(list) { work in
                    let usages = work.fabricUsages.filter { $0.fabricID == fabric.id }
                    let total = usages.reduce(0) { $0 + $1.areaCm2 }
                    let discardedHere = usages.contains { $0.discardRemaining }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(work.title)
                        Text(
                            "\(Fmt.date(work.madeAt)) · 用了 \(Fmt.area(total))"
                                + (discardedHere ? " · 同时废弃了余料" : "")
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 操作

    private func discard() {
        // 0.4 秒删除窗口内又点开同一张卡时，菜单可能落到已删对象上：
        // 写已删对象的属性会被静默丢弃，iOS 17 上还可能因 invalidated model instance 闪退
        guard !isDetached else { return reportDeleted() }
        fabric.isDiscarded = true
        fabric.discardedAt = Date()
        persist("已废弃「\(fabric.name)」")
    }

    private func restore() {
        guard !isDetached else { return reportDeleted() }
        fabric.isDiscarded = false
        fabric.discardedAt = nil
        persist("已恢复为可用")
    }

    /// 已删对象不再写入；失败提示尽力而为（视图通常会立刻退回列表）
    private func reportDeleted() {
        toastStyle = .failure
        toast = "这块布料已经被删除"
    }

    /// 保存失败时 rollback 并如实提示；不能先报「已废弃」再悄悄丢掉写入
    private func persist(_ successMessage: String) {
        do {
            try context.save()
            toastStyle = .success
            toast = successMessage
        } catch {
            context.rollback()
            toastStyle = .failure
            toast = "操作失败，请重试"
        }
    }

    /// 先删除并保存成功，再退出详情页：save 失败时页面留着并弹失败提示。
    /// 不能像旧实现那样先 dismiss 再延迟删除——删除失败时用户已经回到列表，只看到对象还在，却没有任何提示。
    private func deleteFabric() {
        // 已删对象（settings 清空 / 别处删除）再 delete 没有意义，直接退出
        guard !isDetached else {
            dismiss()
            return
        }
        context.delete(fabric)
        do {
            try context.save()
            dismiss()
        } catch {
            // 删除没写进库就撤回：对象仍留在库里，页面别退，方便用户重试并如实告知失败
            context.rollback()
            // 失败 save 会让被删对象暂时从同一 context 的查询结果里消失；处理后列表才能立刻看到它还在
            context.processPendingChanges()
            toastStyle = .failure
            toast = "删除失败，请重试"
            NSLog("FabricDetailView 删除布料失败：\(error)")
        }
    }
}
