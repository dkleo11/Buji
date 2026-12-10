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

/// 当前图标的可观察缓存：设置根页的「应用图标」行与图标页共用。
/// 系统真值只有 `UIApplication.alternateIconName`，而切换可能带 15s/40s 退避，
/// 常常在用户已经离开图标页之后才落定；只有这里发布变化，设置根页那一行才会跟着刷新
/// （否则系统桌面图标已经换了，设置里还写着旧名字，直到下次重进设置才更新）。
@MainActor
final class AppIconStore: ObservableObject {
    static let shared = AppIconStore()

    @Published private(set) var current: AppIconOption = AppIconManager.current

    /// 以系统实际状态为准校准
    func syncFromSystem() {
        let latest = AppIconManager.current
        if latest != current { current = latest }
    }
}

/// 设置 → 外观 → 应用图标
struct AppIconSettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    /// 大字号下图标名允许更多行，避免「扣子在咖啡液中浸泡」被 lineLimit(2) 截断
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 当前选中的图标（缓存给对勾用），进入页面 / 回到前台 / 切换成功时按系统真值校准
    @ObservedObject private var store = AppIconStore.shared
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
        .onAppear { store.syncFromSystem() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.syncFromSystem() }
        }
        .alert("无法更换图标", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private func iconTile(_ option: AppIconOption) -> some View {
        let selected = option == store.current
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
                    .padding(3)
                    // 选中描边画在 padding 的 3pt 空隙里而不是压在图边上：
                    // 主图标白底、摩卡图标深棕底，陶土红描边直接压图只有 1.6:1；
                    // 落在列表行背景上后浅色 3.6:1 / 深色 4.8:1，图形对象达到 3:1
                    .overlay(
                        RoundedRectangle(cornerRadius: 19, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: selected ? 3 : 0)
                    )
                Text(option.title)
                    .font(.subheadline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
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
        .accessibilityHint(
            switchingTo != nil
                ? "正在更换应用图标"
                : (selected ? "当前正在使用" : "双击切换到此应用图标")
        )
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
            if Task.isCancelled {
                // 取消也要把转圈状态收尾，否则所有图标格会永久 disabled
                if switchingTo == option.id { switchingTo = nil }
                return
            }
            UIApplication.shared.setAlternateIconName(option.iconName) { _ in }
            // 请求往返极快，稍等片刻再查真值
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled {
                if switchingTo == option.id { switchingTo = nil }
                return
            }
            if AppIconOption.normalize(UIApplication.shared.alternateIconName) == option.id {
                switchingTo = nil
                store.syncFromSystem()
                return
            }
            if index == waits.count - 1 {
                // 全部退避点用尽仍未换上：恢复原选中态并提示
                switchingTo = nil
                store.syncFromSystem()
                if store.current.id != option.id {
                    errorText = "图标未能更换，请稍后重试。"
                }
            }
        }
    }
}
