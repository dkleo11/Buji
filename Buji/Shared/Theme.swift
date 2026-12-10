import SwiftUI
import UIKit

enum Theme {
    /// 主色：陶土红，偏手工感
    static let accent = Color(red: 0.76, green: 0.45, blue: 0.38)
    /// 废弃损耗的提示色
    static let scrapColor = Color(red: 0.85, green: 0.55, blue: 0.25)
}

extension Color {
    /// 支持 "#RRGGBB" 或 "RRGGBB"
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 6, let v = UInt64(s, radix: 16) {
            self.init(
                red: Double((v >> 16) & 0xFF) / 255,
                green: Double((v >> 8) & 0xFF) / 255,
                blue: Double(v & 0xFF) / 255
            )
        } else {
            self.init(red: 0.6, green: 0.6, blue: 0.6)
        }
    }

    /// "#RRGGBB"
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(
            format: "#%02X%02X%02X",
            Int((r * 255).rounded()),
            Int((g * 255).rounded()),
            Int((b * 255).rounded())
        )
    }

    /// 相对亮度 0~1，用来决定叠在颜色上的文字用黑还是白
    var relativeBrightness: Double {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return Double(0.299 * r + 0.587 * g + 0.114 * b)
    }
}

enum Fmt {
    private static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "zh_CN")
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 2
        return f
    }()

    /// 非默认小数位的 formatter 按位数缓存：列表每行都调 Fmt.area / Fmt.number(_, maxDigits: 0)，
    /// 每次现建 NumberFormatter 会让滚动明显变慢
    private static var cachedFormatters: [Int: NumberFormatter] = [:]
    /// NumberFormatter 不是线程安全的；UI 与后台任务都可能走到这里，统一加锁
    private static let formatterLock = NSLock()

    /// 调用方必须已持有 formatterLock
    private static func cachedFormatter(maxDigits: Int) -> NumberFormatter {
        if let f = cachedFormatters[maxDigits] { return f }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "zh_CN")
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = maxDigits
        cachedFormatters[maxDigits] = f
        return f
    }

    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.setLocalizedDateFormatFromTemplate("yMMMM")
        return f
    }()

    /// 输入框回显用：不带千分位、最多 10 位小数。
    /// 只保留 2 位会让「打开表单没做任何修改」也把 54.123456 悄悄截成 54.12 写回库里；
    /// 6 位仍会把 0.12345678 截成 0.123457（下次回显再解析又写回，等于静默改数据）。
    /// 10 位覆盖手输精度；仍不能精确还原的（0.30000000000000004、1e-12 等）由 precise() 兜底。
    /// locale 必须与输入框的解析口径一致：固定 zh_CN 的 "." 在逗号小数点区域（如 de_DE）
    /// 会被 DecimalField.parse 当成千分位，54.12 直接变成 5412（放大 100 倍）。
    private static let preciseFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale.current
        f.minimumFractionDigits = 0
        f.maximumFractionDigits = 10
        f.usesGroupingSeparator = false
        return f
    }()

    /// 把 NumberFormatter 的输出读回 Double，只用于回显的往返校验（逗号小数点区域先换成 "."）
    private static func decimalValue(of formatted: String) -> Double? {
        let normalized = Locale.current.decimalSeparator == ","
            ? formatted.replacingOccurrences(of: ",", with: ".")
            : formatted
        return Double(normalized)
    }

    /// Double 的最短往返表示（String(v) 总能 parse 回同一个值）；逗号小数点区域换成本地写法，
    /// 否则 DecimalField.parse 会把 "." 当千分位
    private static func shortestDescription(_ v: Double) -> String {
        let text = String(v)
        guard Locale.current.decimalSeparator == "," else { return text }
        return text.replacingOccurrences(of: ".", with: ",")
    }

    /// ¥12.5 —— 最多两位小数，去掉多余的 0
    static func money(_ v: Double) -> String { "¥" + number(v) }

    /// 表单输入框回显：最多 10 位小数；对任意有限值保证 parse(display(v)) == v
    static func precise(_ v: Double) -> String {
        if !v.isFinite { return "0" }
        formatterLock.lock()
        let text = preciseFormatter.string(from: NSNumber(value: v)) ?? "0"
        formatterLock.unlock()
        // 10 位小数仍不能精确还原（有效位更多的计算值），或极端值被格式化成几十上百位数字：
        // 退回 Double 的最短往返表示，输入框再解析时不会把值改掉，也不会撑破输入框。
        if text.count <= 40, let parsed = decimalValue(of: text), parsed == v { return text }
        return shortestDescription(v)
    }

    static func number(_ v: Double, maxDigits: Int = 2) -> String {
        if !v.isFinite { return "0" }
        // 极大有限值（1e308 会被格式化成 309 位数字）会把列表 / 详情整行撑破；
        // 1e12 起改用 3 位有效数字的科学记数。正常金额 / 面积远小于该阈值，格式不变。
        if abs(v) >= 1e12 { return compact(v) }
        formatterLock.lock()
        defer { formatterLock.unlock() }
        let formatter = maxDigits == 2 ? numberFormatter : cachedFormatter(maxDigits: maxDigits)
        return formatter.string(from: NSNumber(value: v)) ?? "0"
    }

    /// 1e+12 / 1.23e+15：只用于 |v| ≥ 1e12 的极端值，避免整行被数字占满
    private static func compact(_ v: Double) -> String {
        String(format: "%.3g", v)
    }

    /// 面积：不足 1 m² 用 cm²，达到 1 m² 用 m²
    static func area(_ cm2: Double) -> String {
        if cm2 >= 10_000 { return number(cm2 / 10_000) + " m²" }
        return number(cm2, maxDigits: 0) + " cm²"
    }

    /// 每 cm² 成本换算成每 m² 展示
    static func pricePerM2(_ pricePerCm2: Double) -> String {
        money(pricePerCm2 * 10_000) + "/m²"
    }

    static func date(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(Locale(identifier: "zh_CN")))
    }

    static func dateTime(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: "zh_CN")))
    }

    /// 制作时长：90 → "1 小时 30 分"，45 → "45 分钟"，3 小时 → "3 小时"；0 → nil（未记录）
    /// 超过 1 年按「超过 1 年」显示：时长框输入过长数字会存成极大值，不该把整行布局撑破
    static func duration(_ minutes: Int) -> String? {
        guard minutes > 0 else { return nil }
        if minutes > 60 * 24 * 365 { return "超过 1 年" }
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 && m > 0 { return "\(h) 小时 \(m) 分" }
        if h > 0 { return "\(h) 小时" }
        return "\(m) 分钟"
    }

    static func month(_ d: Date) -> String {
        monthFormatter.string(from: d)
    }
}
