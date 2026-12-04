import SwiftUI

/// 空状态提示
struct EmptyStateView: View {
    let icon: String
    let title: String
    var message: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .padding(.horizontal, 24)
    }
}

/// 绿色成功提示条（从底部弹出，1.6 秒后自动消失）
struct ToastModifier: ViewModifier {
    @Binding var message: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.green))
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: message)
            .onChange(of: message) { _, newValue in
                guard newValue != nil else { return }
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    if message == newValue { message = nil }
                }
            }
    }
}

extension View {
    func successToast(_ message: Binding<String?>) -> some View {
        modifier(ToastModifier(message: message))
    }
}

/// 数字输入框（十进制键盘），直接绑定 Double；unit 显示在右侧（如 cm、¥）
struct DecimalField: View {
    let title: String
    @Binding var value: Double
    var unit: String? = nil

    @State private var text: String = ""
    /// 最近一次由本视图的输入写出去的值，用来区分「用户在敲字」和「外部改了 value」
    /// （比如计算器选辅料带出单价、作品表单选布带出尺寸）
    @State private var lastEmitted: Double?
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            TextField(title, text: $text)
                .keyboardType(.decimalPad)
                .focused($focused)
                .multilineTextAlignment(.trailing)
            if let unit {
                Text(unit)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            text = Self.display(value)
            lastEmitted = value
        }
        .onChange(of: text) { _, new in
            let parsed = Self.parse(new)
            lastEmitted = parsed
            value = parsed
        }
        .onChange(of: value) { _, new in
            // 只有外部改了绑定值才回写文本。用户自己敲出来的中间值（如 "12." 解析成 12、
            // 清空成 0）不算，否则会把正在输入的内容冲掉
            guard new != lastEmitted else { return }
            lastEmitted = new
            text = Self.display(new)
        }
    }

    /// 0 显示为空：表单里「没填」比「0」更贴切
    private static func display(_ value: Double) -> String {
        value == 0 ? "" : Fmt.number(value)
    }

    /// 解析输入：小数点按当前区域（zh/en 是 "."，部分欧洲区域是 ","），千分位逗号一律忽略；
    /// 解析不了按 0
    private static func parse(_ raw: String) -> Double {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if Locale.current.decimalSeparator == "," {
            s = s.replacingOccurrences(of: ".", with: "")
            s = s.replacingOccurrences(of: ",", with: ".")
        } else {
            s = s.replacingOccurrences(of: ",", with: "")
        }
        // 粘贴 / 外接键盘能输入 "inf"、"nan"，不是有限数的一律按 0
        guard let v = Double(s), v.isFinite else { return 0 }
        return v
    }
}
