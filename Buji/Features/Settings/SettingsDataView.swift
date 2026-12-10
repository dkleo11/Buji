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
    @State private var confirmRemoveModels = false
    /// 手动导入模型包的说明页
    @State private var showImportSheet = false
    /// 识别模型按需下载状态
    @ObservedObject private var modelStore = ModelStore.shared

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

            Section {
                modelStatusRow
            } header: {
                Text("识别模型")
            } footer: {
                Text("拍照自动识别颜色与花纹所需，下载一次后完全离线使用。下载失败时，可在 GitHub（dkleo11/buji-coreml-model）手动下载 \(ModelStore.manualDownloadFileName)，用「从文件导入模型包」选中它，无需解压。")
            }
        }
        .navigationTitle("数据管理")
        .toast($toast, style: toastStyle)
        .sheet(isPresented: $showImportSheet) {
            ModelImportSheet()
        }
    }

    /// 识别模型状态行：未装下载 / 进度 / 失败重试 / 已装删除
    @ViewBuilder
    private var modelStatusRow: some View {
        switch modelStore.phase {
        case .installed:
            LabeledContent("识别模型", value: "已安装")
            if let failure = modelStore.lastImportFailure {
                // 导入失败不会动磁盘上已安装的模型：已装模型仍可用，只是这一次导入没成功。
                // 不展示这段的话，用户从导入页回到设置页就看不到失败原因，容易以为没导入过。
                VStack(alignment: .leading, spacing: 4) {
                    Text("本次导入没有成功：\(failure)")
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Text("原有的模型文件没有受影响，识别仍可正常使用。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                showImportSheet = true
            } label: {
                Label("从文件导入模型包", systemImage: "square.and.arrow.down")
            }
            Button(role: .destructive) {
                confirmRemoveModels = true
            } label: {
                Text("删除识别模型")
            }
            .confirmationDialog(
                "删除识别模型？",
                isPresented: $confirmRemoveModels,
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    modelStore.removeInstalledModels()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后自动识别不可用，可随时重新下载。")
            }
        case .missing:
            Button {
                modelStore.downloadAndInstall()
            } label: {
                LabeledContent("下载识别模型（约 \(ModelStore.estimatedSizeMB) MB）", value: "未安装")
            }
            Button {
                showImportSheet = true
            } label: {
                Label("从文件导入模型包", systemImage: "square.and.arrow.down")
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                Text("正在下载识别模型…")
                    .font(.footnote)
                ProgressView(value: progress)
                Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))% · 可离开本页，下载在后台继续")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("取消") { modelStore.cancelDownload() }
                    .font(.footnote)
            }
        case .installing:
            LabeledContent("识别模型", value: "正在安装…")
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                // 1.3.0 起这个分支也可能是「导入失败：…」，不再只有下载失败
                Text("安装失败")
                    .font(.footnote)
                    .foregroundStyle(.red)
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("从文件导入模型包") { showImportSheet = true }
                    .font(.footnote)
                Button("重试") { modelStore.downloadAndInstall() }
                    .font(.footnote)
            }
        }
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
