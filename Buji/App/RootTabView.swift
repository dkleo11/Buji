import SwiftUI

/// 四个 tab：布料 / 辅料 / 作品 / 设置
struct RootTabView: View {
    enum Tab: Hashable { case fabric, supplies, works, settings }

    /// 磁盘库打不开、本次使用内存库时由 App 传入说明；正常为 nil
    var storageWarning: String? = nil

    @State private var selection: Tab = .fabric
    @State private var showStorageWarning = false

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
        }
        .alert("无法打开数据库", isPresented: $showStorageWarning) {
            Button("好", role: .cancel) {}
        } message: {
            Text(storageWarning ?? "")
        }
    }
}
