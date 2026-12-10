import SwiftUI

/// 根视图弹窗排队条件：系统同一时刻只接受一个 alert / sheet presentation，
/// 更新提示必须等数据库告警、模型询问、说明页都退场（优先级：数据库 > 模型 > 更新）
enum UpdateAlertGate {
    static func canPresent(
        hasPrompt: Bool,
        storageAlert: Bool,
        modelAlert: Bool,
        importSheet: Bool,
        updateAlert: Bool
    ) -> Bool {
        hasPrompt && !storageAlert && !modelAlert && !importSheet && !updateAlert
    }
}

/// 四个 tab：布料 / 辅料 / 作品 / 设置
struct RootTabView: View {
    enum Tab: Hashable { case fabric, supplies, works, settings }

    /// 磁盘库打不开、本次使用内存库时由 App 传入说明；正常为 nil
    var storageWarning: String? = nil

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var selection: Tab = .fabric
    @State private var showStorageWarning = false
    @State private var showModelPrompt = false
    /// 手动下载 / 导入模型包的说明页
    @State private var showImportSheet = false
    /// 更新提示已到达、但前面还有弹窗 / 说明页时先排队：系统同一时刻只接受一个 alert，
    /// 同帧争抢会直接丢掉后一个（更新提示被吞、或把数据库告警顶掉）
    @State private var showUpdateAlert = false
    /// 内存库提示条点「数据管理」时，让设置页直接展开数据管理
    @State private var showDataManagement = false
    /// 根视图只需要在首启 / 回前台时调用 `ModelStore` 的动作，不显示任何 `@Published` 状态。
    /// 以前用 `@ObservedObject`：每次下载进度（`phase = .downloading(x)`）变化都会让整个
    /// 根视图（含 TabView）重新求值。现在改为普通引用，彻底断开这条高频重算路径；
    /// 需要展示进度的页面（设置 / 导入 sheet）各自观察。
    private let modelStore = ModelStore.shared
    @ObservedObject private var updateChecker = UpdateChecker.shared

    var body: some View {
        VStack(spacing: 0) {
            // 内存库期间常驻提示条：告警弹窗可以被关掉、也可能被别的 presentation 挡掉，
            // 但「这次修改不保存」必须一直在视野里。放在内容上方，不遮挡任何界面。
            if storageWarning != nil {
                memoryStorageBanner
            }
            tabs
        }
        .onAppear {
            if storageWarning != nil {
                showStorageWarning = true
            } else {
                askModelDownloadIfNeeded()
            }
            presentUpdateIfIdle()
        }
        .onChange(of: scenePhase) { _, phase in
            // App 在后台时普通 URLSession 的下载可能被系统断开、失败回调不保证送达：
            // 回前台核对一次，别让进度条永远转圈（见 ModelStore.reconcileDownloadAfterForeground）
            if phase == .active {
                modelStore.reconcileDownloadAfterForeground()
            }
            // 内存库期间改动不落盘：每次从后台回到前台再提醒一次（常驻提示条负责一直可见）。
            // 别的弹窗 / 说明页在台前时不抢这次 presentation，下一次回前台再弹。
            guard phase == .active, storageWarning != nil,
                  !showModelPrompt, !showImportSheet, !showUpdateAlert else { return }
            showStorageWarning = true
        }
        .onChange(of: updateChecker.prompt) { _, prompt in
            guard prompt != nil else { return }
            presentUpdateIfIdle()
        }
        // 前一个弹窗 / 说明页退场后再让更新提示出场（优先级：数据库告警 > 模型询问 > 更新提示）
        .onChange(of: showStorageWarning) { _, showing in
            if !showing { presentUpdateIfIdle() }
        }
        .onChange(of: showModelPrompt) { _, showing in
            if !showing { presentUpdateIfIdle() }
        }
        .onChange(of: showImportSheet) { _, showing in
            if !showing { presentUpdateIfIdle() }
        }
        .alert("无法打开数据库", isPresented: $showStorageWarning) {
            Button("好", role: .cancel) {}
        } message: {
            Text(storageWarning ?? "")
        }
        .alert("下载识别模型", isPresented: $showModelPrompt) {
            Button("立即下载") { modelStore.downloadAndInstall() }
            Button("手动下载") { openManualImportSheet() }
            Button("以后再说", role: .cancel) {}
        } message: {
            Text("布迹的拍照自动识别（识别颜色与花纹）需要约 \(ModelStore.estimatedSizeMB) MB 的识别模型，只需下载一次，之后完全离线使用。\n\n如果 App 内下载失败，可以在 GitHub（dkleo11/buji-coreml-model）手动下载 \(ModelStore.manualDownloadFileName) 后导入，点「手动下载」查看步骤。也可以在「设置 › 数据管理」里下载或导入。")
        }
        .alert(
            updateChecker.prompt.map { "发现新版本 \($0.version)" } ?? "发现新版本",
            isPresented: Binding(
                get: { showUpdateAlert && updateChecker.prompt != nil },
                set: { showing in
                    guard !showing else { return }
                    showUpdateAlert = false
                    // 关闭即消费：用户真正看到并关掉了弹窗，这时才记录「该版本已提示过」。
                    // 检测到新版本时就落记录的话，弹窗还在排队时被杀会让这个版本永远不再提示。
                    updateChecker.markPromptDismissed()
                }
            ),
            presenting: updateChecker.prompt
        ) { _ in
            Button("前往下载") { openURL(UpdateChecker.downloadPageURL) }
            Button("以后再说", role: .cancel) {}
        } message: { item in
            Text(updateAlertMessage(for: item))
        }
        .sheet(isPresented: $showImportSheet) {
            ModelImportSheet()
        }
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            FabricHomeView()
                .tabItem { Label("布料", systemImage: "square.stack.3d.up.fill") }
                .tag(Tab.fabric)

            SupplyHomeView()
                .tabItem { Label("辅料", systemImage: "scissors") }
                .tag(Tab.supplies)

            WorkHomeView()
                .tabItem { Label("作品", systemImage: "paintbrush.fill") }
                .tag(Tab.works)

            SettingsView(openDataManagement: $showDataManagement)
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(Tab.settings)
        }
        .tint(Theme.accent)
    }

    /// 内存库常驻提示条：点一下跳到「设置 › 数据管理」，导出备份 / 看当前状态
    private var memoryStorageBanner: some View {
        Button {
            selection = .settings
            showDataManagement = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                Text("本次使用内存存储，修改不会保存")
                    .font(.footnote.weight(.medium))
                Spacer(minLength: 4)
                Text("数据管理")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity)
            .background(Theme.scrapColor.opacity(0.18))
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开设置中的数据管理")
    }

    /// alert 的按钮动作发生在 alert 还在退场的时候：此时直接 present sheet 会被 UIKit 拒绝
    /// （presenting 控制器仍是那个正在 dismiss 的 alert），而且 showImportSheet 会卡在 true，
    /// 之后在这个界面里再点「手动下载」也不会再弹。先关掉 alert，等退场完再 present。
    private func openManualImportSheet() {
        showModelPrompt = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            showImportSheet = true
        }
    }

    /// 第一次打开时问一次；拒绝过就不再自动弹（设置页仍有入口）
    private func askModelDownloadIfNeeded() {
        guard !modelStore.promptAsked, !ModelStore.allModelsInstalled else { return }
        modelStore.promptAsked = true
        showModelPrompt = true
    }

    /// 更新提示排队：数据库告警 / 模型询问 / 说明页都退场后再出场。
    /// 同一个 UIAlertController 正在退场时 present 新的会被 UIKit 拒绝，SwiftUI 不会重试
    /// （isPresented 会卡在 true，这一版更新就再也不提示了），所以等 0.4s 并在弹前重新检查条件。
    @MainActor
    private func presentUpdateIfIdle() {
        guard UpdateAlertGate.canPresent(
            hasPrompt: updateChecker.prompt != nil,
            storageAlert: showStorageWarning,
            modelAlert: showModelPrompt,
            importSheet: showImportSheet,
            updateAlert: showUpdateAlert
        ) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard UpdateAlertGate.canPresent(
                hasPrompt: updateChecker.prompt != nil,
                storageAlert: showStorageWarning,
                modelAlert: showModelPrompt,
                importSheet: showImportSheet,
                updateAlert: showUpdateAlert
            ) else { return }
            showUpdateAlert = true
        }
    }

    private func updateAlertMessage(for item: UpdateChecker.NewVersion) -> String {
        var parts: [String] = []
        if !item.notes.isEmpty { parts.append(item.notes) }
        parts.append("在 AltStore / 侧载工具里刷新软件源即可更新，也可以点「前往下载」打开 GitHub 发布页。")
        return parts.joined(separator: "\n\n")
    }
}
