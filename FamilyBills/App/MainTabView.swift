import SwiftUI

// 任务 A6 · 三 Tab 主界面与悬浮液态玻璃按钮（docs/01c-CONTRACT-APP.md §5）
// 每个 Tab 一个 NavigationStack（path = Route），悬浮「记一笔 / 聊天」叠在右下角。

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
                    SettingsHomeView()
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
        .overlay(alignment: .bottomTrailing) {
            FloatingControls(tab: tab)
        }
    }
}

/// 右下角悬浮控件：聊天（带未读角标）与记一笔；同一 GlassEffectContainer
@MainActor struct FloatingControls: View {
    @Environment(AppModel.self) private var app
    let tab: AppTab

    var body: some View {
        GlassEffectContainer(spacing: 20) {
            VStack(alignment: .trailing, spacing: 12) {
                if showsChatButton {
                    chatButton
                }
                if showsAddButton {
                    addButton
                }
            }
        }
        .padding(.trailing, 20)
        .padding(.bottom, 12)
    }

    private var showsChatButton: Bool {
        !app.demo
    }

    /// 记一笔：非示例模式；在账单 / 统计 Tab 恒显示，在「我的」Tab 仅回收站与待收回页显示
    private var showsAddButton: Bool {
        if app.demo {
            return false
        }
        if tab != AppTab.settings {
            return true
        }
        let stack = app.router.paths[tab, default: []]
        guard let last = stack.last else { return false }
        switch last {
        case .trash, .receivables:
            return true
        default:
            return false
        }
    }

    private var chatButton: some View {
        Button {
            app.sheets.present(.chat)
        } label: {
            Image(systemName: "message")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Theme.text)
                .glassCircle()
                .overlay(alignment: .topTrailing) {
                    if app.chat.unread > 0 {
                        unreadBadge(app.chat.unread)
                    }
                }
        }
        .accessibilityLabel(app.chat.unread > 0 ? "聊天，\(app.chat.unread) 条未读消息" : "打开聊天")
    }

    private var addButton: some View {
        Button {
            app.sheets.present(.editor(.newEntry))
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Theme.onPrimary)
                .frame(width: 60, height: 60)
                .glassCircle(tint: Theme.primary)
        }
        .accessibilityLabel("记一笔")
    }

    private func unreadBadge(_ count: Int) -> some View {
        Text(count > 99 ? "99+" : String(count))
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(Theme.danger))
            .offset(x: 8, y: -4)
            .accessibilityHidden(true)
    }
}
