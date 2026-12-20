import SwiftUI

// 任务 A6 · 三 Tab 主界面（docs/01c-CONTRACT-APP.md §5）
// 每个 Tab 一个 NavigationStack（path = Route）。「记一笔 / 聊天」在导航栏右上角
// （ChatToolbarButton / AddEntryToolbarButton）；不再用叠在内容上的悬浮按钮。

@MainActor struct MainTabView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var router = app.router
        TabView(selection: $router.selectedTab) {
            Tab("账单", systemImage: "book.closed", value: AppTab.ledger) {
                tabRoot(.ledger) {
                    if app.demo {
                        DemoLedgerView()
                    } else {
                        LedgerView()
                    }
                }
            }
            Tab("统计", systemImage: "chart.bar.xaxis", value: AppTab.statistics) {
                tabRoot(.statistics) {
                    if app.demo {
                        DemoStatsView()
                    } else {
                        StatisticsView()
                    }
                }
            }
            Tab("我的", systemImage: "person.2", value: AppTab.settings) {
                tabRoot(.settings) {
                    // 示例模式不挂真实设置页：它会发真实请求、也能改真实数据
                    if app.demo {
                        DemoSettingsView()
                    } else {
                        SettingsHomeView()
                    }
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }

    private func tabRoot(_ tab: AppTab, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack(path: app.router.binding(for: tab)) {
            content()
                .navigationDestination(for: Route.self) { route in
                    RouteDestinationView(route: route)
                }
        }
    }
}
