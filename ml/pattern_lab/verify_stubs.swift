import Foundation

// 与 Buji/Shared/Models/Fabric.swift 中的两个枚举保持一致，仅供 macOS 命令行验证工具编译核心代码使用（不进 App 工程）。
enum FabricColorCategory: String, CaseIterable, Identifiable, Sendable {
    case red = "红"
    case orange = "橙"
    case yellow = "黄"
    case green = "绿"
    case blue = "蓝"
    case purple = "紫"
    case pink = "粉"
    case brown = "棕"
    case black = "黑"
    case white = "白"
    case gray = "灰"

    var id: String { rawValue }
}

enum FabricPattern: String, CaseIterable, Identifiable, Sendable {
    case solid = "纯色"
    case stripe = "条纹"
    case plaid = "格纹"
    case dot = "波点"
    case floral = "碎花"
    case geometric = "几何"
    case print = "印花"
    case other = "其他"

    var id: String { rawValue }
}
