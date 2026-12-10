import Foundation
// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §4

// MARK: - 消费口径（净支出 = 原始消费 − 退款/报销抵扣；跨月抵扣按到账日落期）

struct ConsumptionSummary: Codable, Hashable, Sendable {
    let grossExpense: Decimal
    let refundReduction: Decimal
    let reimbursementReduction: Decimal
    let netExpense: Decimal
    let ordinaryIncome: Decimal
    let surplus: Decimal
}

struct ConsumptionCategory: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let gross: Decimal
    let net: Decimal

    var id: Int { categoryId }
}

struct ConsumptionMember: Codable, Hashable, Sendable, Identifiable {
    let memberId: Int
    let nickname: String
    let gross: Decimal
    let net: Decimal

    var id: Int { memberId }
}

struct ConsumptionBeneficiary: Codable, Hashable, Sendable, Identifiable {
    let key: String
    let gross: Decimal
    let net: Decimal

    var id: String { key }
}

struct ConsumptionMonth: Codable, Hashable, Sendable {
    let month: Int
    let gross: Decimal
    let reduction: Decimal
    let net: Decimal
}

struct ConsumptionView: Codable, Hashable, Sendable {
    let summary: ConsumptionSummary
    let categories: [ConsumptionCategory]
    let members: [ConsumptionMember]
    let beneficiaries: [ConsumptionBeneficiary]
    let months: [ConsumptionMonth]
}

// MARK: - 收支统计（GET /statistics）

struct CategoryTotal: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let amount: Decimal

    var id: Int { categoryId }
}

struct MemberTotal: Codable, Hashable, Sendable, Identifiable {
    let memberId: Int
    let nickname: String
    let income: Decimal
    let expense: Decimal

    var id: Int { memberId }
}

struct MonthTotal: Codable, Hashable, Sendable {
    let month: Int
    let income: Decimal
    let expense: Decimal
}

struct BeneficiaryTotal: Codable, Hashable, Sendable, Identifiable {
    let key: String
    let expense: Decimal

    var id: String { key }
}

struct Statistics: Codable, Hashable, Sendable {
    let year: Int
    /// 按年 / 自定义区间时为 nil
    let month: Int?
    let totals: Totals
    let categories: [CategoryTotal]
    let members: [MemberTotal]
    let months: [MonthTotal]
    let beneficiaries: [BeneficiaryTotal]
    let consumption: ConsumptionView?
    /// 自定义区间：startDate / endDate 非 nil 即区间视图（months 恒空）
    let startDate: String?
    let endDate: String?
}

// MARK: - 数据洞察

struct CategoryTrend: Codable, Hashable, Sendable, Identifiable {
    let categoryId: Int
    let name: String
    let icon: String
    let color: String
    let total: Decimal
    /// 恒 12 位，不足补零
    let monthly: [Decimal]

    var id: Int { categoryId }
}

struct CategoryTrends: Codable, Hashable, Sendable {
    let year: Int
    let categories: [CategoryTrend]?
}

struct HeatmapDay: Codable, Hashable, Sendable, Identifiable {
    let date: String
    let expense: Decimal

    var id: String { date }
}

struct HeatmapResponse: Codable, Hashable, Sendable {
    let days: [HeatmapDay]
    let totalExpense: Decimal
}

struct FundFlowLink: Codable, Hashable, Sendable {
    let source: String
    let target: String
    let value: Decimal
}

struct FundFlowResponse: Codable, Hashable, Sendable {
    let incomeNodes: [String]
    let accountNodes: [String]
    let expenseNodes: [String]
    let links: [FundFlowLink]
    let totalIncome: Decimal
    let totalExpense: Decimal
}
