import SwiftUI
import UIKit

/// 可选的应用图标。新增备选图标时：
/// 1. 1024×1024 PNG 放到 `Buji/Resources/AlternateIcons/<名字>.png`（会拷到 bundle 根），另存一张小图到 Assets 的 imageset 做预览；
/// 2. 在 project.yml 的 info.properties `CFBundleIcons.CFBundleAlternateIcons` 里声明 `<名字>: {CFBundleIconFiles: [<名字>]}`；
/// 3. 在这里追加一个 AppIconOption，设置页即可选用。
struct AppIconOption: Identifiable, Equatable {
    /// `setAlternateIconName` 用的名字；空串 = 主图标
    let id: String
    /// 显示名
    let title: String
    /// 设置页预览图（Assets 里的 imageset）
    let preview: String

    /// 主图标：白底锈红线条
    static let primary = AppIconOption(id: "", title: "白底扣子朋友", preview: "IconPreviewRust")
    /// 备选图标：摩卡底白线条。名字必须与 project.yml 的 CFBundleAlternateIcons key 及 PNG 文件名一致
    static let mocha = AppIconOption(id: "IconMocha", title: "扣子在咖啡液中浸泡", preview: "IconPreviewMocha")

    static let all: [AppIconOption] = [.primary, .mocha]

    var iconName: String? { id.isEmpty ? nil : id }

    /// 系统当前图标名归一化：清单外的名字按主图标处理
    static func normalize(_ raw: String?) -> String {
        let current = raw ?? ""
        return all.contains { $0.id == current } ? current : ""
    }
}

@MainActor
enum AppIconManager {
    /// 不支持切换的设备上为 false
    static var supportsChanging: Bool { UIApplication.shared.supportsAlternateIcons }

    /// 系统当前图标（真值，界面一律以此为准）
    static var current: AppIconOption {
        AppIconOption.all.first { $0.id == AppIconOption.normalize(UIApplication.shared.alternateIconName) } ?? .primary
    }
}

/// 设置 → 外观 → 应用图标
struct AppIconSettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    /// 当前选中的图标（缓存给对勾用），进入页面 / 回到前台时按系统真值校准
    @State private var current: AppIconOption = AppIconManager.current
    /// 正在更换到的目标（驱动转圈与 footer 文案；对勾只跟真值走）
    @State private var switchingTo: String?
    @State private var errorText: String?
    /// 进行中的切换任务（换目标时先取消旧任务）
    @State private var iconTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                HStack(spacing: 28) {
                    ForEach(AppIconOption.all) { option in
                        iconTile(option)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            } footer: {
                Text(!AppIconManager.supportsChanging
                     ? "当前设备不支持更换应用图标。"
                     : (switchingTo == nil ? "点选即切换，完成后自动生效。" : "正在更换应用图标，完成后自动生效。"))
            }
        }
        .navigationTitle("应用图标")
        .onAppear { syncFromSystem() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { syncFromSystem() }
        }
        .alert("无法更换图标", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    /// 以系统实际状态为准校准缓存
    private func syncFromSystem() {
        current = AppIconManager.current
    }

    private func iconTile(_ option: AppIconOption) -> some View {
        let selected = option == current
        return Button {
            guard AppIconManager.supportsChanging, !selected, switchingTo == nil else { return }
            apply(option)
        } label: {
            VStack(spacing: 8) {
                Image(option.preview)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: selected ? 3 : 0)
                    )
                    .padding(3)
                Text(option.title)
                    .font(.subheadline)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                ZStack {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .opacity(selected ? 1 : 0)
                    if switchingTo == option.id {
                        ProgressView()
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!AppIconManager.supportsChanging || selected || switchingTo != nil)
        .accessibilityLabel("图标 \(option.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func apply(_ option: AppIconOption) {
        iconTask?.cancel()
        iconTask = Task { @MainActor in
            await switchIcon(to: option)
        }
    }

    /// 成败一律以 UIApplication.shared.alternateIconName 为准，不用完成回调：
    /// 回调可能带弹窗链路的假错误（报「已取消」但图标其实已经换了），也可能根本不回来；
    /// 系统的「已更换图标」确认框还没关时再请求会被拒（EAGAIN），所以带退避重试。
    private func switchIcon(to option: AppIconOption) async {
        switchingTo = option.id
        // 退避间隔：立即一次，随后 15s / 40s（约 1 分钟内出结果）
        let waits: [UInt64] = [0, 15, 40]
        for (index, seconds) in waits.enumerated() {
            if seconds > 0 {
                try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            }
            if Task.isCancelled { return }
            UIApplication.shared.setAlternateIconName(option.iconName) { _ in }
            // 请求往返极快，稍等片刻再查真值
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            if AppIconOption.normalize(UIApplication.shared.alternateIconName) == option.id {
                switchingTo = nil
                syncFromSystem()
                return
            }
            if index == waits.count - 1 {
                // 全部退避点用尽仍未换上：恢复原选中态并提示
                switchingTo = nil
                syncFromSystem()
                if current.id != option.id {
                    errorText = "图标未能更换，请稍后重试。"
                }
            }
        }
    }
}
