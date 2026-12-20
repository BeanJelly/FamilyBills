import Foundation

/// 统计查询条件：年 / 月或自定义区间 / 成员
struct StatisticsQuery: Hashable, Sendable {
    var year: Int?
    var month: Int?
    var start: String?
    var end: String?
    var memberID: Int?
}

/// 收支统计 / 数据洞察 / 年报 / 月度复盘 / 财务体检（契约 01b §3.6）
@MainActor
final class StatisticsService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func statistics(_ query: StatisticsQuery) async throws -> Statistics {
        let params: APIClient.Query = [
            "year": query.year.map(String.init),
            "month": query.month.map(String.init),
            "start": query.start,
            "end": query.end,
            "memberId": query.memberID.map(String.init),
        ]
        return try await api.request(.get, "statistics", query: params)
    }

    /// 分类全年 12 个月净支出走势（消费口径）
    func categoryTrends(year: Int, memberID: Int? = nil) async throws -> [CategoryTrend] {
        let params: APIClient.Query = [
            "year": String(year),
            "memberId": memberID.map(String.init),
        ]
        let value: CategoryTrends = try await api.request(.get, "statistics/category-trends", query: params)
        return value.categories ?? []
    }

    func heatmap(year: Int, memberID: Int? = nil) async throws -> HeatmapResponse {
        let params: APIClient.Query = [
            "year": String(year),
            "memberId": memberID.map(String.init),
        ]
        return try await api.request(.get, "statistics/heatmap", query: params)
    }

    func fundFlow(year: Int, memberID: Int? = nil) async throws -> FundFlowResponse {
        let params: APIClient.Query = [
            "year": String(year),
            "memberId": memberID.map(String.init),
        ]
        return try await api.request(.get, "statistics/flow", query: params)
    }

    func yearCompare(year: Int, memberID: Int? = nil) async throws -> YearCompare {
        let params: APIClient.Query = [
            "year": String(year),
            "memberId": memberID.map(String.init),
        ]
        return try await api.request(.get, "statistics/compare", query: params)
    }

    func report(year: Int) async throws -> ReportData {
        try await api.request(.get, "report", query: ["year": String(year)])
    }

    /// 月度复盘（regenerate 时追加 regenerate=true，强制重出摘要）。
    /// regenerate 有服务端副作用（重新调用 LLM、重复扣额度）：放宽超时到 60 秒并禁用 GET 自动重试，
    /// 避免「>20s 超时重发一次」把额度双扣
    func review(year: Int, month: Int, regenerate: Bool = false) async throws -> ReviewData {
        let params: APIClient.Query = [
            "year": String(year),
            "month": String(month),
            "regenerate": regenerate ? "true" : nil,
        ]
        return try await api.request(.get, "review", query: params,
                                     timeout: 60, retryable: !regenerate)
    }

    func healthCheck() async throws -> HealthReport {
        try await api.request(.get, "health-check")
    }
}
