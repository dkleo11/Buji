import SwiftUI

/// 四个 tab：布料 / 辅料 / 作品 / 设置
struct RootTabView: View {
    enum Tab: Hashable { case fabric, supplies, works, settings }

    /// 磁盘库打不开、本次使用内存库时由 App 传入说明；正常为 nil
    var storageWarning: String? = nil

    @State private var selection: Tab = .fabric
    @State private var showStorageWarning = false
    @State private var showModelPrompt = false
    @ObservedObject private var modelStore = ModelStore.shared

    var body: some View {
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

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(Tab.settings)
        }
        .tint(Theme.accent)
        .onAppear {
            if storageWarning != nil { showStorageWarning = true }
            askModelDownloadIfNeeded()
        }
        .alert("无法打开数据库", isPresented: $showStorageWarning) {
            Button("好", role: .cancel) {}
        } message: {
            Text(storageWarning ?? "")
        }
        .alert("下载识别模型", isPresented: $showModelPrompt) {
            Button("立即下载") { modelStore.downloadAndInstall() }
            Button("以后再说", role: .cancel) {}
        } message: {
            Text("布迹的拍照自动识别（识别颜色与花纹）需要约 \(ModelStore.estimatedSizeMB) MB 的识别模型，只需下载一次，之后完全离线使用。也可以稍后在「设置 › 数据管理」里下载。")
        }
    }

    /// 第一次打开时问一次；拒绝过就不再自动弹（设置页仍有入口）
    private func askModelDownloadIfNeeded() {
        guard !modelStore.promptAsked, !ModelStore.allModelsInstalled else { return }
        modelStore.promptAsked = true
        showModelPrompt = true
    }
}
