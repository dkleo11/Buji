import SwiftUI

/// 检查更新：从自托管 AltStore 软件源读取最新版本。
/// 设置 › 更新 的「自动检查更新」开启后，App 启动 / 回到前台时静默检查；
/// 发现比本机新的版本时弹一次窗，同一个版本只提示一次。
/// 只提示，不下载、不安装 —— 更新仍走 AltStore / 侧载工具。
///
/// 整个类是 @MainActor：`prompt` 是 @Published，从 URLSession 的恢复点写回后台线程
/// 会触发 SwiftUI 的「Publishing changes from background threads」并可能丢更新提示。
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    /// GitHub 发布页：弹窗「前往下载」跳这里
    static let downloadPageURL = URL(string: "https://github.com/dkleo11/Buji/releases/latest")!

    /// AltStore 源（GitHub Pages 托管的 docs/source.json）
    private static let defaultSourceURL = URL(string: "https://dkleo11.github.io/Buji/source.json")!
    private static let appBundleID = "com.leo.buji"

    struct NewVersion: Identifiable, Equatable {
        let id = UUID()
        let version: String
        let build: String
        let notes: String
    }

    enum ManualResult: Equatable {
        case upToDate(String)          // 已是最新（本机版本号）
        case prompted(String)          // 发现新版本，弹窗已交给根视图
        case alreadyNotified(String)   // 该版本此前已提示过
        case failed
    }

    /// 有新版本待提示时由根视图弹窗消费
    @Published var prompt: NewVersion?

    private let defaults = UserDefaults.standard
    /// 正在进行的检查（自动 / 手动共用）。手动点「立即检查」撞上启动时的自动检查时，
    /// 旧实现直接返回 .failed，设置页会误报「请确认网络后重试」；现在改为等这一次的结果。
    private var inFlightCheck: Task<ManualResult, Never>?
    /// 自动检查节流：两小时内不重复请求网络；手动检查不受限
    private let autoCheckInterval: TimeInterval = 2 * 3600

    private enum Keys {
        static let lastCheckAt = "updateLastCheckAt"
        static let promptedVersion = "updatePromptedVersion"
    }

    /// 自动检查（启动 / 回前台时调用）：按节流跳过；已有检查在跑就不再发一次
    func checkIfDue() async {
        if inFlightCheck != nil { return }
        if let last = defaults.object(forKey: Keys.lastCheckAt) as? Date,
           Date().timeIntervalSince(last) < autoCheckInterval {
            return
        }
        _ = await startCheck()
    }

    /// 手动检查（设置页「立即检查」）
    func checkNow() async -> ManualResult {
        await startCheck()
    }

    // MARK: - 检查

    /// 单次检查的唯一入口：已有在跑的检查就复用它，不并发、也不误报失败
    private func startCheck() async -> ManualResult {
        if let running = inFlightCheck {
            return await running.value
        }
        let task = Task { @MainActor in
            await self.runCheck()
        }
        inFlightCheck = task
        return await task.value
    }

    private func runCheck() async -> ManualResult {
        // 任务结束时清空引用（defer 在任务内部执行，先于各个 await 方恢复）
        defer { inFlightCheck = nil }
        defaults.set(Date(), forKey: Keys.lastCheckAt)

        var request = URLRequest(url: sourceURL)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let remote = try latestVersion(in: data) else {
                return .failed
            }
            guard isRemoteNewer(remote) else { return .upToDate(currentVersionText) }
            let key = "\(remote.version)/\(remote.buildVersion)"
            if defaults.string(forKey: Keys.promptedVersion) == key {
                return .alreadyNotified(remote.version)
            }
            // 不在这里记 promptedVersion：此刻弹窗只是「交给根视图排队」。前面还有数据库告警 /
            // 模型询问 / 说明页时，用户可能在弹窗出现前就杀掉 App；先落记录会让这个版本
            // 永远不再提示（文案承诺的是「发现更新时提示一次」，不是「检测到一次」）。
            // 改为用户真正关掉弹窗时由 markPromptDismissed() 落记录。
            prompt = NewVersion(
                version: remote.version,
                build: remote.buildVersion,
                notes: (remote.localizedDescription ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return .prompted(remote.version)
        } catch {
            return .failed
        }
    }

    /// 根视图的更新弹窗被用户关闭后调用：这时才把「该版本已提示过」落盘。
    /// 弹窗因排队 / 被杀没真正出现时不会走到这里，下次启动还能再提示同一版本。
    func markPromptDismissed() {
        guard let item = prompt else { return }
        defaults.set("\(item.version)/\(item.build)", forKey: Keys.promptedVersion)
        prompt = nil
    }

    private func latestVersion(in data: Data) throws -> RemoteVersion? {
        let source = try JSONDecoder().decode(AltStoreSource.self, from: data)
        // AltStore 按 versions 数组顺序判定最新版：发布流程总把新版本放在最前面
        guard let app = source.apps.first(where: { $0.bundleIdentifier == Self.appBundleID }),
              let latest = app.versions.first else { return nil }
        return latest
    }

    // MARK: - 本机版本

    private var localShortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    private var localBuildNumber: Int? {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
    }

    private var currentVersionText: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(localShortVersion) (\(build))"
    }

    private func isRemoteNewer(_ remote: RemoteVersion) -> Bool {
        if let remoteBuild = Int(remote.buildVersion), let localBuild = localBuildNumber {
            return remoteBuild > localBuild
        }
        return isVersion(remote.version, newerThan: localShortVersion)
    }

    private func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l > r }
        }
        return false
    }

    private var sourceURL: URL {
        #if DEBUG
        // 联调可用本地 mock 源：simctl launch 时设置 UPDATE_CHECK_SOURCE_URL
        if let raw = ProcessInfo.processInfo.environment["UPDATE_CHECK_SOURCE_URL"],
           let url = URL(string: raw) {
            return url
        }
        #endif
        return Self.defaultSourceURL
    }
}

// MARK: - 界面接线

/// 更新检查的界面接线：App 启动 / 回到前台时自动检查。
/// 发现新版本后的弹窗由 `RootTabView` 统一排队（数据库告警 > 模型询问 > 更新提示），
/// 这里不再自己挂 alert：三处弹窗各自 `isPresented` 会在首启同帧争抢，后一个被系统丢掉。
struct UpdateCheckLifecycle: ViewModifier {
    @AppStorage("autoUpdateCheck") private var autoUpdateCheck = true
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var checker = UpdateChecker.shared

    func body(content: Content) -> some View {
        content
            .task {
                guard autoUpdateCheck else { return }
                await checker.checkIfDue()
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, autoUpdateCheck else { return }
                Task { await checker.checkIfDue() }
            }
    }
}

// MARK: - AltStore source.json（只取用得到的字段）

private struct AltStoreSource: Decodable {
    let apps: [App]

    struct App: Decodable {
        let bundleIdentifier: String
        let versions: [RemoteVersion]
    }
}

private struct RemoteVersion: Decodable {
    let version: String
    let buildVersion: String
    let localizedDescription: String?

    private enum CodingKeys: String, CodingKey {
        case version, buildVersion, localizedDescription
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(String.self, forKey: .version)) ?? ""
        if let text = try? container.decode(String.self, forKey: .buildVersion) {
            buildVersion = text
        } else if let number = try? container.decode(Int.self, forKey: .buildVersion) {
            buildVersion = String(number)
        } else {
            buildVersion = ""
        }
        localizedDescription = try? container.decode(String.self, forKey: .localizedDescription)
    }
}
