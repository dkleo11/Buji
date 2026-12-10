import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// 手动安装识别模型：App 内下载不到时，让用户从 GitHub Release 自己下载 zip 再导入。
/// 不依赖网络下载通道，只用系统文件选择器；App 会自己解压并校验，用户不用解压。
struct ModelImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var modelStore = ModelStore.shared

    @State private var showImporter = false
    /// 用户点了「取消导入」：在状态行里显示取消后的说明（phase 已回到 .missing/.installed）
    @State private var didCancelImport = false
    /// 复制地址 / 文件读取失败等一次性提示
    @State private var notice: String?
    /// 延迟提示的轮次：文件选择器 / alert 退场期间 present 会被 UIKit 拒绝且 SwiftUI 不重试，
    /// 用轮次保证只有最后一次请求落地，旧提示不会盖掉新提示
    @State private var noticeSeq = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    step(1, "点「打开下载页」，用 Safari 打开 GitHub 的模型发布页。")
                    step(2, "在页面下方 Assets 里下载 \(ModelStore.manualDownloadFileName)（约 \(ModelStore.estimatedSizeMB) MB）。下载后不用解压。")
                    step(3, "回到布迹点「选择模型包」，在文件选择里选中刚下载的 zip；如果已经解压成文件夹，也可以直接选文件夹。")
                } header: {
                    Text("手动下载")
                } footer: {
                    Text("只需要下载一次，装好后完全离线使用。GitHub 在部分网络下打开较慢，可以复制地址到浏览器重试。")
                }

                Section {
                    Link(destination: ModelStore.manualDownloadPageURL) {
                        HStack {
                            Label("打开下载页", systemImage: "safari")
                            Spacer()
                            Text("GitHub")
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(ModelStore.manualDownloadPageURL.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Button {
                        UIPasteboard.general.string = ModelStore.manualDownloadPageURL.absoluteString
                        presentNotice("已复制下载页地址")
                    } label: {
                        Label("复制下载页地址", systemImage: "doc.on.doc")
                    }
                } header: {
                    Text("在哪下载")
                } footer: {
                    Text("下载哪个文件：\(ModelStore.manualDownloadFileName)。下载页顶部是说明，zip 在页面底部的 Assets 里。")
                }

                Section {
                    statusRow
                    Button {
                        showImporter = true
                    } label: {
                        Label("选择模型包", systemImage: "square.and.arrow.down")
                    }
                    .disabled(isBusy)
                } header: {
                    Text("导入")
                } footer: {
                    Text("导入时会校验模型文件。包不完整或无法加载会给出提示，不会影响已安装的模型。")
                }
            }
            .navigationTitle("手动安装识别模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.zip, .folder]
            ) { result in
                switch result {
                case .success(let url):
                    didCancelImport = false
                    modelStore.importPackage(from: url)
                case .failure(let error):
                    // 用户在文件选择器里点取消不算错误
                    let ns = error as NSError
                    guard !(ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) else { return }
                    // 选择器退场动画还没结束时立刻弹 alert 会被 UIKit 拒绝，notice 会卡住不再弹
                    presentNotice("文件无法读取，请重试", afterDismiss: true)
                }
            }
            .alert(notice ?? "", isPresented: Binding(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )) {
                Button("好", role: .cancel) {}
            }
            .onChange(of: modelStore.phase) { _, newPhase in
                // 新一轮导入开始时清掉上一次的「已取消」说明
                if case .installing = newPhase { didCancelImport = false }
            }
        }
    }

    /// 统一的一次性提示入口。文件选择器 / alert 的退场动画期间直接改 `notice`
    /// 会被 UIKit 拒绝 present，而且 SwiftUI 不会重试（notice 卡在非 nil，之后的提示都不再弹）。
    private func presentNotice(_ text: String, afterDismiss: Bool = false) {
        noticeSeq += 1
        let seq = noticeSeq
        Task { @MainActor in
            if afterDismiss {
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            guard seq == noticeSeq else { return }
            notice = text
        }
    }

    private var isBusy: Bool {
        switch modelStore.phase {
        case .downloading, .installing: return true
        default: return false
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch modelStore.phase {
            case .installed:
                Label("识别模型已安装", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if let failure = modelStore.lastImportFailure {
                    // 导入失败不影响已安装的模型文件：单独给出提示，不把状态误报成「未安装 / 下载失败」
                    VStack(alignment: .leading, spacing: 4) {
                        Text("这次导入没有成功：\(failure)")
                            .foregroundStyle(.red)
                        Text("磁盘上原有的模型文件没有受影响。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            case .downloading:
                Text("App 内正在下载模型。等这次下载结束再导入，避免两边同时安装。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .installing:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在导入并校验模型…")
                }
                if modelStore.canCancelImport {
                    Text("取消后不会安装这次选择的内容；已安装的模型不受影响。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(role: .destructive) {
                        didCancelImport = true
                        modelStore.cancelImport()
                    } label: {
                        Label("取消导入", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                }
            case .missing:
                Text("当前未安装识别模型")
                    .foregroundStyle(.secondary)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 4) {
                    Text(message)
                        .foregroundStyle(.red)
                    Text("可以重新选择文件导入；也可以稍后再试 App 内下载。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if didCancelImport {
                Text("已取消导入。可以重新选择模型包，或稍后再试 App 内下载。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func step(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(index).")
                .font(.footnote.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
        }
    }
}
