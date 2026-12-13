import Foundation
import HealthKit

// Apple 健康（HealthKit）体重同步：读取近 N 天体重样本 + 记录体重时写回。
// 全部 HKHealthStore / HKSampleQueryDescriptor 调用都在 nonisolated static 方法内完成，
// HKQuantitySample 当场转换成 Sendable 值类型 HealthWeightSample 再返回，
// 在 SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated + SWIFT_STRICT_CONCURRENCY = complete
// 下无非 Sendable 类型跨隔离域传递。

/// 一条健康体重样本（Sendable 值类型，可安全跨隔离域传递）
struct HealthWeightSample: Hashable, Sendable {
    let weightKg: Decimal
    /// "yyyy-MM-dd"（Asia/Shanghai 口径，与账本 recordedOn 一致）
    let recordedOn: String
    /// 样本原始时间（同一天有多条时用于取最新）
    let date: Date
    /// 来源是否为本 App（HKSource.default()）：本 App 写入的样本不参与导入，防自写自导死循环
    let isFromSelf: Bool
}

/// 健康授权 / 可用性错误（中文说明，供界面直接展示）
enum HealthWeightAuthError: LocalizedError, Sendable {
    /// 设备不支持 Apple 健康（健康数据不可用）
    case unavailable
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "此设备无法使用 Apple 健康（健康数据不可用）。"
        case .failed(let message):
            return message
        }
    }
}

enum HealthWeightService {
    // MARK: - 可用性与授权

    /// 设备是否支持 Apple 健康
    nonisolated static func isAvailable() -> Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    /// 是否已授权本 App 写入体重。
    /// （健康不向第三方公开「读取」授权状态，这里只能查询写入权限）
    nonisolated static func canWriteBodyMass() -> Bool {
        guard isAvailable(), let bodyMass = makeBodyMassType() else { return false }
        let store = HKHealthStore()
        return store.authorizationStatus(for: bodyMass) == .sharingAuthorized
    }

    /// 申请体重读写权限；错误转为带中文说明的 HealthWeightAuthError
    nonisolated static func requestAuthorization() async throws {
        guard isAvailable() else { throw HealthWeightAuthError.unavailable }
        guard let bodyMass = makeBodyMassType() else {
            throw HealthWeightAuthError.failed("无法初始化体重数据类型。")
        }
        let store = HKHealthStore()
        do {
            try await store.requestAuthorization(toShare: [bodyMass], read: [bodyMass])
        } catch {
            throw HealthWeightAuthError.failed(authMessage(error))
        }
    }

    // MARK: - 读取 / 写入

    /// 读取近 N 天（按上海时区自然日，含今天）的体重样本，按时间升序返回
    nonisolated static func fetchRecentWeights(days: Int = 30) async throws -> [HealthWeightSample] {
        guard isAvailable() else { throw HealthWeightAuthError.unavailable }
        guard let bodyMass = makeBodyMassType() else {
            throw HealthWeightAuthError.failed("无法初始化体重数据类型。")
        }
        let windowDays = max(days, 1)
        let calendar = LedgerDate.shanghaiCalendar
        let startOfToday = calendar.startOfDay(for: Date())
        let startDate = calendar.date(byAdding: .day, value: -(windowDays - 1), to: startOfToday) ?? startOfToday
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: nil)
        let store = HKHealthStore()
        let descriptor = HKSampleQueryDescriptor<HKQuantitySample>(
            predicates: [.quantitySample(type: bodyMass, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKQuantitySample.startDate, order: .forward)])
        let raw = try await descriptor.result(for: store)
        var samples: [HealthWeightSample] = []
        samples.reserveCapacity(raw.count)
        for sample in raw {
            let rawKg = sample.quantity.doubleValue(for: .gramUnit(with: .kilo))
            // 走字符串中转构造 Decimal（不要 Decimal(Double)），再收敛到 20–500 kg
            guard let kg = Decimal(string: String(format: "%.2f", rawKg), locale: nil),
                  kg >= 20, kg <= 500 else { continue }
            samples.append(HealthWeightSample(
                weightKg: kg,
                recordedOn: LedgerDate.string(from: sample.startDate),
                date: sample.startDate,
                isFromSelf: sample.sourceRevision.source == HKSource.default()))
        }
        return samples
    }

    /// 写入一条体重样本（20–500 kg；须先获得写入授权）。
    /// 时间：今天取当下；补记历史取当天中午 12:00（上海时区），健康按天汇总时不会跨日。
    nonisolated static func saveWeight(kg: Decimal, recordedOn: String) async throws {
        guard isAvailable() else { throw HealthWeightAuthError.unavailable }
        guard kg >= 20, kg <= 500 else {
            throw HealthWeightAuthError.failed("体重需在 20–500 kg 之间才能写入 Apple 健康。")
        }
        guard let bodyMass = makeBodyMassType() else {
            throw HealthWeightAuthError.failed("无法初始化体重数据类型。")
        }
        let store = HKHealthStore()
        guard store.authorizationStatus(for: bodyMass) == .sharingAuthorized else {
            throw HealthWeightAuthError.failed("尚未获得写入权限：请先开启「同步健康体重」并允许写入体重。")
        }
        let date: Date
        if recordedOn == LedgerDate.today() {
            date = Date()
        } else if let parsed = LedgerDate.parse(recordedOn) {
            date = parsed.addingTimeInterval(12 * 3_600)
        } else {
            date = Date()
        }
        let quantity = HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: kg.doubleValue)
        let sample = HKQuantitySample(
            type: bodyMass,
            quantity: quantity,
            start: date,
            end: date,
            metadata: [HKMetadataKeyWasUserEntered: true])
        try await store.save(sample)
    }

    // MARK: - 导入规划（纯函数，便于单元测试）

    /// 从健康样本里挑出值得上传到账本的记录：
    /// 1. 跳过本 App 自己写入的样本（isFromSelf == true，防自写自导死循环）；
    /// 2. 跳过未来日期的样本（健康 App 误录会把 weights.record 打 4xx，中断整批导入）；
    /// 3. 同一天多条只保留时间最新的一条；
    /// 4. 账本里本人已有记录的日期直接跳过（只补空缺日，不覆盖已有记录）；
    /// 5. 结果按日期升序。
    nonisolated static func planImport(samples: [HealthWeightSample], existing: [WeightItem],
                                       userID: Int) -> [HealthWeightSample] {
        let today = LedgerDate.today()
        var latestByDay: [String: HealthWeightSample] = [:]
        for sample in samples where !sample.isFromSelf {
            guard sample.recordedOn <= today else { continue }
            if let current = latestByDay[sample.recordedOn], current.date >= sample.date { continue }
            latestByDay[sample.recordedOn] = sample
        }
        let recordedDays = Set(existing.filter { $0.memberId == userID }.map(\.recordedOn))
        return latestByDay.values
            .filter { !recordedDays.contains($0.recordedOn) }
            .sorted { $0.recordedOn < $1.recordedOn }
    }

    // MARK: - 错误提示

    /// 把健康相关错误转成可直接展示的中文说明
    nonisolated static func errorMessage(_ error: Error) -> String {
        if let authError = error as? HealthWeightAuthError, let message = authError.errorDescription {
            return message
        }
        return authMessage(error)
    }

    /// 授权 / 权限类错误 → 友好中文（特别提示缺少签名 entitlement 与被拒绝两种情形）
    private nonisolated static func authMessage(_ error: Error) -> String {
        if let hkError = error as? HKError {
            switch hkError.code {
            case .errorAuthorizationDenied:
                return "健康权限已被拒绝：请在 iOS「设置」→「隐私与安全性」→「健康」里重新允许小家账本读写体重。"
            case .errorAuthorizationNotDetermined:
                return "尚未完成健康授权，请重新开启同步。"
            default:
                break
            }
        }
        return "无法连接 Apple 健康：请确认 App 带有 com.apple.developer.healthkit 签名权限，且设备支持健康数据。"
    }

    private nonisolated static func makeBodyMassType() -> HKQuantityType? {
        HKQuantityType.quantityType(forIdentifier: .bodyMass)
    }
}
