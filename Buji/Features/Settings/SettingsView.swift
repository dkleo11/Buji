import SwiftUI

/// 设置 tab：外观 / 关于 / 数据管理（根页保持短，具体操作收二级页）
struct SettingsView: View {
    @AppStorage("themeMode") private var themeMode: String = ThemeMode.system.rawValue
    /// 自动检查更新（默认开；关掉后启动时不检查）
    @AppStorage("autoUpdateCheck") private var autoUpdateCheck = true
    @State private var isManualChecking = false
    @State private var manualCheckMessage: String?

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

                Section {
                    Toggle("自动检查更新", isOn: $autoUpdateCheck)

                    Button {
                        runManualCheck()
                    } label: {
                        HStack {
                            Text("立即检查更新")
                                .foregroundStyle(.primary)
                            Spacer()
                            if isManualChecking {
                                ProgressView()
                            }
                        }
                    }
                } header: {
                    Text("更新")
                } footer: {
                    Text("开启后每次打开 App 会自动检查新版本，发现更新时提示一次（同一版本只提示一次）；只提示，不会自动下载或安装。")
                }

                Section("数据") {
                    NavigationLink("数据管理") {
                        SettingsDataView()
                    }
                }
            }
            .navigationTitle("设置")
            .alert("检查更新", isPresented: Binding(
                get: { manualCheckMessage != nil },
                set: { showing in if !showing { manualCheckMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(manualCheckMessage ?? "")
            }
        }
    }

    /// 手动检查：有新版本时根视图弹更新窗，这里只反馈「已最新 / 已提示过 / 失败」
    private func runManualCheck() {
        guard !isManualChecking else { return }
        isManualChecking = true
        Task { @MainActor in
            let result = await UpdateChecker.shared.checkNow()
            isManualChecking = false
            switch result {
            case .upToDate(let current):
                manualCheckMessage = "已是最新版本（\(current)）。"
            case .alreadyNotified(let version):
                manualCheckMessage = "新版本 \(version) 此前已提示过；在 AltStore 里刷新软件源即可更新。"
            case .prompted:
                break   // 更新弹窗由根视图弹出
            case .failed:
                manualCheckMessage = "暂时无法检查更新，请确认网络后重试。"
            }
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}
