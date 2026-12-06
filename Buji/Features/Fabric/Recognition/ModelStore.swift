import Foundation
import SwiftUI

/// 识别模型按需下载：三个 Core ML 模型（约 210 MB）不进 IPA，
/// 首次需要自动识别时从 GitHub 下载一次，之后完全离线使用。
/// 安装位置：Application Support/BujiModels/（三个 .mlmodelc 目录）。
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

    @Published private(set) var phase: Phase = .missing

    /// 需要的模型名（安装目录里是 <名字>.mlmodelc）
    static let requiredModels = ["FabricPatternNet", "MobileClipS0Image", "MobileClipS1Image"]

    /// 模型包固定地址：独立模型仓库 buji-coreml-model 的 Release（模型版本与 App 版本解耦，改了才换）
    static let bundleZipURL = URL(string: "https://github.com/dkleo11/buji-coreml-model/releases/download/models-1.0.0/Buji-RecognitionModels-1.0.0.zip")!

    /// 下载前提示用户的大小（约数）
    static let estimatedSizeMB = 210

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
    }

    // MARK: - 状态查询（识别器在任意线程用，nonisolated）

    /// 三个模型是否都已安装
    nonisolated static var allModelsInstalled: Bool {
        let fm = FileManager.default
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

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        refresh()
    }

    /// 删除已安装的模型（设置页提供；下一次识别前会重新询问下载）
    func removeInstalledModels() {
        try? FileManager.default.removeItem(at: Self.installRoot)
        PatternNet.invalidateCache()
        PatternRecognizer.invalidateCache()
        refresh()
    }

    // MARK: - 下载回调（delegate 在任意线程，回主线程改状态）

    fileprivate func downloadProgress(_ value: Double) {
        if case .downloading = phase {
            phase = .downloading(value)
        }
    }

    fileprivate func downloadFinished(tmpZip: URL) {
        do {
            phase = .installing
            try Self.install(from: tmpZip)
            try? FileManager.default.removeItem(at: tmpZip)
            // 模型位置变了：让识别器丢掉旧缓存，下次加载走新目录
            PatternNet.invalidateCache()
            PatternRecognizer.invalidateCache()
            phase = .installed
        } catch {
            try? FileManager.default.removeItem(at: tmpZip)
            phase = .failed("下载完成但解压安装失败：\(error.localizedDescription)")
        }
    }

    fileprivate func downloadFailed(message: String) {
        if case .failed = phase { return }  // 已失败，不覆盖
        phase = .failed(message)
    }

    /// 解压 zip 并原子安装到 Application Support/BujiModels
    nonisolated static func install(from zipURL: URL) throws {
        let fm = FileManager.default
        let data = try Data(contentsOf: zipURL)
        let tmp = fm.temporaryDirectory.appendingPathComponent("BujiModels-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        do {
            try ZipExtractor.extract(data, to: tmp)
            try fm.createDirectory(at: installRoot.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: installRoot.path) {
                try fm.removeItem(at: installRoot)
            }
            try fm.moveItem(at: tmp, to: installRoot)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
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
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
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
