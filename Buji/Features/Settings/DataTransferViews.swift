import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// 设置页「数据」区的两行：导出数据（ShareLink）/ 导入数据（fileImporter → 确认 → 写入）
struct DataTransferRows: View {
    @Environment(\.modelContext) private var context
    @Query private var fabrics: [Fabric]
    @Query private var supplies: [Supply]
    @Query private var works: [Work]

    @State private var showImporter = false
    /// 解析成功、等待用户确认的备份
    @State private var pendingBackup: BujiBackup?
    /// 结果 / 错误提示
    @State private var notice: String?

    var body: some View {
        Group {
            exportRow
            importRow
        }
    }

    // MARK: - 导出

    private var exportRow: some View {
        ShareLink(
            item: BackupFile(backup: DataTransfer.makeBackup(fabrics: fabrics, supplies: supplies, works: works)),
            preview: SharePreview("布迹备份")
        ) {
            LabeledContent {
                Text(summary)
            } label: {
                Label("导出数据", systemImage: "square.and.arrow.up")
            }
        }
    }

    private var summary: String {
        "\(fabrics.count) 块布料 · \(supplies.count) 项辅料 · \(works.count) 个作品"
    }

    // MARK: - 导入

    private var importRow: some View {
        Button {
            showImporter = true
        } label: {
            Label("导入数据", systemImage: "square.and.arrow.down")
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            handlePickedFile(result)
        }
        .alert(confirmTitle, isPresented: confirmPresented) {
            Button("确定") {
                if let backup = pendingBackup { performImport(backup) }
            }
            Button("取消", role: .cancel) {
                pendingBackup = nil
            }
        }
        .alert(notice ?? "", isPresented: noticePresented) {
            Button("好", role: .cancel) {}
        }
    }

    private var confirmPresented: Binding<Bool> {
        Binding(get: { pendingBackup != nil }, set: { if !$0 { pendingBackup = nil } })
    }

    private var noticePresented: Binding<Bool> {
        Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
    }

    /// 「将导入 N 块布料、N 项辅料、N 个作品」——按去重后真正会写入的条数
    private var confirmTitle: String {
        guard let backup = pendingBackup else { return "" }
        let existing = ExistingRecordIDs(fabrics: fabrics, supplies: supplies, works: works)
        let c = DataTransfer.newCounts(of: backup, existing: existing)
        return "将导入 \(c.fabrics) 块布料、\(c.supplies) 项辅料、\(c.works) 个作品"
    }

    private func handlePickedFile(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                pendingBackup = try DataTransfer.parseBackup(data)
            } catch DataTransferError.notBujiBackup {
                notice = "不是布迹的备份文件"
            } catch {
                notice = "文件无法读取"
            }
        case .failure(let error):
            // 用户取消选择时不弹提示
            let ns = error as NSError
            guard !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) else { return }
            notice = "文件无法读取"
        }
    }

    private func performImport(_ backup: BujiBackup) {
        pendingBackup = nil
        let existing = ExistingRecordIDs(fabrics: fabrics, supplies: supplies, works: works)
        do {
            let result = try DataTransfer.importBackup(backup, into: context, existing: existing)
            notice = "已导入 \(result.imported) 条，跳过 \(result.skipped) 条已存在的记录"
        } catch {
            context.rollback()
            notice = "导入失败"
        }
    }
}
