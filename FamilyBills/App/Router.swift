import SwiftUI

// 任务 A6 · 路由（docs/01c-CONTRACT-APP.md §2）
// 三个 Tab 各自一个 NavigationStack，路径类型统一为 Route；跨页指令（对账单 / 搜索聚焦 / 筛选）
// 由账单页消费后调用 consume* 复位。

enum AppTab: Hashable, Sendable {
    case ledger
    case statistics
    case settings
}

/// 三个 Tab 共用的路径类型
enum Route: Hashable, Sendable {
    // —— 统计组（Tab: 统计）——
    /// nil = 当月
    case review(initialMonth: String?)
    case report(year: Int)
    case netWorth

    // —— 我的组（Tab: 我的）——
    case family
    case categories
    case tags
    case budget
    case subscriptions
    case recurring
    case accounts
    case goals
    case receivables
    case trash
    case importCSV
    case weight
    case security
    case notifications
    case system
    case help
    case accountFlow(accountID: Int)

    /// 该路由所属的 Tab
    var tab: AppTab {
        switch self {
        case .review, .report, .netWorth:
            return .statistics
        case .family, .categories, .tags, .budget, .subscriptions, .recurring, .accounts, .goals,
             .receivables, .trash, .importCSV, .weight, .security, .notifications, .system, .help, .accountFlow:
            return .settings
        }
    }

    /// 页面标题（navigationTitle 用）
    var title: String {
        switch self {
        case .review: return "月度复盘"
        case .report: return "年度报告"
        case .netWorth: return "家庭净资产"
        case .family: return "家庭成员与邀请"
        case .categories: return "分类管理"
        case .tags: return "标签管理"
        case .budget: return "预算管理"
        case .subscriptions: return "订阅与日历"
        case .recurring: return "周期账单"
        case .accounts: return "资金账户"
        case .goals: return "储蓄目标"
        case .receivables: return "待收回"
        case .trash: return "回收站"
        case .importCSV: return "导入账单"
        case .weight: return "体重记录"
        case .security: return "账号与安全"
        case .notifications: return "通知与提醒"
        case .system: return "系统管理"
        case .help: return "使用帮助"
        case .accountFlow: return "账户流水"
        }
    }
}

/// 跨页带到账单页的筛选条件（全部可选）
struct LedgerFilterRequest: Hashable, Sendable {
    var type: EntryType?
    var beneficiary: String?
    var memberID: Int?
    /// yyyy-MM-dd
    var start: String?
    var end: String?
    var sort: EntrySort?
    /// 备注关键词（含 #标签）
    var keyword: String?
    /// 是否搜索全部日期
    var allDates: Bool = false
}

@MainActor @Observable
final class Router {
    var selectedTab: AppTab = .ledger
    private(set) var paths: [AppTab: [Route]] = [.ledger: [], .statistics: [], .settings: []]

    private(set) var ledgerStatementMonth: String?
    private(set) var ledgerSearchFocusTick: Int = 0
    private(set) var ledgerFilterRequest: LedgerFilterRequest?

    /// 邀请链接带入的 token（familybills://join/<token>）；JoinView 消费
    var pendingJoinToken: String?

    init() {}

    /// 供 NavigationStack(path:) 使用
    func binding(for tab: AppTab) -> Binding<[Route]> {
        Binding(
            get: { self.paths[tab, default: []] },
            set: { self.paths[tab] = $0 }
        )
    }

    /// 切到对应 Tab 并 push；栈里已有同一路由则只切 Tab / 弹到它
    func open(_ route: Route) {
        let tab = route.tab
        selectedTab = tab
        let stack = paths[tab, default: []]
        if let index = stack.firstIndex(of: route) {
            paths[tab] = Array(stack[...index])
        } else {
            paths[tab] = stack + [route]
        }
    }

    func popToRoot(_ tab: AppTab) {
        paths[tab] = []
    }

    /// 登出 / 401 / 切换账号时清空全部二级路由栈与挂起跨页指令，避免前账号页面残留
    func reset() {
        selectedTab = .ledger
        paths = [.ledger: [], .statistics: [], .settings: []]
        ledgerStatementMonth = nil
        ledgerFilterRequest = nil
    }

    func goLedger() {
        selectedTab = .ledger
    }

    /// 让账单页切到该月并打开对账单（深链 / 复盘页跳转）
    func showLedgerStatement(month: String) {
        selectedTab = .ledger
        paths[.ledger] = []
        ledgerStatementMonth = month
    }

    /// 让账单页聚焦搜索框
    func requestLedgerSearchFocus() {
        selectedTab = .ledger
        ledgerSearchFocusTick += 1
    }

    /// 让账单页按给定条件筛选（详情里点 #标签、统计页「在账单页查看与筛选」）
    func requestLedgerFilter(_ request: LedgerFilterRequest) {
        selectedTab = .ledger
        ledgerFilterRequest = request
    }

    /// 账单页消费完指令后调用
    func consumeStatementRequest() {
        ledgerStatementMonth = nil
    }

    func consumeFilterRequest() {
        ledgerFilterRequest = nil
    }
}
