import SwiftUI

/// 四个 tab：布料 / 辅料 / 作品 / 设置
struct RootTabView: View {
    enum Tab: Hashable { case fabric, supplies, works, settings }

    @State private var selection: Tab = .fabric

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
    }
}
