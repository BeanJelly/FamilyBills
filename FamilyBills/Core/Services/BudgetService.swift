import Foundation

/// 月度 / 逐月预算与年度预算（契约 01b §3.7）
@MainActor
final class BudgetService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    /// 总预算与分类预算（month 为空 = 默认预算）
    func overview(month: String? = nil) async throws -> BudgetOverview {
        try await api.request(.get, "budget", query: ["month": month])
    }

    func save(month: String? = nil, _ request: BudgetSaveRequest) async throws {
        try await api.requestEmpty(.put, "budget", query: ["month": month], body: try api.encode(request))
    }

    /// 年度预算：进度 = YTD 消费口径净支出
    func yearly(year: Int) async throws -> BudgetYearly {
        try await api.request(.get, "budget/yearly", query: ["year": String(year)])
    }

    func saveYearly(year: Int, _ request: BudgetYearlySaveRequest) async throws -> BudgetYearly {
        try await api.request(.put, "budget/yearly", query: ["year": String(year)], body: try api.encode(request))
    }
}
