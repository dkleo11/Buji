import SwiftUI

/// 设置 tab：外观 / 关于 / 数据管理（根页保持短，具体操作收二级页）
struct SettingsView: View {
    /// 内存库提示条点进来时直接展开「数据管理」；正常从导航链接进
    @Binding var openDataManagement: Bool
    @AppStorage("themeMode") private var themeMode: String = ThemeMode.system.rawValue
    /// 自动检查更新（默认开；关掉后启动时不检查）
    @AppStorage("autoUpdateCheck") private var autoUpdateCheck = true
    @State private var isManualChecking = false
    @State private var manualCheckMessage: String?
    /// 图标切换可能带退避、在离开图标页之后才落定；用共享的可观察缓存，锁定这一行的值跟系统一致
    @ObservedObject private var iconStore = AppIconStore.shared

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
                        LabeledContent("应用图标", value: iconStore.current.title)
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
                    // 与 UpdateChecker.checkIfDue 的 2 小时节流一致：启动 / 回前台都会尝试，
                    // 但 2 小时内只真正请求一次；失败也写 lastCheckAt，同样占掉这个窗口。
                    Text("开启后，打开 App 或回到前台时会检查更新，发现新版本只提示一次（同一版本不再重复）。为避免频繁请求，两次检查至少间隔 2 小时，检查失败也算一次；需要时可用下方「立即检查更新」。只提示，不会自动下载或安装。")
                }

                Section("数据") {
                    NavigationLink("数据管理") {
                        SettingsDataView()
                    }
                }
            }
            .navigationTitle("设置")
            .navigationDestination(isPresented: $openDataManagement) {
                SettingsDataView()
            }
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
            let message: String?
            switch result {
            case .upToDate(let current):
                message = "已是最新版本（\(current)）。"
            case .alreadyNotified(let version):
                message = "新版本 \(version) 此前已提示过；在 AltStore 里刷新软件源即可更新。"
            case .prompted:
                message = nil   // 更新弹窗由根视图弹出
            case .failed:
                message = "暂时无法检查更新，请确认网络后重试。"
            }
            guard let message else { return }
            await presentManualResult(message)
        }
    }

    /// 结果弹窗不能和根视图的更新弹窗同帧争抢：系统同一时刻只接受一个 alert，
    /// 后一个会被直接丢掉（还会把 `isPresented` 卡在 true，这一条再也不弹）。
    /// 先等 0.4s 让排队中的更新弹窗出场，`prompt` 非 nil 期间一直让位（最多 4s）；
    /// 根弹窗还没被用户关掉时这条结果提示已被更新提示覆盖，直接放弃，不再抢。
    @MainActor
    private func presentManualResult(_ message: String) async {
        try? await Task.sleep(nanoseconds: 400_000_000)
        var waited: UInt64 = 0
        while UpdateChecker.shared.prompt != nil, waited < 4_000_000_000 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 200_000_000
        }
        guard UpdateChecker.shared.prompt == nil else { return }
        manualCheckMessage = message
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}
