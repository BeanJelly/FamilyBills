import Foundation
import Observation

/// 业务数据变更领域：写操作按领域精确通知，避免改一个标签或目标触发所有 Tab 全量重拉。
struct DataDomain: OptionSet, Sendable, Hashable {
    let rawValue: UInt32

    /// 收支账目、退款、导入、回收站
    static let entries = DataDomain(rawValue: 1 << 0)
    /// 资金账户、转账、对账、净资产
    static let accounts = DataDomain(rawValue: 1 << 1)
    /// 月度 / 年度预算
    static let budget = DataDomain(rawValue: 1 << 2)
    /// 分类设置
    static let categories = DataDomain(rawValue: 1 << 3)
    /// 周期账单 / 订阅
    static let recurring = DataDomain(rawValue: 1 << 4)
    /// 储蓄目标
    static let goals = DataDomain(rawValue: 1 << 5)
    /// 待收回（报销 / 代垫）
    static let receivables = DataDomain(rawValue: 1 << 6)
    /// 备注标签
    static let tags = DataDomain(rawValue: 1 << 7)
    /// 月对账单
    static let statements = DataDomain(rawValue: 1 << 8)
    /// 体重记录
    static let weights = DataDomain(rawValue: 1 << 9)

    /// 全量广播（兼容全量导入/备份恢复等全局变更）
    static let all: DataDomain = [
        .entries, .accounts, .budget, .categories, .recurring,
        .goals, .receivables, .tags, .statements, .weights,
    ]

    /// 常用多领域静态组合（兼顾可读性与 check_types 静态检查）
    static let entriesAndAccounts: DataDomain = [.entries, .accounts]
    static let entriesAndReceivables: DataDomain = [.entries, .receivables]
    static let entriesAccountsReceivables: DataDomain = [.entries, .accounts, .receivables]
    static let entriesAccountsRecurring: DataDomain = [.entries, .accounts, .recurring]
    static let tagsAndEntries: DataDomain = [.tags, .entries]
    /// 回收站：恢复 / 彻底删除 / 清空（账目 + 账户 + 备注标签）
    static let entriesAccountsTags: DataDomain = [.entries, .accounts, .tags]
    /// 回收站特殊回款恢复（退款 + 来源账目 + 账户 + 备注标签）
    static let entriesAccountsReceivablesTags: DataDomain = [.entries, .accounts, .receivables, .tags]

    /// 需要联动本地通知（到期提醒 / 预算预警）的领域
    static let notificationRelevant: DataDomain = [
        .entries, .accounts, .budget, .recurring, .receivables,
    ]

    /// 判断是否与目标领域有交集
    func intersects(_ other: DataDomain) -> Bool {
        (rawValue & other.rawValue) != 0
    }
}

/// 领域级数据版本号容器：各页面只订阅自己关心的领域计数，彻底消除跨 Tab 刷新风暴。
@MainActor @Observable
final class DataRevisions {
    private(set) var all: Int = 0
    private(set) var entries: Int = 0
    private(set) var accounts: Int = 0
    private(set) var budget: Int = 0
    private(set) var categories: Int = 0
    private(set) var recurring: Int = 0
    private(set) var goals: Int = 0
    private(set) var receivables: Int = 0
    private(set) var tags: Int = 0
    private(set) var statements: Int = 0
    private(set) var weights: Int = 0

    init() {}

    func bump(_ domains: DataDomain) {
        guard !domains.isEmpty else { return }
        all += 1
        if domains.contains(.entries) { entries += 1 }
        if domains.contains(.accounts) { accounts += 1 }
        if domains.contains(.budget) { budget += 1 }
        if domains.contains(.categories) { categories += 1 }
        if domains.contains(.recurring) { recurring += 1 }
        if domains.contains(.goals) { goals += 1 }
        if domains.contains(.receivables) { receivables += 1 }
        if domains.contains(.tags) { tags += 1 }
        if domains.contains(.statements) { statements += 1 }
        if domains.contains(.weights) { weights += 1 }
    }
}
