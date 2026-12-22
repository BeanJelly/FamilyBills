import Foundation
import HealthKit

// Apple 健康（HealthKit）体重同步：读取近 N 天体重样本 + 记录体重时写回。
// HKHealthStore 全局共享单一实例（Apple 建议复用；频繁创建会被系统限流），
// 由 MainActor 隔离的 HealthStoreProvider 持有，涉及它的方法标 @MainActor；
// 纯函数（planImport / classify / diagnose / syncIdentifier / isAvailable）保持 nonisolated，
// 供非隔离单测与任意上下文调用。HKQuantitySample 当场转换成 Sendable 值类型 HealthWeightSample，
// 在 SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated + SWIFT_STRICT_CONCURRENCY = complete
// 下无非 Sendable 类型跨隔离域传递。

/// 共享 HKHealthStore 的持有者：MainActor 隔离保证实例只被主线程访问
@MainActor
private final class HealthStoreProvider {
    static let shared = HealthStoreProvider()
    private var created: HKHealthStore?
    private init() {}

    /// 懒创建：调用方已用 isAvailable() 守卫，这里只负责复用同一实例
    var store: HKHealthStore {
        if let created { return created }
        let store = HKHealthStore()
        created = store
        return store
    }
}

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
    /// 同步版本号的 UserDefaults 键（saveWeight 写入版本时持久化，保证跨启动单调）
    nonisolated private static let syncVersionDefaultsKey = "familybills.health.weight.syncVersion"

    // MARK: - 可用性与授权

    /// 设备是否支持 Apple 健康
    nonisolated static func isAvailable() -> Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    /// 共享 HKHealthStore（未在 @MainActor 上下文调用会编译失败，见各方法隔离标注）
    @MainActor private static func sharedStore() -> HKHealthStore? {
        guard isAvailable() else { return nil }
        return HealthStoreProvider.shared.store
    }

    /// 是否已授权本 App 写入体重。
    /// （健康不向第三方公开「读取」授权状态，这里只能查询写入权限）
    @MainActor static func canWriteBodyMass() -> Bool {
        guard let store = sharedStore(), let bodyMass = makeBodyMassType() else { return false }
        return store.authorizationStatus(for: bodyMass) == .sharingAuthorized
    }

    /// 申请体重读写权限；错误转为带中文说明的 HealthWeightAuthError
    @MainActor static func requestAuthorization() async throws {
        guard let store = sharedStore() else { throw HealthWeightAuthError.unavailable }
        guard let bodyMass = makeBodyMassType() else {
            throw HealthWeightAuthError.failed("无法初始化体重数据类型。")
        }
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
    /// 窗口含今天全天、不含未来样本（strictStartDate + 有界 end），并限制返回条数防全表扫描。
    /// 倒序取「最近的 limit 条」再翻回升序：正序 + limit 在样本数超过上限时（如 7 天 >70 条）
    /// 保留的是最旧的样本，最新的体重反而会被丢掉
    @MainActor static func fetchRecentWeights(days: Int = 30) async throws -> [HealthWeightSample] {
        guard let store = sharedStore() else { throw HealthWeightAuthError.unavailable }
        guard let bodyMass = makeBodyMassType() else {
            throw HealthWeightAuthError.failed("无法初始化体重数据类型。")
        }
        let windowDays = max(days, 1)
        let calendar = LedgerDate.shanghaiCalendar
        let startOfToday = calendar.startOfDay(for: Date())
        let startDate = calendar.date(byAdding: .day, value: -(windowDays - 1), to: startOfToday) ?? startOfToday
        // 结束边界 = 明天 00:00（上海时区，走 Calendar 加一天而非固定 86400 秒）：今天全天都进窗口，未来误录的样本不进
        let endDate = calendar.date(byAdding: .day, value: 1, to: startOfToday)
            ?? startOfToday.addingTimeInterval(86_400)
        let predicate = HKQuery.predicateForSamples(withStart: startDate, end: endDate, options: .strictStartDate)
        let descriptor = HKSampleQueryDescriptor<HKQuantitySample>(
            predicates: [.quantitySample(type: bodyMass, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\HKQuantitySample.startDate, order: .reverse)],
            limit: max(windowDays * 10, 50))
        let raw = try await descriptor.result(for: store)
        let ordered = raw.reversed()
        var samples: [HealthWeightSample] = []
        samples.reserveCapacity(raw.count)
        for sample in ordered {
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
    /// 使用 HKMetadataKeySyncIdentifier + HKMetadataKeySyncVersion 实现同日原生覆盖去重；
    /// recordedOn 非法日期（不存在的日历日 / 格式不对）直接抛错（绝不悄悄落到今天，把体重记到错误的日子）
    @MainActor static func saveWeight(kg: Decimal, recordedOn: String) async throws {
        guard LedgerDate.isValidDate(recordedOn) else {
            throw HealthWeightAuthError.failed("体重记录日期无效（" + recordedOn + "），请重新选择日期。")
        }
        guard let store = sharedStore() else { throw HealthWeightAuthError.unavailable }
        guard kg >= 20, kg <= 500 else {
            throw HealthWeightAuthError.failed("体重需在 20–500 kg 之间才能写入 Apple 健康。")
        }
        guard let bodyMass = makeBodyMassType() else {
            throw HealthWeightAuthError.failed("无法初始化体重数据类型。")
        }
        guard store.authorizationStatus(for: bodyMass) == .sharingAuthorized else {
            throw HealthWeightAuthError.permissionDenied(
                "尚未获得「健康」写入权限：请在 iOS「设置」→「隐私与安全性」→「健康」→「小家账本」中允许写入体重。"
            )
        }
        let now = Date()
        let date: Date
        if recordedOn == LedgerDate.today() {
            date = now
        } else {
            // isValidDate 已确保可解析（含「日历上不存在」的日期，如 2 月 30 日）；?? now 只是防御性兜底
            date = LedgerDate.parse(recordedOn)?.addingTimeInterval(12 * 3_600) ?? now
        }
        // 同步版本号严格单调：上次版本 +1 与当前毫秒取大者，同毫秒连写也不会版本回退导致覆盖去重失效
        let lastVersion = UserDefaults.standard.integer(forKey: syncVersionDefaultsKey)
        let nowMillis = Int(now.timeIntervalSince1970 * 1_000)
        let syncVersion = max(lastVersion + 1, nowMillis)
        UserDefaults.standard.set(syncVersion, forKey: syncVersionDefaultsKey)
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

    /// 删除本 App 在指定日期写入 Apple 健康的体重样本（不触碰其它来源样本；无权限或失败静默忽略）。
    /// 按 syncIdentifier 匹配：只删本 App 打过标记的样本，同日其它来源（手环 / 健康App手动）记录不受影响
    @MainActor static func deleteWeight(recordedOn: String) async {
        guard LedgerDate.isValidDate(recordedOn),
              let store = sharedStore(),
              let bodyMass = makeBodyMassType(),
              let dayStart = LedgerDate.parse(recordedOn) else { return }
        guard store.authorizationStatus(for: bodyMass) == .sharingAuthorized else { return }
        let dayEnd = LedgerDate.shanghaiCalendar.date(byAdding: .day, value: 1, to: dayStart)
            ?? dayStart.addingTimeInterval(86_400)
        let datePredicate = HKQuery.predicateForSamples(withStart: dayStart, end: dayEnd, options: .strictStartDate)
        let sourcePredicate = HKQuery.predicateForObjects(from: HKSource.default())
        let syncPredicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeySyncIdentifier,
            allowedValues: [syncIdentifier(for: recordedOn)])
        let compound = NSCompoundPredicate(andPredicateWithSubpredicates: [datePredicate, sourcePredicate, syncPredicate])
        let descriptor = HKSampleQueryDescriptor<HKQuantitySample>(
            predicates: [.quantitySample(type: bodyMass, predicate: compound)],
            sortDescriptors: [])
        guard let matches = try? await descriptor.result(for: store), !matches.isEmpty else { return }
        try? await store.delete(matches)
    }

    /// 供同日覆盖去重使用的稳定同步标识（纯函数，便于测试）。
    /// scopeTag 可选（多账号 / 多家庭区分用；缺省与旧数据完全一致，已有样本不受影响）
    nonisolated static func syncIdentifier(for recordedOn: String, scopeTag: String? = nil) -> String {
        if let scopeTag, !scopeTag.isEmpty {
            return "familybills.weight." + scopeTag + "." + recordedOn
        }
        return "familybills.weight." + recordedOn
    }

    // MARK: - 导入规划（纯函数，便于单元测试）

    /// 从健康样本里挑出值得上传到账本的记录：
    /// 1. 跳过本 App 自己写入的样本（isFromSelf == true，防自写自导死循环）；
    /// 2. 跳过未来日期的样本（健康 App 误录会把 weights.record 打 4xx，中断整批导入）；
    /// 3. 同一天多条只保留时间最新的一条；
    /// 4. 账本里本人已有记录的日期直接跳过（只补空缺日，不覆盖已有记录）；
    /// 5. 结果按日期升序。
    nonisolated static func planImport(samples: [HealthWeightSample], existing: [WeightItem],
                                       userID: Int,
                                       today: String = LedgerDate.today()) -> [HealthWeightSample] {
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
