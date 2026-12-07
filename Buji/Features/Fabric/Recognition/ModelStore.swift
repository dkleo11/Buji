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
            }
        }
    }

    @Published private(set) var phase: Phase = .missing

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

    nonisolated private static var installRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("BujiModels", isDirectory: true)
    }

    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?

    /// 是否已经弹过一次「首次下载询问」（以后不再自动弹）
    var promptAsked: Bool {
        get { UserDefaults.standard.bool(forKey: Self.promptAskedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.promptAskedKey) }
    }

    init() {
        refresh()
        Self.cleanupStaleTemps()
        #if DEBUG
        // 模拟器端到端测试用：把本地 zip / 文件夹路径塞进环境变量，
        // 启动即走与「手动导入」完全相同的代码路径（不经过文件选择器）
        if let raw = ProcessInfo.processInfo.environment["MODEL_IMPORT_PATH"], !raw.isEmpty {
            let url = URL(fileURLWithPath: raw)
            if FileManager.default.fileExists(atPath: url.path) {
                importPackage(from: url)
            }
        }
        #endif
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

    // MARK: - 状态查询（识别器在任意线程用，nonisolated）

    /// 三个模型是否都已安装
    nonisolated static var allModelsInstalled: Bool {
        for name in requiredModels where !isDirectory(installRoot.appendingPathComponent("\(name).mlmodelc")) {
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
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        let s = URLSession(configuration: config, delegate: DownloadDelegate(store: self), delegateQueue: nil)
        session = s
        phase = .downloading(0)
        let task = s.downloadTask(with: Self.downloadURL)
        downloadTask = task
        task.resume()
    }

    /// 手动导入用户自己下载的模型包（zip 或已解压的文件夹）。
    /// 与自动下载共用解压 / 校验 / 原子安装逻辑；失败只进 `.failed`，不会破坏已安装的模型。
    func importPackage(from url: URL) {
        switch phase {
        case .downloading, .installing:
            return
        default:
            break
        }
        phase = .installing
        // ModelStore 是单例，强引用捕获没有泄漏问题
        let store = self
        Task.detached(priority: .userInitiated) {
            do {
                try ModelStore.installImported(from: url)
                await MainActor.run {
                    // 模型位置变了：让识别器丢掉旧缓存，下次加载走新目录
                    PatternNet.invalidateCache()
                    PatternRecognizer.invalidateCache()
                    store.phase = .installed
                }
            } catch {
                await MainActor.run {
                    store.phase = .failed("导入失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
        cleanupSession()
        // 直接按磁盘实际状态回退（不能调 refresh：下载中状态会被它跳过）
        phase = Self.allModelsInstalled ? .installed : .missing
    }

    /// 删除已安装的模型（设置页提供）。删除是用户的明确选择，不再自动弹首次询问；
    /// 需要时仍可在「设置 › 数据管理」或新增布料页的提示卡里重新下载或手动导入。
    func removeInstalledModels() {
        try? FileManager.default.removeItem(at: Self.installRoot)
        PatternNet.invalidateCache()
        PatternRecognizer.invalidateCache()
        refresh()
    }

    /// 结束下载会话：URLSession 必须显式 invalidate 才会释放 delegate 与连接
    private func cleanupSession() {
        session?.finishTasksAndInvalidate()
        session = nil
        downloadTask = nil
    }

    // MARK: - 下载回调（delegate 在任意线程，回主线程改状态）

    fileprivate func downloadProgress(_ value: Double) {
        if case .downloading = phase {
            phase = .downloading(value)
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
                    store.phase = .installed
                    store.cleanupSession()
                }
            } catch {
                try? FileManager.default.removeItem(at: zipURL)
                let message = "模型安装失败：\(error.localizedDescription)"
                await MainActor.run {
                    store.downloadFailed(message: message)
                    store.cleanupSession()
                }
            }
        }
    }

    fileprivate func downloadFailed(message: String) {
        switch phase {
        case .downloading, .installing:
            phase = .failed(message)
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
            // 用户可能在「文件」App 里先解压了 zip，选中了文件夹：复制一份再装
            let staging = fm.temporaryDirectory.appendingPathComponent("BujiModels-import-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let copy = staging.appendingPathComponent("Package", isDirectory: true)
            do {
                try fm.copyItem(at: url, to: copy)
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
        let staging = fm.temporaryDirectory.appendingPathComponent("BujiModels-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try ZipExtractor.extract(data, to: staging)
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

        // 兼容多种打包结构：模型可能在临时目录根、BujiModels/ 下，或外面多套了一层文件夹
        guard let modelRoot = findModelRoot(in: stagedRoot) else {
            throw InstallError.incompletePackage(requiredModels)
        }
        // 先真实加载一遍再替换旧模型：解压成功不代表能用，
        // 缺权重 / 结构坏 / 不是布迹的包都在这里拦下，而不是等用户用识别时才发现
        try verifyModelRoot(modelRoot)
        try moveIntoPlace(modelRoot)
    }

    /// 在暂存目录里找「三个 .mlmodelc 都在」的那一层（最多向下 4 层，跳过 .mlmodelc 内部）
    nonisolated private static func findModelRoot(in root: URL) -> URL? {
        let fm = FileManager.default
        var visited = 0

        func matches(_ dir: URL) -> Bool {
            requiredModels.allSatisfy { isDirectory(dir.appendingPathComponent("\($0).mlmodelc")) }
        }
        func search(_ dir: URL, _ depth: Int) -> URL? {
            visited += 1
            guard visited <= 200, depth <= 4 else { return nil }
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
        return search(root, 0)
    }

    /// 真实加载校验：三个模型都能被 CoreML 打开才算可用。
    /// 只用 .cpuOnly——校验的是文件本身，不依赖设备有没有 Neural Engine（模拟器也能跑）。
    nonisolated static func verifyModelRoot(_ root: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly
        for name in requiredModels {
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

// MARK: - 下载代理

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let store: ModelStore

    init(store: ModelStore) {
        self.store = store
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        // expected 可能因 gzip 传输 / 服务器不报 Content-Length 而不准，夹到 0...1
        let progress = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        Task { @MainActor in self.store.downloadProgress(progress) }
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
