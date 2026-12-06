import SwiftUI
import SwiftData

@main
struct BujiApp: App {
    let container: ModelContainer
    /// 磁盘库打不开时会退回内存库（本次改动不落盘）。必须让用户看到，
    /// 否则界面一片空白、新建的东西重启就没了，看起来像数据被清空。
    let storageWarning: String?

    init() {
        let schema = Schema([Fabric.self, Supply.self, Work.self])
        do {
            container = try ModelContainer(
                for: schema,
                configurations: [ModelConfiguration("Buji", schema: schema)]
            )
            storageWarning = nil
        } catch {
            // 打不开磁盘库时退回内存库，保证 App 能启动；磁盘上的数据不会被删
            NSLog("布迹：数据库打开失败，本次使用内存存储：\(error)")
            container = try! ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            storageWarning = "数据库暂时无法打开，这次打开期间的修改不会保存。请完全退出 App 后重新打开；如果仍然这样，先在「设置 › 数据管理」导出一份备份。"
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(storageWarning: storageWarning)
                .modifier(AppearanceModifier())
                .modifier(UpdateCheckLifecycle())
        }
        .modelContainer(container)
    }
}
