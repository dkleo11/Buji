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
        .sheet(isPresented: $showEdit) {
            WorkFormView(work: work)
        }
        .task(id: work.photoData) {
            // 详情大图（最长边约 400 点）在后台解码，别在主线程解 1200px
            guard let data = work.photoData else {
                photo = nil
                return
            }
            photo = await Task.detached(priority: .userInitiated) {
                ImageStore.thumbnail(from: data, maxSide: 400)
            }.value
        }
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
        // 先把库存还回去，再退出页面，等页面消失后再删对象
        work.revertFromInventory(context: context)
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            context.delete(work)
            do {
                try context.save()
            } catch {
                // 删除没写进库就把上面还回去的库存也撤回，否则作品还在、库存却被还了一次，再删一次会还两次
                context.rollback()
            }
        }
    }
}
