import SwiftUI
import SwiftData
import UIKit

/// 作品详情：照片 / 标题 / 时间 / 备注 + 用布、辅料、成本合计
struct WorkDetailView: View {
    let work: Work

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    @State private var photo: UIImage?
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var toast: String?
    /// 删除失败必须用红色感叹号；绿色对勾会让用户以为已经删掉了
    @State private var toastStyle: ToastStyle = .success

    /// 作品是否已不在库里：`isDeleted` 覆盖「删除还没保存」的瞬间；
    /// `modelContext == nil` 覆盖「已删除并已保存」（SwiftData 保存后会把上下文引用置空，
    /// 此时 isDeleted 反而变回 false）。设置页「清空作品」后仍停留在本详情页、或删除后
    /// 0.4 秒延迟窗口内再次点开，都会落到这个状态。
    private var isDetached: Bool {
        work.isDeleted || work.modelContext == nil
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if let photo {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    Text(work.title)
                        .font(.title2.bold())
                    Text(Fmt.date(work.madeAt))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let duration = Fmt.duration(work.durationMinutes) {
                        Label("制作时长 \(duration)", systemImage: "clock")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !work.notes.isEmpty {
                        Text(work.notes)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            Section("用布") {
                if work.fabricUsages.isEmpty {
                    Text("没有用布")
                        .foregroundStyle(.secondary)
                }
                ForEach(work.fabricUsages) { usage in
                    fabricUsageRow(usage)
                }
            }

            Section("辅料") {
                if work.supplyUsages.isEmpty {
                    Text("没有用辅料")
                        .foregroundStyle(.secondary)
                }
                ForEach(work.supplyUsages) { usage in
                    supplyUsageRow(usage)
                }
            }

            Section("成本合计") {
                LabeledContent("布料", value: Fmt.money(work.fabricCost))
                LabeledContent("废弃损耗") {
                    Text(Fmt.money(work.scrapCost))
                        .foregroundStyle(work.scrapCost > 0 ? AnyShapeStyle(Theme.scrapColor) : AnyShapeStyle(.secondary))
                }
                LabeledContent("辅料", value: Fmt.money(work.supplyCost))
                LabeledContent {
                    Text(Fmt.money(work.totalCost))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                } label: {
                    Text("合计")
                        .font(.body.weight(.semibold))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(work.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        guard !isDetached else {
                            dismiss()
                            return
                        }
                        showEdit = true
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        // 等菜单收起后再弹确认框
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            showDeleteConfirm = true
                        }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                } label: {
                    Label("更多操作", systemImage: "ellipsis.circle")
                }
                .confirmationDialog("删除这件作品？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                    Button("删除作品", role: .destructive) {
                        deleteWork()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("删除后会恢复布料剩余面积和辅料库存")
                }
            }
        }
        .onAppear {
            // 切到设置页「清空作品」再回来（或 0.4 秒删除窗口内再次点开）时，这个作品可能已经不在库里；
            // 已删对象只能读出陈旧快照，继续停在详情页会让人误以为它还活着，直接退回列表
            if isDetached { dismiss() }
        }
        .sheet(isPresented: $showEdit) {
            WorkFormView(work: work)
        }
        .task(id: work.photoData) {
            // 详情大图（最长边约 400 点）在后台解码，别在主线程解 1200px
            guard let data = work.photoData else {
                photo = nil
                return
            }
            let decoded = await Task.detached(priority: .userInitiated) {
                ImageStore.thumbnail(from: data, maxSide: 400)
            }.value
            // 照片被换掉 / 详情页已退出时 `.task(id:)` 会取消旧任务：旧解码结果直接丢弃，
            // 否则旧图会在新任务之后回填，把刚换的照片盖回去
            guard !Task.isCancelled else { return }
            photo = decoded
        }
        .toast($toast, style: toastStyle)
    }

    // MARK: - 行

    private func fabricUsageRow(_ usage: FabricUsage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(usage.fabricName)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Fmt.money(usage.usageCost))
                        .font(.body.weight(.semibold))
                    Text("\(usage.sizeText) · \(Fmt.pricePerM2(usage.pricePerCm2))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if usage.discardRemaining {
                Text("含废弃损耗 \(Fmt.number(usage.discardedAreaCm2, maxDigits: 0)) cm² · \(Fmt.money(usage.discardCost))")
                    .font(.caption)
                    .foregroundStyle(Theme.scrapColor)
            }
        }
    }

    private func supplyUsageRow(_ usage: SupplyUsage) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(usage.supplyName)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.money(usage.cost))
                    .font(.body.weight(.semibold))
                Text("\(Fmt.number(usage.quantity)) \(usage.unit) · \(Fmt.money(usage.unitPrice))/\(usage.unit)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 删除

    private func deleteWork() {
        // 已删作品不能再回滚库存：revertFromInventory 会凭这个「不存在的作品」把面积 / 数量
        // 加回布料与辅料，delete 对已删对象是空操作，save 却会把加回去的库存写盘——库存凭空变多。
        guard !isDetached else {
            dismiss()
            return
        }
        // 回滚库存和删除对象放进同一次 save：要么一起写进库再退出页面，
        // 要么 save 失败时 rollback 一起撤回、留在页面并提示，不能像旧实现那样先 dismiss
        // 再延迟保存——失败时页面已经消失，用户看不到任何提示，会以为作品已经删掉。
        work.revertFromInventory(context: context)
        context.delete(work)
        do {
            try context.save()
            dismiss()
        } catch {
            // 删除没写进库就把上面还回去的库存也撤回，否则作品还在、库存却被还了一次，再删一次会还两次
            context.rollback()
            // 失败 save 会让被删作品暂时从同一 context 的查询结果里消失；处理后作品列表才能立刻看到它还在
            context.processPendingChanges()
            toastStyle = .failure
            toast = "删除失败，请重试"
            NSLog("WorkDetailView 删除作品失败：\(error)")
        }
    }
}
