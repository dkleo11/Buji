import SwiftUI
import SwiftData
import UIKit
import UniformTypeIdentifiers

/// 设置页「数据」区的两行：导出数据（点击后才生成备份 → 系统分享面板）/ 导入数据（fileImporter → 确认 → 写入）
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
    /// 正在读文件并解析：期间禁用「导入数据」，避免两轮解析互相覆盖 pendingBackup
    @State private var isParsing = false
    /// 解析轮次：重新选文件后，旧一轮晚到的结果直接丢弃
    @State private var parseSeq = 0
    /// 提示轮次：延迟弹出的提示只在没有更新提示时生效
    @State private var noticeSeq = 0
    /// 用户点了「导出数据」、正在生成备份（body 本身不构造备份）
    @State private var isPreparingExport = false
    /// 已写到临时目录、等待系统分享的备份文件（只持有 URL，不持有照片）
    @State private var exportFile: ExportFile?

    /// 与 `DataTransfer.swift` 的 `BackupLimits.maxBytes` 同一个常量（那边是 private enum，通过 `DataTransfer.maxBackupBytes` 取）。
    /// 那份上限在 `parseBackup` 里生效，已经在 `Data(contentsOf:)` 读完之后了；128 MB 的 JSON
    /// 先整个读进内存本身就可能把 App 顶爆，所以读取前先按文件大小挡一次。
    private static var maxBackupBytes: Int { DataTransfer.maxBackupBytes }

    var body: some View {
        Group {
            exportRow
            importRow
        }
    }

    // MARK: - 导出

    /// H1：`body` 只读三个 `@Query` 的计数，不再构造 `BujiBackup`——之前 `ShareLink(item:)`
    /// 的 item 在每次 body 求值时都会 `makeBackup`，把全库照片 fault 进内存（打开数据管理就可能 OOM）。
    /// 现在按钮点击才生成：照片只在用户主动导出时读一次，编码/写盘完就把 DTO 图释放掉，
    /// 随后分享面板只拿到一个临时文件 URL。
    private var exportRow: some View {
        Button {
            prepareExport()
        } label: {
            LabeledContent {
                if isPreparingExport {
                    ProgressView()
                } else {
                    Text(summary)
                }
            } label: {
                Label("导出数据", systemImage: "square.and.arrow.up")
            }
        }
        .disabled(isPreparingExport)
        .sheet(item: $exportFile) { file in
            ActivityView(items: [file.url])
        }
    }

    /// 点击「导出数据」→ 主线程快照记录（`@Query` 属于主上下文，照片 Data 在这里一次性读出）
    /// → 后台编码并写临时文件 → 成功才弹系统分享面板；失败给出可读提示，而不是什么都没发生
    private func prepareExport() {
        guard !isPreparingExport else { return }
        isPreparingExport = true
        Task { @MainActor in
            // 先让「正在准备」有一帧渲染时间；makeBackup 必须在主线程读 SwiftData 记录
            await Task.yield()
            let backup = DataTransfer.makeBackup(fabrics: fabrics, supplies: supplies, works: works)
            let result = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
                do {
                    return .success(try DataTransfer.writeBackupFile(backup))
                } catch {
                    return .failure(error)
                }
            }.value
            isPreparingExport = false
            switch result {
            case .success(let url):
                exportFile = ExportFile(url: url)
            case .failure:
                // 编码 / 写盘失败（磁盘满、tmp 不可写等）：系统分享面板此时还没出现，
                // 不提示的话用户只会看到按钮闪一下。分享面板内部的分享失败由系统自己报错。
                showNotice("导出失败，请检查设备剩余存储空间后重试")
            }
        }
    }

    /// 与「数据管理 › 清空记录」的量词保持一致（块 / 种 / 件）
    private var summary: String {
        "\(fabrics.count) 块布料 · \(supplies.count) 种辅料 · \(works.count) 件作品"
    }

    // MARK: - 导入

    private var importRow: some View {
        Button {
            showImporter = true
        } label: {
            Label("导入数据", systemImage: "square.and.arrow.down")
        }
        // 解析几十 MB 的备份要一点时间；这期间再选一次文件会让两轮结果互相覆盖
        .disabled(isParsing)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            handlePickedFile(result)
        }
        .alert(confirmTitle, isPresented: confirmPresented) {
            Button("确定") {
                guard let backup = pendingBackup else { return }
                pendingBackup = nil
                performImport(backup)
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
        return "将导入 \(c.fabrics) 块布料、\(c.supplies) 种辅料、\(c.works) 件作品"
    }

    private func handlePickedFile(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            // 读文件之前先看大小：超大备份直接拒绝，不把整个 JSON 读进内存。
            // 取不到大小（如尚未下载的 iCloud 占位文件）就照常读，交给 `parseBackup` 的字节上限兜底。
            if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               fileSize > Self.maxBackupBytes {
                if accessed { url.stopAccessingSecurityScopedResource() }
                // 与 parseBackup 里的字节闸门走同一条错误与文案，避免「超过 128MB」和「备份文件过大（…）」两种说法
                showParseError(DataTransferError.backupTooLarge(bytes: fileSize, limit: Self.maxBackupBytes))
                return
            }
            parseSeq += 1
            let seq = parseSeq
            isParsing = true
            // 含照片的备份可能几十 MB：读文件 + JSON 解析都放后台，别把主线程卡住几秒
            Task { @MainActor in
                let parsed = await Task.detached(priority: .userInitiated) { () -> Result<BujiBackup, Error> in
                    do {
                        let data = try Data(contentsOf: url)
                        return .success(try DataTransfer.parseBackup(data))
                    } catch {
                        return .failure(error)
                    }
                }.value
                if accessed { url.stopAccessingSecurityScopedResource() }
                // 已经重新选过文件：这一轮的结果过期，丢掉（不能覆盖新一轮的 pendingBackup）
                guard seq == parseSeq else { return }
                isParsing = false
                switch parsed {
                case .success(let backup):
                    pendingBackup = backup
                case .failure(let error):
                    showParseError(error)
                }
            }
        case .failure(let error):
            // 用户取消选择时不弹提示；其余是选文件本身失败（权限 / 文件被移走），与备份内容无关。
            // 这里发生在文件选择器退场动画的同一帧：立刻 request alert 会被 UIKit 拒绝，
            // notice 还会卡在非 nil（后续提示全被吞），所以走延迟提示路径（L11）
            let ns = error as NSError
            guard !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) else { return }
            showNotice("无法读取所选文件，请确认文件已下载到本机后重试", afterDismiss: true)
        }
    }

    /// 把解析错误翻译成用户能看懂的一句话。文案只在 `DataTransferError.errorDescription` 维护一份，
    /// 这里不再复制六个 case 的字符串（两处各写一份必然会漂移）；非解析层错误 = 读文件阶段失败
    /// （iCloud 占位文件未下载、安全作用域权限失效等），与「备份内容损坏」区分开。
    /// 调用点都紧跟在文件选择器回调之后（大小预检 / 后台解析结束），picker 可能还在退场，
    /// 统一走 `afterDismiss` 延迟提示，避免同帧 alert 竞态（L11）
    private func showParseError(_ error: Error) {
        guard let transferError = error as? DataTransferError,
              let message = transferError.errorDescription else {
            showNotice("无法读取所选文件，请确认文件已下载到本机后重试", afterDismiss: true)
            return
        }
        showNotice(message, afterDismiss: true)
    }

    /// 统一的提示出口。`afterDismiss` 用于「确认导入」按钮与 `fileImporter` 回调：点「确定」/选完文件时，
    /// 弹窗或文件选择器还在退场，同一帧再 request 第二个 alert 会被 UIKit 拒绝
    /// （presenting 仍是那个正在 dismiss 的控制器），而且 notice 会卡在非 nil，之后所有提示都不再弹。
    /// 等退场结束再给结果。
    private func showNotice(_ text: String, afterDismiss: Bool = false) {
        noticeSeq += 1
        let seq = noticeSeq
        guard afterDismiss else {
            notice = text
            return
        }
        notice = nil
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            // 这 0.4 秒里又出了新提示（比如用户马上又选了一次文件）：让新的那条说话
            guard seq == noticeSeq else { return }
            notice = text
        }
    }

    private func performImport(_ backup: BujiBackup) {
        let existing = ExistingRecordIDs(fabrics: fabrics, supplies: supplies, works: works)
        do {
            let result = try DataTransfer.importBackup(backup, into: context, existing: existing)
            showNotice("已导入 \(result.imported) 条，跳过 \(result.skipped) 条已存在的记录", afterDismiss: true)
        } catch {
            context.rollback()
            showNotice("导入失败", afterDismiss: true)
        }
    }
}

/// 已经写到临时目录、等待分享的备份文件：只持有 URL，不持有 DTO / 照片 Data
private struct ExportFile: Identifiable {
    var id: URL { url }
    let url: URL
}

/// 系统分享面板。用 `UIActivityViewController` 而不是 `ShareLink`：`ShareLink` 的 item 必须在
/// body 里构造，没有「点击后再生成」的编程入口；这里分享的是已经落盘的临时文件 URL。
/// 面板内部的分享失败（例如保存到「文件」失败）由系统自己提示，App 侧没有可靠的错误回调。
private struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
