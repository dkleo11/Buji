import SwiftUI

/// 设置 tab：外观 / 关于 / 数据管理（根页保持短，具体操作收二级页）
struct SettingsView: View {
    @AppStorage("themeMode") private var themeMode: String = ThemeMode.system.rawValue

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("外观", selection: $themeMode) {
                        ForEach(ThemeMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    NavigationLink {
                        AppIconSettingsView()
                    } label: {
                        LabeledContent("应用图标", value: AppIconManager.current.title)
                    }
                } header: {
                    Text("外观")
                } footer: {
                    Text("选择浅色、深色或跟随系统。")
                }

                Section("关于") {
                    LabeledContent("版本", value: Self.version)
                    NavigationLink("软件介绍") {
                        SettingsAboutView()
                    }
                }

                Section("数据") {
                    NavigationLink("数据管理") {
                        SettingsDataView()
                    }
                }
            }
            .navigationTitle("设置")
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}
