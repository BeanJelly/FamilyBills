import SwiftUI

// 家庭净资产状态机（拆离自 NetWorthView.swift，使用 GenerationGate 防竞态）

/// 走势图数据点（x = 点序号，预存 Double 避免划动图表时重复构造 NSDecimalNumber）
struct NetWorthTrendPoint: Identifiable {
    let index: Int
    let label: String
    let month: String
    let assets: Decimal
    let liabilities: Decimal
    let net: Decimal
    let assetsDouble: Double
    let liabilitiesDouble: Double
    let netDouble: Double

    var id: Int { index }
}

@MainActor
@Observable
final class NetWorthModel {
    private(set) var data: NetWorth?
    private(set) var isLoading = false
    private(set) var hasAttemptedLoad = false
    private(set) var loadError = ""
    /// 离线降级数据的时间；nil = 当前展示在线数据
    private(set) var offlineSince: Date?

    var isInitialPending: Bool {
        data == nil && loadError.isEmpty && (isLoading || !hasAttemptedLoad)
    }

    private(set) var trendPoints: [NetWorthTrendPoint] = []
    @ObservationIgnored private var gate = GenerationGate()

    /// 从离线缓存同步预填净资产（SWR：进页即显，后台静默刷新）
    func hydrateFromCache(_ app: AppModel) {
        guard data == nil, let familyId = app.session.family?.id else { return }
        guard let cached = app.offlineCache.load(NetWorth.self, key: "networth:\(String(familyId))") else {
            return
        }
        data = cached.data
        offlineSince = nil
        loadError = ""
        rebuildTrendPoints()
    }

    func load(_ app: AppModel) async {
        let request = gate.next()
        hydrateFromCache(app)
        isLoading = true
        loadError = ""
        defer {
            if gate.isCurrent(request) {
                isLoading = false
                // 首次加载即被取消（快速切页）不算「已尝试」：骨架态保持到真正跑完一轮
                if !Task.isCancelled {
                    hasAttemptedLoad = true
                }
            }
        }
        var cacheKey: String?
        if let familyId = app.session.family?.id { cacheKey = "networth:\(String(familyId))" }
        do {
            let result = try await app.services.accounts.netWorth()
            guard gate.isCurrent(request) else { return }
            data = result
            offlineSince = nil
            rebuildTrendPoints()
            if let cacheKey {
                app.offlineCache.save(result, key: cacheKey)
            }
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if let cacheKey, let cached = app.offlineCache.load(NetWorth.self, key: cacheKey) {
                data = cached.data
                offlineSince = cached.savedAt
                loadError = ""
                rebuildTrendPoints()
            } else {
                offlineSince = nil
                loadError = APIError.message(error)
            }
        }
    }

    private func rebuildTrendPoints() {
        guard let data else {
            trendPoints = []
            return
        }
        trendPoints = data.history.enumerated().map { index, point in
            NetWorthTrendPoint(
                index: index,
                label: String(point.month.dropFirst(2)).replacingOccurrences(of: "-", with: "/"),
                month: point.month,
                assets: point.assets,
                liabilities: point.liabilities,
                net: point.net,
                assetsDouble: point.assets.doubleValue,
                liabilitiesDouble: point.liabilities.doubleValue,
                netDouble: point.net.doubleValue
            )
        }
    }
}
