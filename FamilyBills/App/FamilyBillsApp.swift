import SwiftUI

// 任务 A6 · 应用入口（docs/01-ARCHITECTURE.md §3）：唯一容器 AppModel 注入环境。

@main
struct FamilyBillsApp: App {
    @UIApplicationDelegateAdaptor(FamilyBillsAppDelegate.self) private var appDelegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
    }
}
