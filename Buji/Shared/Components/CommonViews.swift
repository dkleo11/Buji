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

/// 提示条样式：成功 = 绿底对勾；失败 = 红底感叹号（失败提示配绿勾会让人以为操作成功了）
enum ToastStyle {
    case success
    case failure

    var color: Color {
        switch self {
        case .success: .green
        case .failure: .red
        }
    }

    var symbol: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        }
    }
}

/// 提示条（从底部弹出，1.6 秒后自动消失）
struct ToastModifier: ViewModifier {
    @Binding var message: String?
    var style: ToastStyle = .success

    /// 每条提示的序号：连续弹两句相同文案（如连删两个同名辅料）时，
    /// 前一条的定时器不能把后一条提前清掉
    @State private var seq = 0

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message {
                    Label(message, systemImage: style.symbol)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(style.color))
                        .padding(.bottom, 24)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: message)
            .onChange(of: message) { _, newValue in
                guard newValue != nil else { return }
                seq += 1
                let current = seq
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    guard current == seq else { return }
                    message = nil
                }
            }
    }
}

extension View {
    /// 成功提示（绿底对勾）
    func successToast(_ message: Binding<String?>) -> some View {
        modifier(ToastModifier(message: message))
    }

    /// 带样式的提示：失败路径必须传 .failure，否则红字配绿勾自相矛盾
    func toast(_ message: Binding<String?>, style: ToastStyle) -> some View {
        modifier(ToastModifier(message: message, style: style))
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
            // 回显写进来的文本（onAppear 首次赋值、外部改值后回写）原样解析就是当前值：
            // 直接跳过，既不触发一次无意义的写回，也挡住「格式化精度不足 → 打开表单没动过却把值改小」
            guard new != Self.display(value) else { return }
            // 清空输入框 = 0：表单里「没填」按 0 记，保持原有语义
            if new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lastEmitted = 0
                if value != 0 { value = 0 }
                return
            }
            // 解析不了（正在输入的 "12.3."、误触第二个小数点的 "1.2.3"，或粘贴的 "abc" / "nan"）：
            // 不写回 0，保留上次有效值。旧逻辑在这里把 value 一次清成 0——用户明明填了 12.3，
            // 保存时却按 0 记（布料表单还会弹「请填写长宽」），属于静默丢输入；
            // 继续键入到能解析时（"12.3." → "12.34"）会自然恢复
            guard let parsed = Self.parse(new) else { return }
            lastEmitted = parsed
            // 回显时 text 的解析值可能只是舍入后的结果；相等就不写回，
            // 否则「打开表单没动过」也会把库里的值改掉
            if parsed != value { value = parsed }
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
        value == 0 ? "" : Fmt.precise(value)
    }

    /// 解析输入：小数点按当前区域（zh/en 是 "."，部分欧洲区域是 ","），千分位逗号一律忽略；
    /// 空串按 0（清空即清零）；解析不了返回 nil —— 调用方据此保留上次有效值，不再写 0。
    /// 返回 nil 的典型输入："." / "12.3." / "1.2.3" / 粘贴的 "abc"、"nan"、"1e309"
    private static func parse(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return 0 }
        if Locale.current.decimalSeparator == "," {
            s = s.replacingOccurrences(of: ".", with: "")
            s = s.replacingOccurrences(of: ",", with: ".")
        } else {
            s = s.replacingOccurrences(of: ",", with: "")
        }
        // 粘贴 / 外接键盘能输入 "inf"、"nan"，不是有限数的一律视为解析失败
        guard let v = Double(s), v.isFinite else { return nil }
        return v
    }
}
