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

/// 健康错误分类（供 UI 决定是否展示「前往系统设置」快捷入口）
enum HealthWeightErrorKind: Equatable, Sendable {
    /// 安装包缺少 com.apple.developer.healthkit 签名权限（无签名包或免费 Apple ID 重签）
    case missingEntitlement
    /// 权限被拒绝或未开启（可引导用户前往系统设置开启）
    case permissionDenied
    /// 尚未完成授权
    case notDetermined
    /// 设备锁屏导致健康数据库不可访问
    case databaseInaccessible
    /// 设备不支持或受限
    case unavailable
    /// 其它错误
    case other
}

/// 结构化健康错误结果（分类 + 可直接展示的中文提示）
struct HealthWeightFailure: Equatable, Sendable {
    let kind: HealthWeightErrorKind
    let message: String
}

/// 健康授权 / 可用性错误（中文说明，供界面直接展示）
enum HealthWeightAuthError: LocalizedError, Sendable {
    /// 设备不支持 Apple 健康（健康数据不可用）
    case unavailable
    /// 安装包缺少 com.apple.developer.healthkit 签名权限
    case missingEntitlement(String)
    /// 权限被拒绝或未开启
    case permissionDenied(String)
    case failed(String)

    var kind: HealthWeightErrorKind {
        switch self {
        case .unavailable:
            return .unavailable
        case .missingEntitlement:
            return .missingEntitlement
        case .permissionDenied:
            return .permissionDenied
        case .failed:
            return .other
        }
    }

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "此设备无法使用 Apple 健康（健康数据不可用）。"
        case .missingEntitlement(let message):
            return message
        case .permissionDenied(let message):
            return message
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
            let failure = diagnose(error)
            switch failure.kind {
            case .missingEntitlement:
                throw HealthWeightAuthError.missingEntitlement(failure.message)
            case .permissionDenied:
                throw HealthWeightAuthError.permissionDenied(failure.message)
            case .unavailable:
                throw HealthWeightAuthError.unavailable
            case .notDetermined, .databaseInaccessible, .other:
                throw HealthWeightAuthError.failed(failure.message)
            }
        }
    }

    // MARK: - 读取 / 写入 / 删除

    /// 读取近 N 天（按上海时区自然日，含今天）的体重样本，按时间升序返回。
    /// 全程在 nonisolated 方法内消化非 Sendable 的 HKHealthStore / HKQuantitySample，满足 Swift 6 严格并发。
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
    /// 使用 HKMetadataKeySyncIdentifier + HKMetadataKeySyncVersion 实现同日原生覆盖去重。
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
            throw HealthWeightAuthError.permissionDenied(
                "尚未获得「健康」写入权限：请在 iOS「设置」→「隐私与安全性」→「健康」→「小家账本」中允许写入体重。"
            )
        }
        let date: Date
        if recordedOn == LedgerDate.today() {
            date = Date()
        } else if let parsed = LedgerDate.parse(recordedOn) {
            date = parsed.addingTimeInterval(12 * 3_600)
        } else {
            date = Date()
        }
        let syncVersion = Int(Date().timeIntervalSince1970 * 1_000)
        let quantity = HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: kg.doubleValue)
        let sample = HKQuantitySample(
            type: bodyMass,
            quantity: quantity,
            start: date,
            end: date,
            metadata: [
                HKMetadataKeyWasUserEntered: true,
                HKMetadataKeySyncIdentifier: syncIdentifier(for: recordedOn),
                HKMetadataKeySyncVersion: syncVersion,
            ])
        try await store.save(sample)
    }

    /// 删除本 App 在指定日期写入 Apple 健康的体重样本（不触碰其它来源样本；无权限或失败静默忽略）
    nonisolated static func deleteWeight(recordedOn: String) async {
        guard isAvailable(),
              let bodyMass = makeBodyMassType(),
              let dayStart = LedgerDate.parse(recordedOn) else { return }
        let store = HKHealthStore()
        guard store.authorizationStatus(for: bodyMass) == .sharingAuthorized else { return }
        let dayEnd = LedgerDate.shanghaiCalendar.date(byAdding: .day, value: 1, to: dayStart)
            ?? dayStart.addingTimeInterval(86_400)
        let datePredicate = HKQuery.predicateForSamples(withStart: dayStart, end: dayEnd, options: .strictStartDate)
        let sourcePredicate = HKQuery.predicateForObjects(from: HKSource.default())
        let compound = NSCompoundPredicate(andPredicateWithSubpredicates: [datePredicate, sourcePredicate])
        let descriptor = HKSampleQueryDescriptor<HKQuantitySample>(
            predicates: [.quantitySample(type: bodyMass, predicate: compound)],
            sortDescriptors: [])
        guard let matches = try? await descriptor.result(for: store), !matches.isEmpty else { return }
        try? await store.delete(matches)
    }

    /// 供同日覆盖去重使用的稳定同步标识（纯函数，便于测试）
    nonisolated static func syncIdentifier(for recordedOn: String) -> String {
        "familybills.weight." + recordedOn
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

    // MARK: - 错误分类与提示

    /// 按 HealthKit 错误码与底层描述分类（纯函数，便于单元测试）
    nonisolated static func classify(hkErrorCode: HKError.Code?, description: String) -> HealthWeightFailure {
        let lowered = description.lowercased()
        if lowered.contains("entitlement") || lowered.contains("com.apple.developer.healthkit") {
            return HealthWeightFailure(
                kind: .missingEntitlement,
                message: "当前安装包缺少 Apple 健康签名权限（com.apple.developer.healthkit）。无签名包或免费 Apple ID 重签无法使用「健康」，请使用支持 HealthKit 的付费开发者证书或 TrollStore 重签安装。"
            )
        }
        if let code = hkErrorCode {
            switch code {
            case .errorAuthorizationDenied:
                return HealthWeightFailure(
                    kind: .permissionDenied,
                    message: "健康权限已被拒绝：请在 iOS「设置」→「隐私与安全性」→「健康」→「小家账本」里允许读写体重。"
                )
            case .errorAuthorizationNotDetermined:
                return HealthWeightFailure(
                    kind: .notDetermined,
                    message: "尚未完成健康授权，请重新开启同步。"
                )
            case .errorDatabaseInaccessible:
                return HealthWeightFailure(
                    kind: .databaseInaccessible,
                    message: "设备锁屏时无法访问 Apple 健康数据，请解锁屏幕后重试。"
                )
            case .errorHealthDataUnavailable, .errorHealthDataRestricted:
                return HealthWeightFailure(
                    kind: .unavailable,
                    message: "此设备无法使用 Apple 健康或已被系统限制。"
                )
            default:
                break
            }
        }
        let trimmed = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let detail = trimmed.count > 120 ? String(trimmed.prefix(120)) + "…" : trimmed
            return HealthWeightFailure(
                kind: .other,
                message: "无法连接 Apple 健康（\(detail)）。请确认安装包带有 HealthKit 签名权限，且设备支持健康数据。"
            )
        }
        return HealthWeightFailure(
            kind: .other,
            message: "无法连接 Apple 健康：请确认安装包带有 HealthKit 签名权限，且设备支持健康数据。"
        )
    }

    /// 把健康相关错误转为结构化分类与可直接展示的中文说明
    nonisolated static func diagnose(_ error: Error) -> HealthWeightFailure {
        if let authError = error as? HealthWeightAuthError {
            return HealthWeightFailure(
                kind: authError.kind,
                message: authError.errorDescription ?? "无法连接 Apple 健康。"
            )
        }
        let hkCode = (error as? HKError)?.code
        let desc = (error as NSError).localizedDescription
        return classify(hkErrorCode: hkCode, description: desc)
    }

    /// 把健康相关错误转成可直接展示的中文说明
    nonisolated static func errorMessage(_ error: Error) -> String {
        diagnose(error).message
    }

    private nonisolated static func makeBodyMassType() -> HKQuantityType? {
        HKQuantityType.quantityType(forIdentifier: .bodyMass)
    }
}
