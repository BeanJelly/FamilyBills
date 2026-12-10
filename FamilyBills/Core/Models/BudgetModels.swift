import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §8

// MARK: - 月度 / 逐月预算（GET | PUT /budget）

struct CategoryBudget: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let amount: Decimal

    var id: Int { categoryId }
}

struct BudgetOverview: Codable, Hashable, Sendable {
    let total: Decimal?
    /// 上月结转（逐月预算：上月预算 − 上月净支出的剩余，单步不复利）
    let carryIn: Decimal?
    let available: Decimal?
    let categories: [CategoryBudget]?
}

struct CategoryBudgetInput: Encodable, Hashable, Sendable {
    var categoryId: Int
    var amount: String
}

struct BudgetSaveRequest: Encodable, Hashable, Sendable {
    /// nil = 不设总预算
    var total: String?
    var categories: [CategoryBudgetInput]
}

// MARK: - 年度预算（GET | PUT /budget/yearly）

struct BudgetYearlyMonth: Codable, Hashable, Sendable, Identifiable {
    /// yyyy-MM
    let month: String
    let netExpense: Decimal

    var id: String { month }
}

struct BudgetYearly: Codable, Hashable, Sendable {
    let year: Int
    let total: Decimal?
    /// 年初至今净支出（消费口径）
    let spentYtd: Decimal
    let months: [BudgetYearlyMonth]
}

struct BudgetYearlySaveRequest: Encodable, Hashable, Sendable {
    /// nil / 空串 = 清除年度预算
    var total: String?
}

// MARK: - 两年对比（GET /statistics/compare，资金流口径）

struct YearCompareCategory: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let thisYear: Decimal
    let lastYear: Decimal

    var id: Int { categoryId }
}

struct YearCompareMonth: Codable, Hashable, Sendable, Identifiable {
    let month: Int
    let thisYear: Decimal
    let lastYear: Decimal

    var id: Int { month }
}

struct YearCompare: Codable, Hashable, Sendable {
    let year: Int
    let thisTotal: Decimal
    let lastTotal: Decimal
    let categories: [YearCompareCategory]
    let months: [YearCompareMonth]
}

// MARK: - 订阅与固定支出（GET /subscriptions/overview）

struct SubscriptionItem: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    /// EXPENSE / INCOME
    let type: String
    let amount: Decimal
    let frequency: String
    let categoryName: String
    let categoryIcon: String
    let categoryColor: String
    let note: String?
    let nextDue: String?
    let daysUntil: Int
    let monthlyEquivalent: Decimal
    let intervalDays: Int?
}

struct SubscriptionsOverview: Codable, Hashable, Sendable {
    let monthlyExpense: Decimal
    let monthlyIncome: Decimal
    let yearlyExpense: Decimal
    let activeCount: Int
    let items: [SubscriptionItem]
}

// MARK: - 备份恢复（POST /backup/import）

struct BackupImportResult: Codable, Hashable, Sendable {
    let categories: Int
    let accounts: Int
    let budgets: Int
    let recurring: Int
    let transfers: Int
    let entries: Int
    let weights: Int
    let skippedExisting: Int
    let skippedFuzzy: Int
}
