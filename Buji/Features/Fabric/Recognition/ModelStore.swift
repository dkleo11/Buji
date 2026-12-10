import Foundation
import SwiftUI
import CoreML

/// 识别模型按需下载：三个 Core ML 模型（约 228 MB）不进 IPA，
/// 首次需要自动识别时从 GitHub 下载一次，之后完全离线使用。
/// 安装位置：Application Support/BujiModels/（三个 .mlmodelc 目录）。
///
/// 下载不到时用户也可以自己从 GitHub Release 下载 zip，在 App 里手动导入：
/// 走同一条 `installImported(from:)` → 解压 → 真实加载校验 → 原子安装路径。
@MainActor
final class ModelStore: ObservableObject {
    static let shared = ModelStore()

    enum Phase: Equatable {
        case installed
        case missing
        case downloading(Double)   // 0...1
        case installing
        case failed(String)
    }

    /// 安装阶段的失败原因（给用户看的文案）
    enum InstallError: LocalizedError {
        case incompletePackage([String])
        case unsafeArchive(String)
        case notPackage(String)
        case modelUnusable(String)
        /// 目录搜索到达上限提前停止，没有找完（≠ 包里确实没有模型）
        case searchLimitReached(directories: Int, depth: Int)

        var errorDescription: String? {
            switch self {
            case .incompletePackage(let names):
                return "模型包不完整（缺少 \(names.joined(separator: "、"))），请下载完整的 Buji-RecognitionModels-1.0.0.zip 后重试"
            case .unsafeArchive(let name):
                return "模型包内容不安全（\(name)），已停止安装"
            case .notPackage(let detail):
                return "这个文件不是布迹的识别模型包（\(detail)）。请下载 Buji-RecognitionModels-1.0.0.zip 原样导入，或选择解压后包含三个 .mlmodelc 的文件夹"
            case .modelUnusable(let name):
                return "模型包里的 \(name) 无法正常加载，可能下载不完整或文件已损坏。请重新下载模型包后再导入"
            case .searchLimitReached(let directories, let depth):
                return "在所选位置搜索了 \(directories) 个目录 / \(depth) 层后提前停止，仍未找到完整的识别模型。这里可能不是模型包，请直接选中包含三个 .mlmodelc 的文件夹或模型包 zip，而不是它们的上级目录"
            }
        }
    }

    @Published private(set) var phase: Phase = .missing

    /// 最近一次手动导入的失败原因。与 `phase` 分开：导入失败不会动磁盘上已有的模型，
    /// 所以模型已装好时 `phase` 仍是 `.installed`，这里单独保留错误给导入页展示。
    /// 否则一次选错文件的导入会把「已安装且可用」误报成「下载失败」，把用户引向重新下载。
    @Published private(set) var lastImportFailure: String?

    /// 需要的模型名（安装目录里是 <名字>.mlmodelc）。
    /// nonisolated：识别器在后台线程也要读它，常量本身没有可变状态
    nonisolated static let requiredModels = ["FabricPatternNet", "MobileClipS0Image", "MobileClipS1Image"]

    /// 模型包固定地址：独立模型仓库 buji-coreml-model 的 Release（模型版本与 App 版本解耦，改了才换）
    static let bundleZipURL = URL(string: "https://github.com/dkleo11/buji-coreml-model/releases/download/models-1.0.0/Buji-RecognitionModels-1.0.0.zip")!

    /// 手动下载页（GitHub Release）：下载不到时给用户自己下的入口，与 bundleZipURL 同一份资产
    static let manualDownloadPageURL = URL(string: "https://github.com/dkleo11/buji-coreml-model/releases/tag/models-1.0.0")!

    /// 手动下载的文件名（与 Release 资产一致；用户不用解压，App 自己解）
    static var manualDownloadFileName: String { bundleZipURL.lastPathComponent }

    /// 下载前提示用户的大小（约数；实际资产 238,721,937 字节）
    static let estimatedSizeMB = 228

    /// 「打开 App 后询问一次下载」的标记
    static let promptAskedKey = "modelDownloadPrompted"

    /// 「上次下载 / 安装已经开始、但还没走到成功或失败的终点」的持久标记。
    /// 下载用普通（非后台）URLSession：App 被系统杀掉后，进程内的 `phase` 随进程消失，
    /// 磁盘上又只有「没装好」这一个事实——没有这个标记，重启后无法区分
    /// 「从未下载过」和「下载到一半被中断」，用户只会看到「未安装」并被迫重下 228 MB。
    nonisolated static let operationInProgressKey = "modelOperationInProgress"

    /// 上一次操作被中断时给用户看的文案（用现有 `.failed` 承载，不新增 Phase 状态，
    /// 避免改动设置页 / 表单 / 导入页里的全部 switch）
    nonisolated static let interruptedOperationMessage =
        "上次下载或安装模型时 App 被中断，模型还没有装好。可以点「重试」重新下载，或手动导入模型包。"

    nonisolated private static var installRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("BujiModels", isDirectory: true)
    }

    /// 连接静默断掉（切 Wi-Fi / 服务器不回数据）时，URLSession 任务会一直停在 `.running`
    /// 而不报错；超过这个时间没有任何字节进展就按「卡住」收敛，给用户可重试的失败态。
    nonisolated static let downloadStallInterval: TimeInterval = 60
    /// 刚 resume 的宽限期：连接建立 / 服务器首包可能就要十几秒，这段时间内不判死
    nonisolated static let downloadResumeGraceInterval: TimeInterval = 15
    /// stall 失败的文案（与「上次被中断」区分：这次是已经明确告诉用户的失败，不是未知中断）
    nonisolated static let stalledDownloadMessage = "下载似乎卡住了，可以点重试"

    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?

    /// 手动导入的后台任务句柄。`Task.detached` 不会继承调用方的取消，
    /// 必须自己持有句柄才能让「取消导入」真正传到复制 / 解压 / 校验的检查点。
    private var importTask: Task<Void, Never>?
    /// 导入轮次：取消 / 重新导入后，旧任务的迟到回调据此作废
    private var importGeneration = 0

    /// 下载进度时间戳（stall 检测）：最后一次收到字节的时间与本轮下载开始时间
    private var lastDownloadProgressAt: Date?
    private var downloadStartedAt: Date?
    /// 下载期间的定时 stall 检查（前台每 5s 醒一次；下载结束 / 失败 / 取消时停掉）
    private var stallMonitor: Task<Void, Never>?

    /// 是否已经弹过一次「首次下载询问」（以后不再自动弹）
    var promptAsked: Bool {
        get { UserDefaults.standard.bool(forKey: Self.promptAskedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.promptAskedKey) }
    }

    init() {
        // 先处理「上一次安装被被杀」留下的磁盘残局，再判断状态：
        // 备份里可能躺着唯一一份完整模型，直接进 cleanup 不会删它，但也没人把它放回去
        Self.restoreInterruptedInstallIfNeeded()
        Self.cleanupStaleTemps()
        Self.cleanupStaleBackups()
        let installed = Self.allModelsInstalled
        phase = Self.startupPhase(installed: installed, interrupted: Self.operationInProgress)
        if installed {
            // 模型其实已经完整落盘（安装成功后、清标记前被杀的窗口）：别误报中断
            Self.setOperationInProgress(false)
        }
        #if DEBUG
        // 端到端测试用：把本地 zip / 文件夹路径塞进环境变量，
        // 启动即走与「手动导入」完全相同的代码路径（不经过文件选择器）
        if let raw = ProcessInfo.processInfo.environment["MODEL_IMPORT_PATH"], !raw.isEmpty {
            let url = URL(fileURLWithPath: raw)
            if FileManager.default.fileExists(atPath: url.path) {
                importPackage(from: url)
            }
        }
        #endif
    }

    /// 冷启动状态：磁盘完整优先于「中断」标记（安装已完成、只是没来得及清标记），
    /// 其次看上次下载 / 安装是否没走完——这是「从未下载」与「下载中断」的唯一区分点。
    nonisolated static func startupPhase(installed: Bool, interrupted: Bool) -> Phase {
        if installed { return .installed }
        return interrupted ? .failed(interruptedOperationMessage) : .missing
    }

    /// 上次操作是否没有走到成功 / 失败的终点（App 被杀、或在后台被系统回收）。
    nonisolated static var operationInProgress: Bool {
        UserDefaults.standard.bool(forKey: operationInProgressKey)
    }

    nonisolated static func setOperationInProgress(_ inProgress: Bool) {
        UserDefaults.standard.set(inProgress, forKey: operationInProgressKey)
    }

    /// 上次解压被中断（App 被杀）会在 tmp 里留下 200 MB 级残留目录 / zip，启动时清掉
    nonisolated private static func cleanupStaleTemps() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else { return }
        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix("BujiModels-") || name.hasPrefix("buji-models-") else { continue }
            try? fm.removeItem(at: item)
        }
    }

    /// 原子安装被打断（App 被杀）后的启动恢复。`moveIntoPlace` 的第一跳
    /// （旧目录 → `BujiModels.old-<UUID>`）和第二跳（新目录 → `BujiModels`）之间被杀时，
    /// `BujiModels` 不存在、三模型校验失败，但备份里有唯一一份完整模型。
    /// 不恢复的话用户只能重下 228 MB。这里把最新一份「完整的」备份挪回原位；
    /// 只在原位完全不存在时动手——原位存在（哪怕不全）就不碰，避免覆盖任何文件。
    nonisolated static func restoreInterruptedInstallIfNeeded() {
        restoreInterruptedInstallIfNeeded(at: installRoot)
    }

    /// 探针可直接调用：对任意 root 执行同一套恢复规则
    nonisolated static func restoreInterruptedInstallIfNeeded(at root: URL) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: root.path) else { return }
        let parent = root.deletingLastPathComponent()
        guard let items = try? fm.contentsOfDirectory(
            at: parent,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let backups = items
            .filter { $0.lastPathComponent.hasPrefix("BujiModels.old-") }
            .filter { containsAllModels($0) }
            .sorted { modificationDate($0) > modificationDate($1) }
        for backup in backups {
            do {
                try fm.moveItem(at: backup, to: root)
                excludeFromICloudBackup(root)
                return
            } catch {
                // 挪不回去就保留备份（它可能是唯一一份完整模型），继续试更旧的
                continue
            }
        }
    }

    nonisolated private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// 原子安装被打断（App 被杀）、或备份删除失败时，Application Support 里会留下
    /// `BujiModels.old-<UUID>` 备份（约 228 MB）。新模型已经完整就位时把它删掉，避免永久占盘；
    /// 新模型不齐时保留备份——它可能是磁盘上唯一一份完整模型。
    nonisolated private static func cleanupStaleBackups() {
        guard allModelsInstalled else { return }
        removeModelBackups()
    }

    /// 删掉同级目录下所有 `BujiModels.old-*`（调用方负责判断是否可以删）
    nonisolated private static func removeModelBackups() {
        let fm = FileManager.default
        let parent = installRoot.deletingLastPathComponent()
        guard let items = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("BujiModels.old-") {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: - 状态查询（识别器在任意线程用，nonisolated）

    /// 三个模型是否都已安装
    nonisolated static var allModelsInstalled: Bool {
        containsAllModels(installRoot)
    }

    /// 任意目录下三个模型目录是否齐全（启动恢复要校验备份目录）
    nonisolated private static func containsAllModels(_ root: URL) -> Bool {
        for name in requiredModels where !isDirectory(root.appendingPathComponent("\(name).mlmodelc")) {
            return false
        }
        return true
    }

    /// 已安装模型的 URL（找不到返回 nil，调用方自行降级）
    nonisolated static func installedModelURL(named modelName: String) -> URL? {
        let dir = installRoot.appendingPathComponent("\(modelName).mlmodelc")
        return isDirectory(dir) ? dir : nil
    }

    nonisolated private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// 解析后的下载地址（DEBUG 可用环境变量指向本地 mock）
    static var downloadURL: URL {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["RECOGNITION_MODEL_ZIP_URL"],
           let url = URL(string: raw) {
            return url
        }
        #endif
        return bundleZipURL
    }

    // MARK: - 动作

    /// 重新核对安装状态（下载中/安装中不动）
    func refresh() {
        switch phase {
        case .downloading, .installing:
            return
        default:
            break
        }
        phase = Self.allModelsInstalled ? .installed : .missing
    }

    /// 开始下载（missing / failed 状态都可点；下载中忽略）
    func downloadAndInstall() {
        switch phase {
        case .downloading, .installing:
            return
        default:
            break
        }
        // 这次失败是新的下载失败，不再保留上一次手动导入的错误
        lastImportFailure = nil
        // 先落盘「操作进行中」：下载途中被系统杀掉后，重启才能区分「从未下载」与「下载中断」
        Self.setOperationInProgress(true)
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        let s = URLSession(configuration: config, delegate: DownloadDelegate(store: self), delegateQueue: nil)
        session = s
        phase = .downloading(0)
        downloadStartedAt = Date()
        lastDownloadProgressAt = nil
        let task = s.downloadTask(with: Self.downloadURL)
        downloadTask = task
        task.resume()
        startStallMonitor()
    }

    /// 手动导入用户自己下载的模型包（zip 或已解压的文件夹）。
    /// 与自动下载共用解压 / 校验 / 原子安装逻辑；失败不会破坏磁盘上已安装的模型：
    /// 已装模型仍可用时 `phase` 保持 `.installed`，错误单独记在 `lastImportFailure`，
    /// 没有已装模型时才进 `.failed`。
    func importPackage(from url: URL) {
        switch phase {
        case .downloading, .installing:
            return
        default:
            break
        }
        phase = .installing
        // 新的导入开始：清掉上一次导入留下的错误提示
        lastImportFailure = nil
        // 与下载共用「操作进行中」标记：导入中途被杀，重启同样要说明「上次操作被中断」
        Self.setOperationInProgress(true)
        // 轮次：取消后用户可能马上开始新一轮导入，旧任务的迟到回调不能改写新导入的状态
        importGeneration += 1
        let generation = importGeneration
        // ModelStore 是单例，强引用捕获没有泄漏问题
        let store = self
        let task = Task.detached(priority: .userInitiated) {
            do {
                try ModelStore.installImported(from: url)
                await MainActor.run {
                    // 模型位置变了：让识别器丢掉旧缓存，下次加载走新目录
                    PatternNet.invalidateCache()
                    PatternRecognizer.invalidateCache()
                    guard store.importGeneration == generation else {
                        // 取消（或新一轮导入）已经接管状态：若这次安装其实在取消前完成了，
                        // 只把「未安装」的旧结论修正为磁盘事实，不碰新导入的状态
                        if case .missing = store.phase, ModelStore.allModelsInstalled {
                            store.phase = .installed
                        }
                        return
                    }
                    ModelStore.setOperationInProgress(false)
                    store.importTask = nil
                    store.lastImportFailure = nil
                    // 取消若晚于 moveIntoPlace 才到，安装已经真实完成：以磁盘事实为准
                    store.phase = .installed
                }
            } catch is CancellationError {
                await MainActor.run {
                    // 正常取消已由 cancelImport 同步处理完；这里只兜底「任务被取消但没有走 cancelImport」
                    guard store.importGeneration == generation else { return }
                    ModelStore.setOperationInProgress(false)
                    store.importTask = nil
                    if case .installing = store.phase {
                        store.phase = ModelStore.allModelsInstalled ? .installed : .missing
                    }
                }
            } catch {
                await MainActor.run {
                    guard store.importGeneration == generation else { return }
                    let message = "导入失败：\(error.localizedDescription)"
                    store.lastImportFailure = message
                    // 导入失败不会破坏磁盘上已安装的模型：状态按磁盘真实情况回退。
                    // 否则模型明明装好且可用，一次选错文件就会显示「下载失败」，把用户引向重新下载
                    ModelStore.setOperationInProgress(false)
                    store.importTask = nil
                    store.phase = ModelStore.allModelsInstalled ? .installed : .failed(message)
                }
            }
        }
        importTask = task
    }

    /// 当前是否有可取消的手动导入（下载完成后的自动安装也处于 `.installing`，但那个不能取消）
    var canCancelImport: Bool { importTask != nil }

    /// 取消正在进行的手动导入。复制 / 解压 / 校验都在后台任务里带取消检查点；
    /// 取消严格发生在 moveIntoPlace 之前——点取消后不会留下半套模型。
    /// 单次 `copyItem` 本身不可中断：取消保证的是「复制完这一份后不再往下安装」。
    func cancelImport() {
        // 没有导入任务（例如 App 内下载完成后的自动安装）不归这里管
        guard case .installing = phase, importTask != nil else { return }
        // 先作废旧轮次，再取消任务：旧任务的迟到回调不会再改状态
        importGeneration += 1
        importTask?.cancel()
        importTask = nil
        lastImportFailure = nil
        // 与取消下载不同：导入从未改动磁盘上的既有模型，直接按磁盘事实回退
        Self.setOperationInProgress(false)
        phase = Self.allModelsInstalled ? .installed : .missing
    }

    func cancelDownload() {
        downloadTask?.cancel()
        cleanupSession()
        Self.setOperationInProgress(false)
        // 直接按磁盘实际状态回退（不能调 refresh：下载中状态会被它跳过）
        phase = Self.allModelsInstalled ? .installed : .missing
    }

    /// App 回到前台时核对进行中的下载。普通（非后台）URLSession 在 App 被挂起、
    /// 后台时间用尽被系统断链后，delegate 的失败回调不保证还能送达；`phase` 会一直停在
    /// `.downloading`，界面永远转圈，用户既等不到结果也点不到「重试」。
    /// 先给可能还在队列里的 delegate 回调一个短窗口（恢复前台时回调和 scenePhase 谁先到没有保证），
    /// 再按任务真实状态收敛——只收掉「确实不会再前进」的任务。
    func reconcileDownloadAfterForeground() {
        guard case .downloading = phase else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard case .downloading = phase else { return }
            let health = Self.downloadHealth(
                state: downloadTask?.state,
                error: downloadTask?.error,
                lastProgressAt: lastDownloadProgressAt,
                startedAt: downloadStartedAt,
                now: Date()
            )
            switch health {
            case .progressing:
                return
            case .stalled:
                // .running 但长时间无字节进展：连接已经静默断开，回调和进度都不会再来
                failStalledDownload()
            case .dead:
                // 没有任务 / 已被取消 / 结束且带错误：回调和进度都不会再把 phase 推下去
                interruptDownload()
            }
        }
    }

    /// 进行中的下载任务是否还可能把 phase 推到下一步（纯判定，便于探针覆盖）：
    /// - `.running`：还在跑（App 挂起期间任务状态不变，回前台仍是 running）
    /// - `.completed` 且 `error == nil`：已经下完，`didFinishDownloadingTo` 回调还在队列里
    ///   （典型：App 在后台时下载完成），不能抢先判「中断」把下好的 zip 丢掉
    /// - 其余（没任务 / 已取消 / 结束且带错误）：不会再有回调推进 phase
    nonisolated static func downloadCanStillProgress(state: URLSessionTask.State?, error: Error?) -> Bool {
        guard let state else { return false }
        if state == .running { return true }
        return state == .completed && error == nil
    }

    /// 下载健康度：把「任务状态」与「最后一次字节进展时间」合在一起判定。
    enum DownloadHealth: Equatable {
        /// 还能往前推进：还在 running 且未超时无进展 / 已经下完只等回调 / 处于刚 resume 的宽限期
        case progressing
        /// 任务仍是 running，但超过 stallInterval 没有任何字节进展（连接静默断开）
        case stalled
        /// 任务已经结束（带错误）或根本不存在，回调不会再推进 phase
        case dead
    }

    /// 纯判定（时间全部由参数传入，便于探针用假时钟覆盖）：
    /// - `.completed && error == nil` 永远优先：zip 已下好，只等 `didFinishDownloadingTo` 回调，
    ///   无论多久没进度都不能判死，否则会丢掉下好的包
    /// - 只有 `.running` 才可能 stalled；`.suspended` 不会在本代码路径长期存在（创建后立即 resume）
    /// - 刚 resume 的 `graceInterval` 内不判死：连接握手 / 服务器首包可能慢
    /// - 没有任务 / 结束带错误 → dead
    nonisolated static func downloadHealth(
        state: URLSessionTask.State?,
        error: Error?,
        lastProgressAt: Date?,
        startedAt: Date?,
        now: Date,
        stallInterval: TimeInterval = downloadStallInterval,
        graceInterval: TimeInterval = downloadResumeGraceInterval
    ) -> DownloadHealth {
        guard let state else { return .dead }
        if state == .completed && error == nil { return .progressing }
        guard state == .running else { return .dead }
        // 没有任何时间信息：不能凭空判死，交给 URLSession 自己的超时
        guard let progressReference = lastProgressAt ?? startedAt else { return .progressing }
        // 刚 resume 的宽限期（用本轮开始时间衡量）
        if let startedAt, now.timeIntervalSince(startedAt) < graceInterval {
            return .progressing
        }
        // 上一轮残留的进度时间早于本轮开始：以本轮开始时间为准，避免旧时间戳误判
        let last = max(progressReference, startedAt ?? progressReference)
        return now.timeIntervalSince(last) > stallInterval ? .stalled : .progressing
    }

    /// 下载期间的定时检查：Wi-Fi 切换 / 服务器不响应时 delegate 不会报错，
    /// 只在回前台检查不够——用户停在前台也会一直看到进度条不动。
    private func startStallMonitor() {
        stallMonitor?.cancel()
        stallMonitor = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                guard case .downloading = phase else { return }
                let health = ModelStore.downloadHealth(
                    state: downloadTask?.state,
                    error: downloadTask?.error,
                    lastProgressAt: lastDownloadProgressAt,
                    startedAt: downloadStartedAt,
                    now: Date()
                )
                if health == .stalled {
                    failStalledDownload()
                    return
                }
            }
        }
    }

    /// 连接静默断开、长时间无字节进展：收敛成用户可重试的失败态。
    /// 这是已经明确展示给用户的失败（不是未知中断），所以清掉「操作进行中」标记。
    private func failStalledDownload() {
        downloadTask?.cancel()
        cleanupSession()
        lastImportFailure = nil
        Self.setOperationInProgress(false)
        phase = Self.allModelsInstalled ? .installed : .failed(Self.stalledDownloadMessage)
    }

    /// 把「看起来还在下载、实际不会再有回调」收敛成可重试的失败态。
    /// 不重置「操作进行中」标记：重启后仍要告诉用户「上次下载中断」，而不是「从未下载」。
    private func interruptDownload() {
        downloadTask?.cancel()
        cleanupSession()
        phase = Self.allModelsInstalled ? .installed : .failed(Self.interruptedOperationMessage)
    }

    /// 删除已安装的模型（设置页提供）。删除是用户的明确选择，不再自动弹首次询问；
    /// 需要时仍可在「设置 › 数据管理」或新增布料页的提示卡里重新下载或手动导入。
    func removeInstalledModels() {
        try? FileManager.default.removeItem(at: Self.installRoot)
        // 用户明确要求删除模型：一并清掉原子安装可能遗留的备份。
        // 否则下次启动的「安装中断回滚」会把刚删掉的模型从 BujiModels.old-* 里恢复回来。
        Self.removeModelBackups()
        PatternNet.invalidateCache()
        PatternRecognizer.invalidateCache()
        Self.setOperationInProgress(false)
        lastImportFailure = nil
        refresh()
    }

    /// 结束下载会话：URLSession 必须显式 invalidate 才会释放 delegate 与连接
    private func cleanupSession() {
        stallMonitor?.cancel()
        stallMonitor = nil
        downloadStartedAt = nil
        lastDownloadProgressAt = nil
        session?.finishTasksAndInvalidate()
        session = nil
        downloadTask = nil
    }

    // MARK: - 下载回调（delegate 在任意线程，回主线程改状态）

    /// delegate 每收到一段字节就更新「最后进度时间」（stall 检测的依据）。
    /// 进度值仅在服务器报了 Content-Length 时更新（expected 为 0 时算不出百分比，
    /// 但字节时间戳仍然要记——否则无 Content-Length 的下载会被误判 stall）。
    /// 调用频率由 DownloadDelegate 的 `DownloadProgressThrottle` 节流到约 4Hz：
    /// 228 MB 下载的每个 chunk 都 hop 主线程改 `@Published phase` 会让全 App 跟着重算。
    fileprivate func noteDownloadProgress(at date: Date, progress: Double?) {
        guard case .downloading = phase else { return }
        lastDownloadProgressAt = date
        if let progress {
            phase = .downloading(progress)
        }
    }

    fileprivate func downloadFinished(tmpZip: URL) {
        // 用户点了「取消」后迟到的完成回调：删掉临时文件，不再悄悄安装
        guard case .downloading = phase else {
            try? FileManager.default.removeItem(at: tmpZip)
            cleanupSession()
            return
        }
        phase = .installing
        let zipURL = tmpZip
        // ModelStore 是单例，强引用捕获没有泄漏问题；也避免 weak self 在并发闭包里
        // 被当成可变捕获（Swift 6 会直接报错）
        let store = self
        // 读 220 MB + 解压 + 写 210 MB 不是主线程该干的事：移到后台，
        // 界面（及其他 tab）在安装期间保持可响应
        Task.detached(priority: .utility) {
            do {
                try ModelStore.install(from: zipURL)
                try? FileManager.default.removeItem(at: zipURL)
                await MainActor.run {
                    // 模型位置变了：让识别器丢掉旧缓存，下次加载走新目录
                    PatternNet.invalidateCache()
                    PatternRecognizer.invalidateCache()
                    ModelStore.setOperationInProgress(false)
                    store.phase = .installed
                    store.cleanupSession()
                }
            } catch {
                try? FileManager.default.removeItem(at: zipURL)
                let message = "模型安装失败：\(error.localizedDescription)"
                await MainActor.run {
                    ModelStore.setOperationInProgress(false)
                    store.downloadFailed(message: message)
                    store.cleanupSession()
                }
            }
        }
    }

    fileprivate func downloadFailed(message: String) {
        switch phase {
        case .downloading, .installing:
            lastImportFailure = nil
            // 失败已明确报给用户（网络错误 / 安装错误），这次操作不算「中断」
            Self.setOperationInProgress(false)
            phase = .failed(message)
            // 失败后这个会话不会再有回调，显式 invalidate 断开会话 / delegate 的互相持有，
            // 否则失败一次就把整个 URLSession 留到下次下载或 App 退出
            cleanupSession()
        default:
            // 取消后迟到的「已取消」错误、已失败、已安装：都不该覆盖当前状态
            break
        }
    }

    // MARK: - 安装（下载与手动导入共用）

    /// 手动导入入口（后台线程调用）：zip 直接解压；文件夹先复制到临时目录再安装。
    /// 不能直接移动用户选中的文件——安装失败也不能动原件。
    nonisolated static func installImported(from url: URL) throws {
        let fm = FileManager.default
        // fileImporter 给的是安全作用域 URL：读取期间必须保持访问，
        // 否则「文件」App / iCloud Drive 里的文件会读不到
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw InstallError.notPackage("找不到文件")
        }

        if isDir.boolValue {
            // 用户可能在「文件」App 里先解压了 zip，选中了文件夹：复制一份再装。
            // 先在选中的目录里定位「三个模型都在」的那一层，只复制它——
            // 直接整目录复制会把用户误选的「下载」目录（几百 MB 甚至几 GB 的无关文件）
            // 整份搬进临时目录，白等几分钟、多占一倍磁盘，最后还未必找得到模型。
            let search = findModelRoot(in: url)
            guard let sourceRoot = search.url else {
                // 搜索被上限截断 ≠ 包里缺模型：分别给不同文案，别让用户以为包坏了
                throw search.truncated
                    ? InstallError.searchLimitReached(directories: maxSearchDirectories, depth: maxSearchDepth)
                    : InstallError.incompletePackage(requiredModels)
            }
            // 搜索完、开始复制前先看取消：用户点了取消就不搬这几百 MB
            try Task.checkCancellation()
            let staging = fm.temporaryDirectory.appendingPathComponent("BujiModels-import-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let copy = staging.appendingPathComponent("Package", isDirectory: true)
            do {
                // 单次 copyItem 不可中断：取消只能在复制完成后生效，
                // 但保证不再继续下一步、不进入 moveIntoPlace
                try fm.copyItem(at: sourceRoot, to: copy)
                try Task.checkCancellation()
            } catch {
                try? fm.removeItem(at: staging)
                throw error
            }
            try install(fromStagedRoot: staging)
        } else {
            try install(from: url)
        }
    }

    /// 解压 zip 并原子安装到 Application Support/BujiModels
    nonisolated static func install(from zipURL: URL) throws {
        let fm = FileManager.default
        // mappedIfSafe：不把 220 MB 全读进堆里，按页映射，解压时只拷贝单条目的块
        let data = try Data(contentsOf: zipURL, options: .mappedIfSafe)
        // 读取 220 MB 期间也可能已经点了取消：解压前先看一次
        try Task.checkCancellation()
        let staging = fm.temporaryDirectory.appendingPathComponent("BujiModels-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try ZipExtractor.extract(data, to: staging)
        } catch is CancellationError {
            // 取消不是「文件不是 zip」：原样往上抛，让导入任务走取消分支而不是失败文案
            try? fm.removeItem(at: staging)
            throw CancellationError()
        } catch {
            try? fm.removeItem(at: staging)
            throw InstallError.notPackage(zipErrorDetail(error))
        }
        try install(fromStagedRoot: staging)
    }

    /// 从已解压 / 已复制的临时目录安装。函数负责清理临时目录。
    nonisolated static func install(fromStagedRoot stagedRoot: URL) throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: stagedRoot) }

        // 复制 / 解压刚结束就可能已经点了取消：连目录搜索都不必做
        try Task.checkCancellation()

        // 兼容多种打包结构：模型可能在临时目录根、BujiModels/ 下，或外面多套了一层文件夹
        let search = findModelRoot(in: stagedRoot)
        guard let modelRoot = search.url else {
            throw search.truncated
                ? InstallError.searchLimitReached(directories: maxSearchDirectories, depth: maxSearchDepth)
                : InstallError.incompletePackage(requiredModels)
        }
        // 先真实加载一遍再替换旧模型：解压成功不代表能用，
        // 缺权重 / 结构坏 / 不是布迹的包都在这里拦下，而不是等用户用识别时才发现
        try verifyModelRoot(modelRoot)
        // 取消必须严格发生在 moveIntoPlace 之前：过了这一行，安装就会原子完成
        try Task.checkCancellation()
        try moveIntoPlace(modelRoot)
    }

    /// findModelRoot 的返回：区分「找完了确实没有模型」与「搜索被上限截断」。
    /// 用户在「下载」「文件」里选中一个装着很多无关目录的父目录时，
    /// 旧的 200 目录 / 4 层上限会让这种正常操作被误报成「模型包不完整」。
    struct ModelRootSearch {
        let url: URL?
        /// true = 目录数 / 深度到达上限提前收手，没找完就停了（不代表包里没有模型）
        let truncated: Bool
    }

    /// 目录搜索上限：要能覆盖「在同带上千个无关目录的父目录里找到模型」的正常场景，
    /// 又不至于把一次导入变成遍历整个 iCloud 容器的长 IO
    nonisolated private static let maxSearchDirectories = 2_000
    nonisolated private static let maxSearchDepth = 8

    /// 在暂存目录里找「三个 .mlmodelc 都在」的那一层（最多向下 8 层，跳过 .mlmodelc 内部）
    nonisolated private static func findModelRoot(in root: URL) -> ModelRootSearch {
        let fm = FileManager.default
        var visited = 0
        var truncated = false

        func matches(_ dir: URL) -> Bool {
            requiredModels.allSatisfy { isDirectory(dir.appendingPathComponent("\($0).mlmodelc")) }
        }
        func search(_ dir: URL, _ depth: Int) -> URL? {
            visited += 1
            guard visited <= maxSearchDirectories, depth <= maxSearchDepth else {
                // 到上限就记一笔：调用方据此区分「没找完」和「确实缺模型」
                truncated = true
                return nil
            }
            if matches(dir) { return dir }
            let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for child in children {
                // 不深入 .mlmodelc 自身：里面的 weights 目录会把搜索拖慢
                guard child.pathExtension != "mlmodelc" else { continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else { continue }
                if let found = search(child, depth + 1) { return found }
            }
            return nil
        }
        return ModelRootSearch(url: search(root, 0), truncated: truncated)
    }

    /// 真实加载校验：三个模型都能被 CoreML 打开才算可用。
    /// 只用 .cpuOnly——校验的是文件本身，不依赖设备有没有 Neural Engine。
    nonisolated static func verifyModelRoot(_ root: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly
        for name in requiredModels {
            // 三个模型逐个加载，每个可能读几百 MB：条目之间看一次取消，
            // 取消后不再加载剩下的模型（单个 MLModel 加载本身不可中断）
            try Task.checkCancellation()
            let url = root.appendingPathComponent("\(name).mlmodelc")
            // coremldata.bin 是编译后模型的数据入口，缺了它 MLModel 直接报错，先给更准确的文案
            guard FileManager.default.fileExists(atPath: url.appendingPathComponent("coremldata.bin").path) else {
                throw InstallError.modelUnusable(name)
            }
            var failure: Error?
            autoreleasepool {
                do {
                    _ = try MLModel(contentsOf: url, configuration: cfg)
                } catch {
                    failure = error
                }
            }
            if failure != nil { throw InstallError.modelUnusable(name) }
        }
    }

    /// 原子替换：旧目录先挪到旁边，新目录就位后再删备份。
    /// 原来「先删旧目录再 move」的做法一旦 move 失败，模型就彻底没了。
    nonisolated private static func moveIntoPlace(_ modelRoot: URL) throws {
        let fm = FileManager.default
        let parent = installRoot.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)

        var backup: URL?
        if fm.fileExists(atPath: installRoot.path) {
            let b = parent.appendingPathComponent("BujiModels.old-\(UUID().uuidString)", isDirectory: true)
            try fm.moveItem(at: installRoot, to: b)
            backup = b
        }
        do {
            try fm.moveItem(at: modelRoot, to: installRoot)
        } catch {
            if let backup {
                try? fm.moveItem(at: backup, to: installRoot)
            }
            throw error
        }
        if let backup {
            try? fm.removeItem(at: backup)
        }

        // 228 MB 模型是可重新下载的派生数据，不该占用用户的 iCloud 备份空间
        excludeFromICloudBackup(installRoot)
    }

    /// 把 ZipExtractor 的技术错误翻译成用户能理解的一句话
    nonisolated private static func zipErrorDetail(_ error: Error) -> String {
        guard let zip = error as? ZipExtractor.ZipError else {
            return error.localizedDescription
        }
        switch zip {
        case .notZip: return "不是有效的 zip 文件"
        case .badEntry: return "zip 内容已损坏"
        case .unsafeEntry: return "zip 内含不安全的路径"
        case .entryTooLarge(let name): return "\(name) 超过 400 MB"
        case .tooManyEntries: return "zip 内文件过多"
        case .tooLarge: return "解压后体积超出上限"
        }
    }

    /// 把目录标记为不参与 iCloud / iTunes 备份（失败不影响使用）
    nonisolated private static func excludeFromICloudBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

// MARK: - 进度发布节流

/// `didWriteData` 的进度发布节流器。
///
/// URLSession 的 delegate 回调（didWriteData / didFinishDownloadingTo / didCompleteWithError）
/// 都跑在同一条串行 delegate 队列（`delegateQueue: nil` 即串行 OperationQueue），
/// 所以这里的可变状态只在那个队列上读写，不需要加锁。
///
/// 首包、距上次发布 ≥ 0.25s、进度变化 ≥ 1%、或到达 100% 时返回 true；
/// 其余 chunk 直接丢弃，不再为每个 chunk 新建 MainActor Task。
/// 进度为 nil（服务器没报 Content-Length）时只按时间节流：
/// stall 检测依赖「最后一次收到字节的时间」也要周期更新。
struct DownloadProgressThrottle {
    static let minInterval: TimeInterval = 0.25
    static let minProgressDelta: Double = 0.01

    private var lastPublishedAt: Date?
    private var lastPublishedProgress: Double?

    mutating func shouldPublish(progress: Double?, at now: Date) -> Bool {
        let intervalDue = lastPublishedAt.map { now.timeIntervalSince($0) >= Self.minInterval } ?? true
        var progressDue = false
        if let progress {
            if progress >= 1 {
                // 最后一段一定发布：进度显示的最终值不因节流而停在 99%
                progressDue = true
            } else if let last = lastPublishedProgress {
                progressDue = abs(progress - last) >= Self.minProgressDelta
            } else {
                progressDue = true
            }
        }
        guard intervalDue || progressDue else { return false }
        lastPublishedAt = now
        if let progress { lastPublishedProgress = progress }
        return true
    }
}

// MARK: - 下载代理

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let store: ModelStore
    /// 每个下载会话新建一个 delegate，节流状态天然按会话重置
    private var throttle = DownloadProgressThrottle()

    init(store: ModelStore) {
        self.store = store
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        // expected 可能因 gzip 传输 / 服务器不报 Content-Length 而不准或为 0：
        // 进度只在能算出百分比时更新，但「收到了字节」的时间戳每次都要记（stall 检测依据）
        let progress: Double? = totalBytesExpectedToWrite > 0
            ? min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            : nil
        let now = Date()
        // 节流后才 hop 主线程：避免每几十 KB 一个 Task / 一次 @Published 更新
        guard throttle.shouldPublish(progress: progress, at: now) else { return }
        Task { @MainActor in self.store.noteDownloadProgress(at: now, progress: progress) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("buji-models-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor in self.store.downloadFinished(tmpZip: dest) }
        } catch {
            Task { @MainActor in self.store.downloadFailed(message: "临时文件处理失败") }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }  // 成功路径由 didFinishDownloadingTo 处理
        let code = (error as NSError).code
        let message: String
        if code == NSURLErrorCancelled {
            message = "已取消"
        } else {
            message = error.localizedDescription
        }
        Task { @MainActor in self.store.downloadFailed(message: message) }
    }
}
