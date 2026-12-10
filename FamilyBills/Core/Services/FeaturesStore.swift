import Foundation

/// 系统运行时开关（GET /features，公开可读，登录页据此决定是否展示注册入口）
struct Features: Codable, Hashable, Sendable {
    struct System: Codable, Hashable, Sendable {
        let registrationOpen: Bool
        let familyMaxMembers: Int
        let inviteCodeRequired: Bool
    }

    struct Settlement: Codable, Hashable, Sendable {
        let read: Bool
        let createRefund: Bool
        let createReimbursement: Bool
        let createAdvance: Bool
    }

    /// 月度对账单（V33）：read 控制列表 / 详情入口；confirm 控制确认 / 重开 / 疑问操作
    struct Statement: Codable, Hashable, Sendable {
        let read: Bool
        let confirm: Bool
    }

    let system: System
    let settlement: Settlement
    let statement: Statement
    let minCookieLedgerWriteProtocol: Int
}

/// 功能开关仓库：60 秒时间缓存 + 在途请求合并（同 Web 端 fetchFeatures）
@MainActor
@Observable
final class FeaturesStore {
    private(set) var current: Features?

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private var fetchedAt: Date?
    @ObservationIgnored private var inFlight: Task<Features, Error>?

    init(api: APIClient) { self.api = api }

    func get() async throws -> Features {
        if let current, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 60 {
            return current
        }
        if let inFlight {
            return try await inFlight.value
        }
        let task = Task { () throws -> Features in
            defer { self.inFlight = nil }
            let value: Features = try await self.api.request(.get, "features")
            self.current = value
            self.fetchedAt = Date()
            return value
        }
        inFlight = task
        return try await task.value
    }

    /// 管理员改动系统设置后调用，下次 get 立即重新拉取
    func invalidate() {
        current = nil
        fetchedAt = nil
    }
}
