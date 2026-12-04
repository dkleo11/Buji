import SwiftUI

/// 外观三选：跟随系统 / 浅色 / 深色
enum ThemeMode: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }
}

/// 挂在 App 根部，读 themeMode 真正切换配色
struct AppearanceModifier: ViewModifier {
    @AppStorage("themeMode") private var themeMode: String = ThemeMode.system.rawValue

    func body(content: Content) -> some View {
        content.preferredColorScheme(colorScheme)
    }

    private var colorScheme: ColorScheme? {
        switch ThemeMode(rawValue: themeMode) {
        case .light: .light
        case .dark: .dark
        default: nil
        }
    }
}
