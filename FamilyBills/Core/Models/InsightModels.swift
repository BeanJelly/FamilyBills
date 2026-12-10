import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §13

// MARK: - 月度复盘（GET /review）

struct ReviewData: Codable, Hashable, Sendable {
    struct ReviewTotals: Codable, Hashable, Sendable {
        let income: Decimal
        let expense: Decimal
        let balance: Decimal
        let count: Int
        let refundIncome: Decimal?
    }

    struct StatisticsSummary: Codable, Hashable, Sendable {
        let totals: ReviewTotals
        let months: [MonthTotal]
    }

    struct ReviewBudget: Codable, Hashable, Sendable {
        let total: Decimal?
        let carryIn: Decimal
        let available: Decimal?
    }

    struct Mover: Codable, Hashable, Sendable, Identifiable {
        let categoryId: Int
        let name: String
        let icon: String
        let color: String
        let current: Decimal
        let previous: Decimal
        let pct: Int
        let anomaly: Bool

        var id: Int { categoryId }
    }

    struct GoalProgress: Codable, Hashable, Sendable, Identifiable {
        let id: Int
        let name: String
        let targetAmount: Decimal
        let contributedTotal: Decimal
        let targetOn: String?
        let pct: Int
    }

    /// yyyy-MM
    let month: String
    let statistics: StatisticsSummary
    let budget: ReviewBudget?
    let movers: [Mover]
    let goals: [GoalProgress]
    /// NONE / OPEN / CLOSED
    let statementStatus: String
    let summary: String?
    let summaryCached: Bool
    let summaryGeneratedAt: Date?
    let summaryError: String?
    /// 缓存后账目有增删
    let summaryStale: Bool
}

// MARK: - 财务体检（GET /health-check，静态规则）

struct HealthReport: Codable, Hashable, Sendable {
    struct Level: Codable, Hashable, Sendable {
        /// good / warn / bad / unknown
        let level: String
        let value: Decimal
        let hint: String
    }

    struct Savings: Codable, Hashable, Sendable, Identifiable {
        /// yyyy-MM
        let month: String
        let income: Decimal
        let expense: Decimal
        let ratePct: Int

        var id: String { month }
    }

    let emergency: Level
    let credit: Level
    let savings: [Savings]
    let avgMonthlyExpense: Decimal
}

// MARK: - 年度报告（GET /report?year=）

struct ReportData: Codable, Hashable, Sendable {
    struct ReportTotals: Codable, Hashable, Sendable {
        let income: Decimal
        let expense: Decimal
        let balance: Decimal
        let count: Int
    }

    struct MonthExpense: Codable, Hashable, Sendable, Identifiable {
        let month: Int
        let expense: Decimal
        let income: Decimal

        var id: Int { month }
    }

    struct TopCategory: Codable, Hashable, Sendable, Identifiable {
        let categoryId: Int?
        let name: String
        let icon: String?
        let color: String?
        let amount: Decimal
        let count: Int

        var id: Int? { categoryId }
    }

    struct MemberSummary: Codable, Hashable, Sendable, Identifiable {
        let nickname: String
        let expense: Decimal
        let income: Decimal
        let entryCount: Int

        var id: String { nickname }
    }

    struct Biggest: Codable, Hashable, Sendable {
        let note: String?
        let amount: Decimal
        let occurredOn: String
    }

    let year: Int
    let totals: ReportTotals
    let months: [MonthExpense]
    let topCategories: [TopCategory]
    let members: [MemberSummary]
    let biggest: Biggest?
    let activeDays: Int
    let entryCount: Int
    let avgDailyExpense: Decimal
}
