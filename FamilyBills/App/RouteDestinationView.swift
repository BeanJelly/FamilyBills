import SwiftUI

// 任务 A6 · 路由目的地分发（docs/01c-CONTRACT-APP.md §5 路由目的地表）
// 按契约的视图名与初始化参数逐字构造；页面类型由各功能任务提供。

@MainActor struct RouteDestinationView: View {
    let route: Route

    var body: some View {
        Group {
            switch route {
            case .review(let initialMonth):
                ReviewView(initialMonth: initialMonth)
            case .report(let year):
                ReportView(year: year)
            case .netWorth:
                NetWorthView()
            case .accountFlow(let accountID):
                AccountFlowView(accountID: accountID)
            case .family:
                FamilySettingsView()
            case .categories:
                CategorySettingsView()
            case .tags:
                TagsSettingsView()
            case .budget:
                BudgetSettingsView()
            case .subscriptions:
                SubscriptionsView()
            case .recurring:
                RecurringSettingsView()
            case .accounts:
                AccountsSettingsView()
            case .goals:
                GoalSettingsView()
            case .receivables:
                ReceivablesView()
            case .trash:
                TrashView()
            case .importCSV:
                ImportView()
            case .weight:
                WeightSettingsView()
            case .security:
                SecuritySettingsView()
            case .notifications:
                NotificationSettingsView()
            case .system:
                SystemSettingsView()
            case .help:
                HelpView()
            }
        }
        // 二级推入页一律隐藏底部 TabBar（长页内容 / 头像 / 标题不被悬浮 TabBar 遮挡）
        .toolbar(.hidden, for: .tabBar)
    }
}
