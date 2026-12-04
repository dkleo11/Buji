import SwiftUI
import SwiftData

@main
struct BujiApp: App {
    let container: ModelContainer

    init() {
        let schema = Schema([Fabric.self, Supply.self, Work.self])
        do {
            container = try ModelContainer(
                for: schema,
                configurations: [ModelConfiguration("Buji", schema: schema)]
            )
        } catch {
            // 打不开磁盘库时退回内存库，保证 App 能启动；磁盘上的数据不会被删
            NSLog("布迹：数据库打开失败，本次使用内存存储：\(error)")
            container = try! ModelContainer(
                for: schema,
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .modifier(AppearanceModifier())
        }
        .modelContainer(container)
    }
}
