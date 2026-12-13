import SwiftUI
import Charts
import UIKit

// 任务 B7 · 体重记录（移植 Web 端 components/WeightManager.vue）
// 家庭共享、每人每天一条（同日重记覆盖）、趋势双线（配方 b：x = 去重日期序号）。
// 体脂率由服务端按身体档案（Deurenberg 公式）在每次记体重时计算。

@MainActor
@Observable
final class WeightsModel {
    var items: [WeightItem] = []
    var profiles: [BodyProfile] = []
    var isLoading = false
    private(set) var hasAttemptedLoad = false
    private(set) var hasData = false
    var loadError = ""
    /// 离线降级数据的时间；nil = 当前展示在线数据
    private(set) var offlineSince: Date?

    var isInitialPending: Bool {
        !hasData && loadError.isEmpty && (isLoading || !hasAttemptedLoad)
    }

    // —— 记录表单（默认体重 = 上次记录值；日期默认今天，可补记）——
    var weightDraft = ""
    var recordDate = LedgerDate.parse(LedgerDate.today()) ?? Date()
    var isSaving = false

    // —— 身体档案 ——
    var heightDraft = ""
    var gender = "MALE"
    var ageDraft = ""
    var isProfileSaving = false
    var profileError = ""
    /// 折叠态：首次加载时定态（已设档案收起、未设展开），用户手动切换后不再干预
    var profileOpen = true
    @ObservationIgnored var profileTouched = false
    /// 档案表单是否已同步过（避免 SWR 后台刷新覆盖用户正在输入的身高/年龄/性别）
    @ObservationIgnored private var hasSyncedProfileForm = false

    // —— Apple 健康联动（app.settings.healthKitSyncEnabled 开启时）——
    /// 健康里有今日体重而账本本人还没有今日记录时的一键填入建议
    var healthSuggestion: HealthWeightSample?
    var isHealthSyncing = false
    var healthError = ""
    var healthErrorKind: HealthWeightErrorKind?
    private(set) var isRequestingHealthAuth = false

    // —— 触感反馈计数（记录 / 删除 / 档案保存成功与失败）——
    var successTick = 0
    var errorTick = 0

    // —— 派生缓存：applyResponse 里一次性算好，body 渲染 / 按键零排序零映射 ——
    /// 关键指标摘要（按家庭成员顺序）
    fileprivate private(set) var memberSummaries: [WeightMemberSummary] = []
    /// 全部记录去重后的升序日期（图表 x 轴）
    private(set) var dedupedDates: [String] = []
    /// 每位成员一条折线的图表系列（点值已转 Double，绘图零转换）
    fileprivate private(set) var chartSeries: [WeightSeries] = []
    /// 明细列表（按日期降序）
    private(set) var descendingHistory: [WeightItem] = []

    /// 使在途 load 过期（记录 / 删除后旧响应不得回写）
    @ObservationIgnored private var generation = 0

    /// 记录按日期升序
    nonisolated private static func sortedAscending(_ list: [WeightItem]) -> [WeightItem] {
        list.sorted { $0.recordedOn < $1.recordedOn }
    }

    /// 从离线缓存同步预填体重记录与身体档案（SWR：进页即显，后台静默刷新）
    @MainActor func hydrateFromCache(_ app: AppModel) {
        guard !hasData, let familyId = app.session.family?.id else { return }
        guard let cached = app.offlineCache.load(
            WeightResponse.self,
            key: "weights:\(String(familyId))"
        ) else { return }
        hasData = true
        offlineSince = nil
        loadError = ""
        applyResponse(cached.data, userID: app.session.user?.id ?? 0,
                      syncProfile: true, members: app.session.members)
    }

    @MainActor func load(_ app: AppModel, forceProfileSync: Bool = false) async {
        generation += 1
        let request = generation
        hydrateFromCache(app)
        isLoading = true
        loadError = ""
        defer {
            if request == generation {
                isLoading = false
                hasAttemptedLoad = true
            }
        }
        var cacheKey: String?
        if let familyId = app.session.family?.id { cacheKey = "weights:\(String(familyId))" }
        do {
            let data = try await app.services.weights.list()
            guard request == generation else { return }
            hasData = true
            offlineSince = nil
            applyResponse(data, userID: app.session.user?.id ?? 0,
                          syncProfile: forceProfileSync || !hasSyncedProfileForm,
                          members: app.session.members)
            if let cacheKey {
                app.offlineCache.save(data, key: cacheKey)
            }
            await refreshHealthSuggestion(app)
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if let cacheKey, let cached = app.offlineCache.load(WeightResponse.self, key: cacheKey) {
                hasData = true
                offlineSince = cached.savedAt
                loadError = ""
                applyResponse(cached.data, userID: app.session.user?.id ?? 0,
                              syncProfile: !hasSyncedProfileForm, members: app.session.members)
            } else {
                offlineSince = nil
                loadError = APIError.message(error)
            }
        }
    }

    /// 记下（20–500 kg；日期 ≤ 今天，同一天覆盖）
    @MainActor func record(_ app: AppModel) async {
        let trimmed = weightDraft.trimmingCharacters(in: .whitespaces)
        guard let value = Money.parse(trimmed), value >= 20, value <= 500 else {
            app.toast.show("请输入 20–500 之间的体重", style: .warning)
            return
        }
        let dateText = LedgerDate.string(from: recordDate)
        let today = LedgerDate.today()
        guard dateText >= "1900-01-01", dateText <= today else {
            app.toast.show("记录日期须在今天及之前", style: .warning)
            return
        }
        guard !isSaving, !isHealthSyncing else { return }
        isSaving = true
        defer { isSaving = false }
        generation += 1
        let request = generation
        do {
            let data = try await app.services.weights.record(WeightRecordRequest(
                weightKg: Money.plain(value),
                recordedOn: dateText == today ? nil : dateText))
            guard request == generation else { return }
            let userID = app.session.user?.id ?? 0
            offlineSince = nil
            applyResponse(data, userID: userID, syncProfile: false,
                          members: app.session.members)
            if let familyId = app.session.family?.id {
                app.offlineCache.save(data, key: "weights:\(String(familyId))")
            }
            weightDraft = Money.compact(value)
            recordDate = LedgerDate.parse(today) ?? Date()
            // 每次记录后立即反馈体脂率（有档案才有）
            let mine = WeightsModel.sortedAscending(data.items).last(where: { $0.memberId == userID })
            if let fat = mine?.bodyFatPct {
                app.toast.success("已记录 · 体脂 " + Money.compact(fat) + "%")
            } else {
                app.toast.success("已记录")
            }
            successTick += 1
            // 开启自动写入时同步到 Apple 健康；失败不回滚账本成功提示
            if app.settings.healthKitSyncEnabled && app.settings.healthKitAutoWriteEnabled {
                await writeWeightToHealth(value: value, dateText: dateText)
            }
            // 今日已有本人记录，健康建议（若有）随之失效
            await refreshHealthSuggestion(app)
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    /// 删除本人的一条记录
    @MainActor func deleteRecord(_ app: AppModel, _ item: WeightItem) async {
        guard !isSaving, !isHealthSyncing else { return }
        isSaving = true
        defer { isSaving = false }
        generation += 1
        let request = generation
        do {
            let data = try await app.services.weights.delete(id: item.id)
            guard request == generation else { return }
            offlineSince = nil
            applyResponse(data, userID: app.session.user?.id ?? 0,
                          syncProfile: false, members: app.session.members)
            if let familyId = app.session.family?.id {
                app.offlineCache.save(data, key: "weights:\(String(familyId))")
            }
            app.toast.success("已删除")
            successTick += 1
            // 删掉今日记录后健康建议可能重新成立
            await refreshHealthSuggestion(app)
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    /// 身体档案（身高 80–250 / 年龄 10–100，仅本人）保存后重载（历史体脂率按新档案重算）
    @MainActor func saveProfile(_ app: AppModel) async {
        let heightText = heightDraft.trimmingCharacters(in: .whitespaces)
        guard let height = Int(heightText), height >= 80, height <= 250 else {
            profileError = "身高须为 80–250 的整数厘米"
            errorTick += 1
            return
        }
        let ageText = ageDraft.trimmingCharacters(in: .whitespaces)
        guard let age = Int(ageText), age >= 10, age <= 100 else {
            profileError = "年龄须为 10–100 的整数"
            errorTick += 1
            return
        }
        guard !isProfileSaving else { return }
        isProfileSaving = true
        profileError = ""
        defer { isProfileSaving = false }
        do {
            try await app.services.weights.saveProfile(
                BodyProfileRequest(heightCm: height, gender: gender, age: age))
            app.toast.success("身体档案已保存")
            successTick += 1
            await load(app, forceProfileSync: true)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            profileError = APIError.message(error)
            errorTick += 1
        }
    }

    // MARK: - Apple 健康

    /// 开关「同步健康体重」：开启时请求读写授权，失败回退 false 并留下结构化错误；
    /// 授权后无论是否有写入权限都刷新今日建议，再复核写入权限——被拒时关闭自动写入并引导用户前往系统设置
    @MainActor func setHealthSyncEnabled(_ enabled: Bool, app: AppModel) async {
        if !enabled {
            app.settings.healthKitSyncEnabled = false
            healthError = ""
            healthErrorKind = nil
            healthSuggestion = nil
            return
        }
        guard !isRequestingHealthAuth else { return }
        isRequestingHealthAuth = true
        defer { isRequestingHealthAuth = false }
        healthError = ""
        healthErrorKind = nil
        do {
            try await HealthWeightService.requestAuthorization()
            app.settings.healthKitSyncEnabled = true
            await refreshHealthSuggestion(app)
            if HealthWeightService.canWriteBodyMass() {
                healthError = ""
                healthErrorKind = nil
            } else {
                // 只授了读、没授写：读同步照常，自动写入必须关掉，否则每次记体重都白试
                app.settings.healthKitAutoWriteEnabled = false
                healthError = "「健康」未允许写入体重，自动写入已关闭；可在 iOS「设置」→「隐私与安全性」→「健康」→「小家账本」中开启写入权限。"
                healthErrorKind = .permissionDenied
                errorTick += 1
            }
        } catch {
            app.settings.healthKitSyncEnabled = false
            let failure = HealthWeightService.diagnose(error)
            healthError = failure.message
            healthErrorKind = failure.kind
            errorTick += 1
        }
    }

    /// 开关「记体重时自动写入『健康』」：开启前复核写入权限，未授权时保持关闭并引导去系统设置开启
    @MainActor func setHealthAutoWriteEnabled(_ enabled: Bool, app: AppModel) {
        if !enabled {
            app.settings.healthKitAutoWriteEnabled = false
            if healthErrorKind == .permissionDenied {
                healthError = ""
                healthErrorKind = nil
            }
            return
        }
        if HealthWeightService.canWriteBodyMass() {
            app.settings.healthKitAutoWriteEnabled = true
            healthError = ""
            healthErrorKind = nil
        } else {
            app.settings.healthKitAutoWriteEnabled = false
            healthError = "尚未获得「健康」写入权限：请在 iOS「设置」→「隐私与安全性」→「健康」→「小家账本」中允许写入体重。"
            healthErrorKind = .permissionDenied
            errorTick += 1
        }
    }

    /// 返回前台时刷新健康权限状态（已在系统设置打开写入权限时清除过期报错）并更新今日建议
    @MainActor func refreshHealthPermissionStatus(_ app: AppModel) async {
        guard app.settings.healthKitSyncEnabled else { return }
        if healthErrorKind == .permissionDenied && HealthWeightService.canWriteBodyMass() {
            healthError = ""
            healthErrorKind = nil
        }
        await refreshHealthSuggestion(app)
    }

    /// 健康今日体重建议：静默读近 7 天；本人账本里还没有今日记录时提示一键填入。失败静默忽略。
    /// 只看本 App 之外的来源（isFromSelf = 自己刚写入的样本，不再建议回填）
    @MainActor private func refreshHealthSuggestion(_ app: AppModel) async {
        guard app.settings.healthKitSyncEnabled else {
            healthSuggestion = nil
            return
        }
        do {
            let samples = try await HealthWeightService.fetchRecentWeights(days: 7)
            let today = LedgerDate.today()
            let userID = app.session.user?.id ?? 0
            let todaySample = samples.last(where: { !$0.isFromSelf && $0.recordedOn == today })
            let hasMineToday = items.contains {
                $0.memberId == userID && $0.recordedOn == today
            }
            if let todaySample, !hasMineToday {
                healthSuggestion = todaySample
            } else {
                healthSuggestion = nil
            }
        } catch {
            healthSuggestion = nil
        }
    }

    /// 「从健康同步近 30 天」：读取 → 规划 → 逐日上传（只补空缺日）→ 更新同步时间 → 重载
    @MainActor func importFromHealth(_ app: AppModel) async {
        guard !isHealthSyncing, !isSaving else { return }
        isHealthSyncing = true
        defer { isHealthSyncing = false }
        do {
            let samples = try await HealthWeightService.fetchRecentWeights(days: 30)
            let userID = app.session.user?.id ?? 0
            let today = LedgerDate.today()
            let pending = HealthWeightService.planImport(samples: samples, existing: items, userID: userID)
            var imported = 0
            var failureMessage = ""
            for sample in pending {
                do {
                    let data = try await app.services.weights.record(WeightRecordRequest(
                        weightKg: Money.plain(sample.weightKg),
                        recordedOn: sample.recordedOn == today ? nil : sample.recordedOn))
                    applyResponse(data, userID: userID, syncProfile: false,
                                  members: app.session.members)
                    imported += 1
                } catch {
                    if (error as? APIError)?.isCancelled == true { return }
                    failureMessage = APIError.message(error)
                    break
                }
            }
            if failureMessage.isEmpty {
                app.settings.healthKitLastSyncAt = Date()
                healthError = ""
                healthErrorKind = nil
            } else {
                healthError = failureMessage
                healthErrorKind = .other
                errorTick += 1
            }
            if imported > 0 {
                app.toast.success("已从健康导入 " + String(imported) + " 条记录")
                successTick += 1
            } else if failureMessage.isEmpty {
                app.toast.show("近 30 天暂无新的健康体重记录")
            }
            await load(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            let failure = HealthWeightService.diagnose(error)
            healthError = failure.message
            healthErrorKind = failure.kind
            errorTick += 1
        }
    }

    /// 记录成功后自动写入 Apple 健康；失败只记 healthError，不打断账本成功提示
    @MainActor private func writeWeightToHealth(value: Decimal, dateText: String) async {
        do {
            try await HealthWeightService.saveWeight(kg: value, recordedOn: dateText)
            healthError = ""
            healthErrorKind = nil
        } catch {
            let failure = HealthWeightService.diagnose(error)
            healthError = failure.message
            healthErrorKind = failure.kind
        }
    }

    // MARK: - 内部

    private func applyResponse(_ data: WeightResponse, userID: Int,
                               syncProfile: Bool, members: [Member]) {
        items = data.items
        profiles = data.profiles ?? []
        rebuildDerivedData(members: members)
        // 默认体重 = 上次记录值：日常只需微调小数，不用每次重输
        if weightDraft.isEmpty {
            let mine = WeightsModel.sortedAscending(items).last(where: { $0.memberId == userID })
            if let mine {
                weightDraft = Money.compact(mine.weightKg)
            }
        }
        if syncProfile {
            syncProfileForm(userID: userID)
        }
    }

    /// 一次性算好全部派生数据（摘要 / 图表系列 / 去重日期 / 降序明细），
    /// 之后 body 无论渲染多少次、表单敲多少个字都只读缓存
    private func rebuildDerivedData(members: [Member]) {
        let sorted = WeightsModel.sortedAscending(items)

        // 去重升序日期（x 轴）
        var seenDates = Set<String>()
        var dates: [String] = []
        for item in sorted where !seenDates.contains(item.recordedOn) {
            seenDates.insert(item.recordedOn)
            dates.append(item.recordedOn)
        }
        dedupedDates = dates

        // 关键指标摘要：每位有记录的成员 → 起始 / 当前 / 变化 / 最新体脂率
        memberSummaries = members.compactMap { member -> WeightMemberSummary? in
            let records = sorted.filter { $0.memberId == member.id }
            guard let first = records.first, let last = records.last else { return nil }
            let change = (last.weightKg - first.weightKg).rounded(toPlaces: 1)
            // 最新一条带体脂率的记录（旧记录可能没有）
            let fat = records.reversed().first(where: { $0.bodyFatPct != nil })?.bodyFatPct
            let profile = profiles.first(where: { $0.memberId == member.id })
            let band = fat.map { fatBand($0, gender: profile?.gender ?? "MALE") }
            return WeightMemberSummary(memberID: member.id, nickname: member.nickname,
                                       start: first.weightKg, current: last.weightKg,
                                       currentOn: last.recordedOn, change: change,
                                       fat: fat, fatBand: band)
        }

        // 图表系列：每位成员一条折线；颜色按下标（0 → 品牌绿，其余 → 青蓝）。
        // 成员头像用的金 / 玫色面积填充发灰，折线图里不用
        let lineColors: [Color] = [Theme.primary, Theme.income, Theme.beneficiaryChild, Theme.memberPartner]
        chartSeries = members.enumerated().compactMap { index, member -> WeightSeries? in
            let records = sorted.filter { $0.memberId == member.id }
            guard !records.isEmpty else { return nil }
            let byDate = Dictionary(records.map { ($0.recordedOn, $0) },
                                    uniquingKeysWith: { first, _ in first })
            var previousWeight: Decimal?
            let points = dates.enumerated().compactMap { position, date -> WeightChartPoint? in
                guard let item = byDate[date] else { return nil }
                let delta = previousWeight.map { (item.weightKg - $0).rounded(toPlaces: 1) }
                previousWeight = item.weightKg
                return WeightChartPoint(
                    index: position,
                    date: date,
                    value: item.weightKg.doubleValue,
                    weightKg: item.weightKg,
                    bodyFatPct: item.bodyFatPct,
                    deltaFromPrevious: delta
                )
            }
            guard !points.isEmpty else { return nil }
            return WeightSeries(memberID: member.id, nickname: member.nickname,
                                color: lineColors[index % lineColors.count],
                                points: points)
        }

        // 明细：按日期降序
        descendingHistory = items.sorted { $0.recordedOn > $1.recordedOn }
    }

    private func syncProfileForm(userID: Int) {
        hasSyncedProfileForm = true
        let profile = profiles.first(where: { $0.memberId == userID })
        heightDraft = profile.map { String($0.heightCm) } ?? ""
        gender = profile?.gender ?? "MALE"
        ageDraft = profile.map { String($0.age) } ?? ""
        if !profileTouched {
            profileOpen = (profile == nil)
        }
    }

    // MARK: - 体脂等级

    /// MALE [10, 20, 25] / FEMALE [18, 25, 30]
    private func fatBand(_ pct: Decimal, gender: String) -> FatBand {
        let bands: [Int] = gender == "FEMALE" ? [18, 25, 30] : [10, 20, 25]
        if pct < Decimal(bands[0]) { return FatBand(label: "偏低", color: Theme.textMuted) }
        if pct < Decimal(bands[1]) { return FatBand(label: "正常", color: Theme.income) }
        if pct < Decimal(bands[2]) { return FatBand(label: "偏高", color: Theme.warning) }
        return FatBand(label: "偏高多", color: Theme.danger)
    }
}

/// 趋势图的单点（x = 去重日期列表里的序号；同时保留当日原始数值与体脂，点选 O(1) 读取）
private struct WeightChartPoint: Hashable {
    let index: Int
    let date: String
    let value: Double
    let weightKg: Decimal
    let bodyFatPct: Decimal?
    let deltaFromPrevious: Decimal?
}

/// 图表渲染用的预计算系列（Chart 闭包内零 if / 零过滤）
private struct WeightDisplaySeries: Identifiable {
    let series: WeightSeries
    let dotPoints: [WeightChartPoint]

    var id: Int { series.id }
}

/// 选中某日时的单条成员读数
private struct WeightPointReadout: Identifiable {
    let memberID: Int
    let nickname: String
    let color: Color
    let point: WeightChartPoint

    var id: Int { memberID }
}

/// 一位成员的折线
private struct WeightSeries: Identifiable {
    let memberID: Int
    let nickname: String
    let color: Color
    let points: [WeightChartPoint]

    var id: Int { memberID }
}

/// 关键指标里一位成员的摘要
private struct WeightMemberSummary: Identifiable {
    let memberID: Int
    let nickname: String
    let start: Decimal
    let current: Decimal
    let currentOn: String
    let change: Decimal
    let fat: Decimal?
    let fatBand: FatBand?

    var id: Int { memberID }
}

/// 体脂等级（中文成人常用区间）
private struct FatBand: Hashable {
    let label: String
    let color: Color
}

@MainActor
struct WeightSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = WeightsModel()
    /// 待确认删除的本人记录（确认 Sheet）
    @State private var deleting: WeightItem?
    /// 明细分页大小：一次只布局一页，点「加载更多」追加
    @State private var historyLimit = 20
    /// 趋势图当前筛选成员（nil = 全部；多人家庭首次加载默认聚焦本人，避免跨成员大跨度压平曲线）
    @State private var selectedMemberID: Int?
    /// 是否已完成过默认成员聚焦（用户手动切到「全部」后不再覆盖）
    @State private var memberFilterInitialized = false
    /// 图表交互选中 X 坐标（chartXSelection）
    @State private var selectedChartX: Double?
    /// 抬手后保留最近一次点选的日期索引，方便从容看数值
    @State private var pinnedDateIndex: Int?

    private var myID: Int {
        app.session.user?.id ?? 0
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if let offlineSince = model.offlineSince {
                    ErrorBanner(message: "当前为离线数据 · 缓存于 " + LedgerDate.clockTime(offlineSince) + "，可能不是最新。",
                                actionTitle: "重新加载",
                                action: { Task { await model.load(app) } })
                } else if !model.loadError.isEmpty && !model.items.isEmpty {
                    ErrorBanner(message: model.loadError + " 当前保留上次结果。",
                                actionTitle: "重试",
                                action: { Task { await model.load(app) } })
                }
                if !model.loadError.isEmpty && model.items.isEmpty {
                    AsyncStateView(kind: .error, title: "体重记录没加载出来", message: model.loadError,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.load(app) } })
                        .cardSurface()
                } else if model.isInitialPending {
                    SkeletonListView(rows: 5)
                        .cardSurface()
                } else {
                    if !model.memberSummaries.isEmpty {
                        metricsCard
                    }
                    WeightRecordCard(model: model)
                    WeightProfileCard(model: model)
                    WeightHealthSyncCard(model: model)
                    if model.items.isEmpty {
                        emptyState
                    } else {
                        trendCard
                        historyCard
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Route.weight.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.hydrateFromCache(app)
            if !model.chartSeries.isEmpty {
                syncDefaultMemberFilter()
            }
        }
        .task {
            await model.load(app)
            syncDefaultMemberFilter()
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .confirmationDialog(
            "删除这条记录？",
            isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let deleting {
                    Task { await model.deleteRecord(app, deleting) }
                }
                self.deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            // 系统弹窗上的 .privacyRedacted() 不生效（弹窗脱离视图环境），隐私模式下直接换脱敏文案
            if let deleting {
                if app.settings.privacyOn {
                    Text("删除这条记录后将从趋势与明细中移除。")
                } else {
                    Text(deleting.recordedOn + " · " + deleting.nickname + " · "
                         + Money.compact(deleting.weightKg) + " kg")
                }
            }
        }
    }

    // MARK: - 关键指标

    private var metricsCard: some View {
        PanelCard(title: "关键指标") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(model.memberSummaries.enumerated()), id: \.element.id) { index, summary in
                    if index > 0 {
                        Rectangle()
                            .fill(Theme.borderLight)
                            .frame(height: 1)
                    }
                    memberSummary(summary)
                }
            }
        }
    }

    private func memberSummary(_ summary: WeightMemberSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(summary.nickname)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                changeText(summary)
            }
            numsRow(summary)
        }
        .padding(.vertical, 2)
    }

    /// 变化：减为好事（income 绿）、增为 danger 红、持平中性
    private func changeText(_ summary: WeightMemberSummary) -> some View {
        Group {
            if summary.change == 0 {
                Text("持平")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text((summary.change < 0 ? "−" : "+") + Money.compact(summary.change.absolute) + " kg").privacyRedacted()
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(summary.change < 0 ? Theme.income : Theme.danger)
            }
        }
        .monospacedDigit()
    }

    /// 起始 / 当前 / 体脂：三列等宽网格，每列是「小标题在上、数值在下」，各列上下对齐。
    /// （以前三列结构不同又按首行基线对齐，「起始」的数值会掉到下一行）
    @ViewBuilder
    private func numsRow(_ summary: WeightMemberSummary) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                metricCell("起始", value: Money.compact(summary.start))
                metricCell("当前", value: Money.compact(summary.current),
                           detail: String(summary.currentOn.suffix(5)))
                fatCell(summary)
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                metricCell("起始", value: Money.compact(summary.start))
                metricCell("当前", value: Money.compact(summary.current),
                           detail: String(summary.currentOn.suffix(5)))
                fatCell(summary)
            }
        }
    }

    private func metricCell(_ title: String, value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).privacyRedacted()
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textHeading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 体脂列；没有体脂数据时留空，保持三列宽度
    @ViewBuilder
    private func fatCell(_ summary: WeightMemberSummary) -> some View {
        if let fat = summary.fat {
            VStack(alignment: .leading, spacing: 4) {
                Text("体脂")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Money.compact(fat) + "%").privacyRedacted()
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textHeading)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let band = summary.fatBand {
                        Text(band.label)
                            .font(.caption2)
                            .foregroundStyle(band.color)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Color.clear
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
    }

    // MARK: - 趋势

    @ViewBuilder
    private var trendCard: some View {
        let dates = model.dedupedDates
        let visible = visibleChartSeries
        let hasCurve = visible.contains { $0.points.count > 1 }
        let recordedIndices = recordedDateIndices(in: visible)
        let activeIndex = resolveActiveIndex(recordedIndices: recordedIndices)
        let yStats = weightRange(in: visible)
        let yTicks = ChartStyle.niceRangeTicks(min: yStats.min, max: yStats.max, maxIntervals: 4)

        PanelCard(title: "趋势", caption: "单位：kg") {
            if dates.count > 1 && !visible.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if model.chartSeries.count > 1 {
                        memberFilterBar
                    }
                    if hasCurve {
                        trendHighlightHeader(
                            dates: dates,
                            visible: visible,
                            activeIndex: activeIndex,
                            yRange: yStats
                        )
                        trendChart(
                            dates: dates,
                            visible: visible,
                            activeIndex: activeIndex,
                            yTicks: yTicks
                        )
                    } else {
                        singleDayHint(text: "当前筛选成员仅记录 1 天——再记一天，或切到「全部」查看家庭趋势。")
                    }
                }
                .onChange(of: selectedChartX) { _, next in
                    if let next, let snapped = nearestIndex(to: next, in: recordedIndices) {
                        pinnedDateIndex = snapped
                    }
                }
                .onChange(of: selectedMemberID) { _, _ in
                    selectedChartX = nil
                    pinnedDateIndex = nil
                }
                .onChange(of: model.dedupedDates) { _, _ in
                    selectedChartX = nil
                    pinnedDateIndex = nil
                    syncDefaultMemberFilter()
                }
                .sensoryFeedback(.selection, trigger: activeIndex)
            } else {
                singleDayHint(text: "已记录 1 天——再记一天，或把之前的体重补记进来，就能看到体重趋势线。")
            }
        }
    }

    private func singleDayHint(text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.xyaxis.line")
                .font(.title)
                .foregroundStyle(Theme.primary.opacity(0.4))
            Text(text)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    /// 多人家庭首次进入默认聚焦到当前用户（若本人有 >=2 条记录），避免跨成员 20+ kg 差距把曲线压平
    private func syncDefaultMemberFilter() {
        guard !memberFilterInitialized, model.chartSeries.count > 1 else { return }
        if let mine = model.chartSeries.first(where: { $0.memberID == myID && $0.points.count > 1 }) {
            selectedMemberID = mine.memberID
        }
        memberFilterInitialized = true
    }

    /// 成员切换胶囊（兼具图例与 Y 轴聚焦：多人差距大时点单人即可放大观察细节波动）
    private var memberFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.chartSeries) { series in
                    memberFilterChip(
                        title: series.nickname,
                        dotColor: series.color,
                        isSelected: selectedMemberID == series.memberID
                    ) {
                        withAnimation(.snappy) { selectedMemberID = series.memberID }
                    }
                }
                memberFilterChip(title: "全部", dotColor: nil, isSelected: selectedMemberID == nil) {
                    withAnimation(.snappy) { selectedMemberID = nil }
                }
            }
        }
    }

    private func memberFilterChip(
        title: String,
        dotColor: Color?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.textHeading : Theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isSelected ? Theme.panel : Theme.insetBackground)
                    .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0), radius: 2, x: 0, y: 1)
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Theme.border : Color.clear, lineWidth: 0.5)
            )
            // 胶囊外观不变，命中区扩到 44pt
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 顶部健康风数值读数：点按/划动点位时展示该日精确体重、较前次变化与体脂
    private func trendHighlightHeader(
        dates: [String],
        visible: [WeightSeries],
        activeIndex: Int?,
        yRange: (min: Double, max: Double)
    ) -> some View {
        let rangeText = "区间 \(ChartStyle.compactDecimalValue(yRange.min)) – \(ChartStyle.compactDecimalValue(yRange.max)) kg"

        return VStack(alignment: .leading, spacing: 4) {
            if let index = activeIndex, dates.indices.contains(index) {
                let readouts = pointReadouts(at: index, in: visible)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(dates[index])
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Button {
                        withAnimation(.snappy) {
                            pinnedDateIndex = nil
                            selectedChartX = nil
                        }
                    } label: {
                        Text("重置")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Theme.primary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if visible.count == 1, let item = readouts.first {
                    singlePointHero(item)
                } else {
                    multiPointReadout(readouts)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(rangeText)
                        .privacyRedacted()
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text("点按曲线查看数值")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                }

                if visible.count == 1, let series = visible.first, let latest = series.points.last {
                    let item = WeightPointReadout(
                        memberID: series.memberID,
                        nickname: series.nickname,
                        color: series.color,
                        point: latest
                    )
                    singlePointHero(item, suffix: "最新 · \(String(latest.date.suffix(5)))")
                } else {
                    let latestReadouts = visible.compactMap { series -> WeightPointReadout? in
                        guard let latest = series.points.last else { return nil }
                        return WeightPointReadout(
                            memberID: series.memberID,
                            nickname: series.nickname,
                            color: series.color,
                            point: latest
                        )
                    }
                    multiPointReadout(latestReadouts)
                }
            }
        }
    }

    private func singlePointHero(_ item: WeightPointReadout, suffix: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Money.compact(item.point.weightKg) + " kg")
                    .privacyRedacted()
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textHeading)
                    .contentTransition(.numericText())
                if let suffix {
                    Text(suffix)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                }
            }

            HStack(spacing: 8) {
                if let delta = item.point.deltaFromPrevious {
                    if delta == 0 {
                        Text("较前次持平")
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        let sign = delta < 0 ? "−" : "+"
                        Text("较前次 " + sign + Money.compact(delta.absolute) + " kg")
                            .privacyRedacted()
                            .foregroundStyle(delta < 0 ? Theme.income : Theme.danger)
                    }
                } else if item.point.bodyFatPct == nil {
                    Text("首条记录")
                        .foregroundStyle(Theme.textMuted)
                }
                if let fat = item.point.bodyFatPct {
                    Text("体脂 " + Money.compact(fat) + "%")
                        .privacyRedacted()
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    private func multiPointReadout(_ readouts: [WeightPointReadout]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(readouts) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Circle()
                            .fill(item.color)
                            .frame(width: 7, height: 7)
                        Text(item.nickname)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                        Text(Money.compact(item.point.weightKg) + " kg")
                            .privacyRedacted()
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textHeading)
                        if let fat = item.point.bodyFatPct {
                            Text(Money.compact(fat) + "%")
                                .privacyRedacted()
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(Theme.textMuted)
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    /// 体重趋势图：自适应 Y 轴区间（不从 0 起步）、单人带贴底渐变面积、点按/划动标线与气泡读数
    private func trendChart(
        dates: [String],
        visible: [WeightSeries],
        activeIndex: Int?,
        yTicks: [Double]
    ) -> some View {
        let privacyOn = app.settings.privacyOn
        let yLower = yTicks.first ?? 0
        let yUpper = Swift.max(yTicks.last ?? (yLower + 2), yLower + 0.5)

        let allX = visible.flatMap { $0.points.map(\.index) }
        let minX = allX.min() ?? 0
        let maxX = allX.max() ?? Swift.max(dates.count - 1, 1)
        let xLower = Double(minX) - (minX == maxX ? 0.5 : 0.35)
        let xUpper = Double(maxX) + (minX == maxX ? 0.5 : 0.35)
        let xTicks = xAxisTickIndices(minX: minX, maxX: maxX)

        // Chart 内容闭包内禁止 if/switch：先在外部准备好选中标线、单人面积与可见点位
        let focusMarks: [Int] = activeIndex.map { [$0] } ?? []
        let areaPoints: [WeightChartPoint] = visible.count == 1 ? (visible.first?.points ?? []) : []
        let areaColor = visible.first?.color ?? Theme.primary
        let showAllDots = (maxX - minX) <= 40
        let displaySeries: [WeightDisplaySeries] = visible.map { series in
            let dots = showAllDots
                ? series.points
                : series.points.filter { $0.index == activeIndex }
            return WeightDisplaySeries(series: series, dotPoints: dots)
        }
        let calloutAlignment: Alignment = {
            guard let active = activeIndex else { return .center }
            let span = Swift.max(maxX - minX, 1)
            let progress = Double(active - minX) / Double(span)
            if progress < 0.25 { return .leading }
            if progress > 0.75 { return .trailing }
            return .center
        }()
        let calloutText = activeIndex.map { pointCalloutText(at: $0, dates: dates, in: visible) } ?? ""

        return Chart {
            // 选中点位竖向标线 + 紧贴点位上方的轻量数值胶囊
            ForEach(focusMarks, id: \.self) { selected in
                RuleMark(x: .value("选中", Double(selected)))
                    .foregroundStyle(Theme.chartSelectionLine)
                    .lineStyle(ChartStyle.selectionLineStyle)
                    .annotation(position: .top, alignment: calloutAlignment, spacing: 4) {
                        Text(calloutText)
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.chartCapsuleForeground)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(Theme.chartCapsuleBackground)
                            )
                            .privacyRedacted()
                    }
            }

            // 单人视角使用 yStart = yLower 的面积渐变（不再把 Y 轴拉回 0）；
            // .monotone 单调三次插值：平滑且绝不越过实际极值，避免在紧凑 Y 轴下刺穿上下界
            ForEach(areaPoints, id: \.index) { point in
                AreaMark(
                    x: .value("x", Double(point.index)),
                    yStart: .value("基线", yLower),
                    yEnd: .value("体重", point.value)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(ChartStyle.areaGradient(tint: areaColor))
            }

            ForEach(displaySeries) { item in
                ForEach(item.series.points, id: \.index) { point in
                    LineMark(
                        x: .value("x", Double(point.index)),
                        y: .value("体重", point.value),
                        series: .value("成员", item.series.memberID)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ChartStyle.lineWidth, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(item.series.color)
                }

                ForEach(item.dotPoints, id: \.index) { point in
                    let isSelected = activeIndex == point.index
                    PointMark(
                        x: .value("x", Double(point.index)),
                        y: .value("体重", point.value)
                    )
                    .foregroundStyle(item.series.color)
                    .symbolSize(isSelected ? 82 : 28)
                }
            }
        }
        .chartYScale(domain: yLower...yUpper)
        .chartXScale(domain: xLower...xUpper)
        .chartXAxis {
            AxisMarks(values: xTicks.map { Double($0) }) { value in
                AxisValueLabel {
                    if let raw = value.as(Double.self) {
                        let i = Int(raw)
                        if dates.indices.contains(i) {
                            Text(dates[i].suffix(5))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(activeIndex == i ? Theme.textHeading : Theme.textMuted)
                        }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: ChartStyle.gridLineWidth))
                    .foregroundStyle(Theme.chartGrid)
                AxisValueLabel {
                    if let kg = value.as(Double.self) {
                        Text(ChartStyle.compactDecimalValue(kg))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            // 隐私模式下 Y 轴体重刻度打码（按任务约定用本地 privacyOn 直控 .redacted）
                            .redacted(reason: privacyOn ? .placeholder : [])
                    }
                }
            }
        }
        .chartXSelection(value: $selectedChartX)
        .chartLegend(.hidden)
        .padding(.top, 18)
        .frame(height: 236)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 趋势辅助计算

    private var visibleChartSeries: [WeightSeries] {
        guard let selectedMemberID else { return model.chartSeries }
        let matched = model.chartSeries.filter { $0.memberID == selectedMemberID }
        return matched.isEmpty ? model.chartSeries : matched
    }

    private func recordedDateIndices(in seriesList: [WeightSeries]) -> [Int] {
        var set = Set<Int>()
        for series in seriesList {
            for point in series.points {
                set.insert(point.index)
            }
        }
        return set.sorted()
    }

    private func resolveActiveIndex(recordedIndices: [Int]) -> Int? {
        if let selectedChartX {
            return nearestIndex(to: selectedChartX, in: recordedIndices)
        }
        if let pinnedDateIndex, recordedIndices.contains(pinnedDateIndex) {
            return pinnedDateIndex
        }
        return nil
    }

    private func nearestIndex(to target: Double, in sortedIndices: [Int]) -> Int? {
        guard let first = sortedIndices.first else { return nil }
        var best = first
        var bestDistance = abs(Double(first) - target)
        for candidate in sortedIndices {
            let distance = abs(Double(candidate) - target)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }

    private func weightRange(in seriesList: [WeightSeries]) -> (min: Double, max: Double) {
        var lo = Double.greatestFiniteMagnitude
        var hi = -Double.greatestFiniteMagnitude
        for series in seriesList {
            for point in series.points {
                if point.value < lo { lo = point.value }
                if point.value > hi { hi = point.value }
            }
        }
        guard lo <= hi else { return (0, 1) }
        return (lo, hi)
    }

    private func pointReadouts(at index: Int, in seriesList: [WeightSeries]) -> [WeightPointReadout] {
        seriesList.compactMap { series in
            guard let point = series.points.first(where: { $0.index == index }) else { return nil }
            return WeightPointReadout(
                memberID: series.memberID,
                nickname: series.nickname,
                color: series.color,
                point: point
            )
        }
    }

    private func pointCalloutText(at index: Int, dates: [String], in seriesList: [WeightSeries]) -> String {
        let readouts = pointReadouts(at: index, in: seriesList)
        let shortDate = dates.indices.contains(index) ? String(dates[index].suffix(5)) : ""
        if readouts.count == 1, let only = readouts.first {
            return "\(Money.compact(only.point.weightKg)) kg"
        }
        if readouts.count == 2 {
            return readouts.map { Money.compact($0.point.weightKg) }.joined(separator: " / ") + " kg"
        }
        return readouts.isEmpty ? shortDate : "\(String(readouts.count)) 人 · \(shortDate)"
    }

    private func xAxisTickIndices(minX: Int, maxX: Int) -> [Int] {
        let span = maxX - minX
        if span <= 0 { return [minX] }
        let step = Swift.max(1, Int(ceil(Double(span) / 4.0)))
        var ticks: [Int] = []
        var cursor = minX
        while cursor <= maxX {
            ticks.append(cursor)
            cursor += step
        }
        if let last = ticks.last, last != maxX {
            if maxX - last >= Swift.max(step / 2, 1) {
                ticks.append(maxX)
            } else {
                ticks[ticks.count - 1] = maxX
            }
        }
        return ticks
    }

    // MARK: - 明细

    /// 明细分页展示：先布局前 20 行，点「加载更多」再追加，长列表首帧不卡
    private var historyCard: some View {
        let history = model.descendingHistory
        return PanelCard(title: "明细", caption: "\(String(history.count)) 条") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(history.prefix(historyLimit)) { item in
                    historyRow(item)
                }
                if history.count > historyLimit {
                    Button {
                        historyLimit += 20
                    } label: {
                        Text("加载更多（还有 \(String(history.count - historyLimit)) 条）")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    @ViewBuilder
    private func historyRow(_ item: WeightItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(item.recordedOn)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
            Text(item.nickname)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(historyValue(item))
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .privacyRedacted()
                .foregroundStyle(Theme.text)
            if item.memberId == myID {
                Button {
                    deleting = item
                } label: {
                    Image(systemName: "trash")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("删除 " + item.recordedOn + " 的体重记录")
            } else {
                Color.clear
                    .frame(width: 44, height: 1)
            }
        }
        .padding(.vertical, 8)
        // 行间细分隔线；第一行上面不再画线（与卡片标题距离更自然）
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .opacity(model.descendingHistory.first?.id == item.id ? 0 : 1)
        }
    }

    /// "75 kg · 体脂 22%"
    private func historyValue(_ item: WeightItem) -> String {
        var text = Money.compact(item.weightKg) + " kg"
        if let fat = item.bodyFatPct {
            text += " · 体脂 " + Money.compact(fat) + "%"
        }
        return text
    }

    // MARK: - 空态 / 删除确认

    private var emptyState: some View {
        AsyncStateView(kind: .empty, title: "记录第一天的体重开始追踪")
            .cardSurface()
    }
}

// MARK: - 记录卡（独立子视图：按键只重算自己）

@MainActor
private struct WeightRecordCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app

    /// 记录日期下限 1900-01-01：只解析一次
    private static let minRecordDate = LedgerDate.parse("1900-01-01") ?? Date.distantPast

    /// 记录日期可选范围：1900-01-01 … 今天（每次渲染动态解析今天，
    /// 跨午夜驻留页面后仍能选到当天；max 保证时钟漂移时 lower <= upper 不崩溃）
    private var recordDateRange: ClosedRange<Date> {
        let today = LedgerDate.parse(LedgerDate.today()) ?? Date()
        return Self.minRecordDate ... max(Self.minRecordDate, today)
    }

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 10) {
                AmountField("体重（kg）", text: Binding(
                    get: { model.weightDraft },
                    set: { model.weightDraft = String($0.prefix(11)) }
                ), placeholder: "如 75.2")
                DateField("记录日期", date: Binding(
                    get: { model.recordDate },
                    set: { model.recordDate = $0 }
                ), in: recordDateRange)
                if let suggestion = model.healthSuggestion {
                    healthSuggestionPill(suggestion)
                }
                Button {
                    Task { await model.record(app) }
                } label: {
                    HStack(spacing: 8) {
                        if model.isSaving {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Theme.onPrimary)
                        }
                        Text("记下")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.onPrimary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .disabled(model.isSaving || model.weightDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("重记同一天直接覆盖；改日期可补记历史")
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    /// 健康今日体重一键填入胶囊（体重数值随隐私模式打码）
    private func healthSuggestionPill(_ suggestion: HealthWeightSample) -> some View {
        Button {
            model.weightDraft = Money.compact(suggestion.weightKg)
            model.healthSuggestion = nil
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "heart.fill")
                    .font(.caption2)
                    .foregroundStyle(Theme.primary)
                Text("Apple 健康今日 " + Money.compact(suggestion.weightKg) + " kg · 填入")
                    .privacyRedacted()
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Theme.primarySoft))
            // 胶囊外观不变，命中区扩到 44pt
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 身体档案卡（独立子视图：档案表单按键只重算自己）

@MainActor
private struct WeightProfileCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var myID: Int {
        app.session.user?.id ?? 0
    }

    private var myProfile: BodyProfile? {
        model.profiles.first(where: { $0.memberId == myID })
    }

    var body: some View {
        PanelCard {
            DisclosureGroup(isExpanded: Binding(
                get: { model.profileOpen },
                set: {
                    model.profileOpen = $0
                    model.profileTouched = true
                }
            )) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("体脂率按身高·性别·年龄估算（Deurenberg 公式），每次记体重自动计算")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    profileFields
                    if !model.profileError.isEmpty {
                        Text(model.profileError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("修改档案后，历史记录会按新档案重新计算体脂率。")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 10)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "ruler")
                        .font(.subheadline)
                        .foregroundStyle(Theme.primary)
                    Text("身体档案")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text(profileSummary)
                        .font(.caption)
                        .foregroundStyle(myProfile == nil ? Theme.primary : Theme.textMuted)
                        .lineLimit(1)
                }
            }
        }
    }

    private var profileSummary: String {
        if let profile = myProfile {
            return "\(String(profile.heightCm))cm · " + (profile.gender == "MALE" ? "男" : "女") + " · \(String(profile.age)) 岁"
        }
        return "去设置，解锁体脂率"
    }

    @ViewBuilder
    private var profileFields: some View {
        let heightField = VStack(alignment: .leading, spacing: 5) {
            Text("身高（cm）")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("178", text: Binding(
                get: { model.heightDraft },
                set: { model.heightDraft = String($0.prefix(3)) }
            ))
            .font(.body)
            .monospacedDigit()
            .keyboardType(.numberPad)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .accessibilityLabel("身高（厘米）")
        }
        let genderField = VStack(alignment: .leading, spacing: 5) {
            Text("性别")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Picker("性别", selection: Binding(
                get: { model.gender },
                set: { model.gender = $0 }
            )) {
                Text("男").tag("MALE")
                Text("女").tag("FEMALE")
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("性别")
        }
        let ageField = VStack(alignment: .leading, spacing: 5) {
            Text("年龄（岁）")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("34", text: Binding(
                get: { model.ageDraft },
                set: { model.ageDraft = String($0.prefix(3)) }
            ))
            .font(.body)
            .monospacedDigit()
            .keyboardType(.numberPad)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .accessibilityLabel("年龄（岁）")
        }
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                heightField
                ageField
                genderField
                saveProfileButton
            }
        } else {
            // 数值输入并排一行；性别整行分段控件，三个字段高度对齐不再参差
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    heightField
                    ageField
                }
                genderField
                saveProfileButton
            }
        }
    }

    private var saveProfileButton: some View {
        Button {
            Task { await model.saveProfile(app) }
        } label: {
            HStack(spacing: 8) {
                if model.isProfileSaving {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                }
                Text(myProfile == nil ? "保存" : "更新")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.onPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(model.isProfileSaving)
    }
}

// MARK: - Apple 健康同步卡（独立子视图：开关与导入按键只重算自己）

@MainActor
private struct WeightHealthSyncCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        PanelCard(title: "Apple 健康", caption: "与「健康」App 互通体重", systemImage: "heart") {
            VStack(alignment: .leading, spacing: 10) {
                if HealthWeightService.isAvailable() {
                    Toggle("同步「健康」体重", isOn: Binding(
                        get: { app.settings.healthKitSyncEnabled },
                        set: { enabled in
                            Task { await model.setHealthSyncEnabled(enabled, app: app) }
                        }
                    ))
                    .disabled(model.isRequestingHealthAuth)
                    if app.settings.healthKitSyncEnabled {
                        Toggle("记体重时自动写入「健康」", isOn: Binding(
                            get: { app.settings.healthKitAutoWriteEnabled },
                            set: { model.setHealthAutoWriteEnabled($0, app: app) }
                        ))
                        syncButton
                        footerNotes
                    }
                } else {
                    Text("此设备无法使用 Apple 健康。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                }
                if !model.healthError.isEmpty {
                    Text(model.healthError)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.healthErrorKind == .permissionDenied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        } label: {
                            Label("前往系统设置", systemImage: "gearshape")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.refreshHealthPermissionStatus(app) }
            }
        }
    }

    private var syncButton: some View {
        Button {
            Task { await model.importFromHealth(app) }
        } label: {
            HStack(spacing: 8) {
                if model.isHealthSyncing {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                }
                Text("从「健康」同步近 30 天")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.onPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(model.isHealthSyncing)
    }

    private var footerNotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let last = app.settings.healthKitLastSyncAt {
                Text("上次同步：" + LedgerDate.shortStamp(last))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
            }
            Text("Apple 健康不向第三方公开读取授权状态；若未读到数据，请在「健康」App → 共享 → 小家账本 中开启读取权限。")
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
