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

/// 功能开关仓库：60 秒时间缓存 + 在途请求合并（同 Web 端 fetchFeatures）。
/// invalidate() 递增代数并取消在途请求：换服务器后，旧站的响应不得再写进缓存或清掉新请求的登记
@MainActor
@Observable
final class FeaturesStore {
    private(set) var current: Features?

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private var fetchedAt: Date?
    @ObservationIgnored private var inFlight: Task<Features, Error>?
    @ObservationIgnored private var generation = 0

    init(api: APIClient) { self.api = api }

    func get() async throws -> Features {
        if let current, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 60 {
            return current
        }
        if let inFlight {
            return try await inFlight.value
        }
        generation += 1
        let myGeneration = generation
        let task = Task { () throws -> Features in
            let value: Features = try await self.api.request(.get, "features")
            defer {
                if self.generation == myGeneration {
                    self.inFlight = nil
                }
            }
            // 期间发生过 invalidate（换服务器 / 管理员改动）：结果只还给发起者，不再发布进缓存
            guard self.generation == myGeneration else { return value }
            self.current = value
            self.fetchedAt = Date()
            return value
        }
        inFlight = task
        return try await task.value
    }

    /// 管理员改动系统设置 / 换服务器后调用，下次 get 立即重新拉取
    func invalidate() {
        generation += 1
        inFlight?.cancel()
        inFlight = nil
        current = nil
        fetchedAt = nil
    }
}
