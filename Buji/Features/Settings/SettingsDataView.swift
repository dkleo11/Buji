import SwiftUI
import SwiftData

/// 数据管理：导出 / 导入（备份与迁移）+ 清空布料 / 辅料 / 作品（二次确认 + 绿色提示）
struct SettingsDataView: View {
    private enum ClearTarget: String, Identifiable {
        case fabric = "布料"
        case supply = "辅料"
        case work = "作品"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var context
    @Query private var fabrics: [Fabric]
    @Query private var supplies: [Supply]
    @Query private var works: [Work]
    @State private var toast: String?
    /// 失败提示用红色，绿底对勾会让人以为清空成功了
    @State private var toastStyle: ToastStyle = .success
    @State private var confirm: ClearTarget?

    var body: some View {
        List {
            Section {
                DataTransferRows()
            } header: {
                Text("备份")
            } footer: {
                Text("导出的文件包含全部布料、辅料、作品和照片，可导入到另一台设备。")
            }

            Section {
                clearRow("清空布料", detail: "\(fabrics.count) 块", target: .fabric)
                clearRow("清空辅料", detail: "\(supplies.count) 种", target: .supply)
                clearRow("清空作品", detail: "\(works.count) 件", target: .work)
            } header: {
                Text("清空记录")
            } footer: {
                Text("清空后无法恢复。清空作品不会自动返还布料剩余面积与辅料库存。")
            }
        }
        .navigationTitle("数据管理")
        .toast($toast, style: toastStyle)
    }

    private func clearRow(_ title: String, detail: String, target: ClearTarget) -> some View {
        Button(role: .destructive) {
            confirm = target
        } label: {
            LabeledContent(title, value: detail)
        }
        .confirmationDialog(
            "确认清空全部\(target.rawValue)？",
            isPresented: Binding(
                get: { confirm == target },
                set: { if !$0 { confirm = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("清空\(target.rawValue)", role: .destructive) {
                performClear(target)
            }
            Button("取消", role: .cancel) {
                confirm = nil
            }
        } message: {
            Text("共 \(count(of: target)) 条记录，清空后无法恢复。")
        }
    }

    private func count(of target: ClearTarget) -> Int {
        switch target {
        case .fabric: fabrics.count
        case .supply: supplies.count
        case .work: works.count
        }
    }

    private func performClear(_ target: ClearTarget) {
        switch target {
        case .fabric:
            fabrics.forEach { context.delete($0) }
        case .supply:
            supplies.forEach { context.delete($0) }
        case .work:
            works.forEach { context.delete($0) }
        }
        do {
            try context.save()
            toastStyle = .success
            toast = "已清空\(target.rawValue)"
        } catch {
            // 没写进库就撤回内存里的删除，别让半截状态留在 context 里被下一次 save 写进库
            context.rollback()
            toastStyle = .failure
            toast = "清空失败，请重试"
        }
    }
}
