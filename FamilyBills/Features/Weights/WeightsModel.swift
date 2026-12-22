import SwiftUI

// 任务 B7 · 体重记录模型与图表数据结构（移植 Web 端 components/WeightManager.vue）
// 家庭共享、每人每天一条（同日重记覆盖）、趋势双线（配方 b：x = 去重日期序号）。
// 体脂率由服务端按身体档案（Deurenberg 公式）在每次记体重时计算。

/// 趋势图的单点（x = 去重日期列表里的序号；同时保留当日原始数值与体脂，点选 O(1) 读取）
struct WeightChartPoint: Hashable {
    let index: Int
    let date: String
    let value: Double
    let weightKg: Decimal
    let bodyFatPct: Decimal?
    let deltaFromPrevious: Decimal?
}

/// 图表渲染用的预计算系列（Chart 闭包内零 if / 零过滤）
struct WeightDisplaySeries: Identifiable {
    let series: WeightSeries
    let dotPoints: [WeightChartPoint]

    var id: Int { series.id }
}

/// 选中某日时的单条成员读数
struct WeightPointReadout: Identifiable {
    let memberID: Int
    let nickname: String
    let color: Color
    let point: WeightChartPoint

    var id: Int { memberID }
}

/// 一位成员的折线
struct WeightSeries: Identifiable {
    let memberID: Int
    let nickname: String
    let color: Color
    let points: [WeightChartPoint]

    var id: Int { memberID }
}

/// 关键指标里一位成员的摘要
struct WeightMemberSummary: Identifiable {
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
struct FatBand: Hashable {
    let label: String
    let color: Color
}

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
    var importProgress: (done: Int, total: Int)?
    var healthError = ""
    var healthErrorKind: HealthWeightErrorKind?
    private(set) var isRequestingHealthAuth = false

    // —— 触感反馈计数（记录 / 删除 / 档案保存成功与失败）——
    var successTick = 0
    var errorTick = 0

    // —— 派生缓存：applyResponse 里一次性算好，body 渲染 / 按键零排序零映射 ——
    /// 关键指标摘要（按家庭成员顺序）
    private(set) var memberSummaries: [WeightMemberSummary] = []
    /// 全部记录去重后的升序日期（图表 x 轴）
    private(set) var dedupedDates: [String] = []
    /// 每位成员一条折线的图表系列（点值已转 Double，绘图零转换）
    private(set) var chartSeries: [WeightSeries] = []
    /// 派生图表数据版本号（供趋势图缓存按数据变化精确重算）
    private(set) var chartDataRevision = 0
    /// 明细列表（按日期降序）
    private(set) var descendingHistory: [WeightItem] = []

    /// 使在途请求过期（加载 / 记录 / 删除 / 健康导入间防竞态）
    @ObservationIgnored private var gate = GenerationGate()

    /// 记录按日期升序
    nonisolated private static func sortedAscending(_ list: [WeightItem]) -> [WeightItem] {
        list.sorted { $0.recordedOn < $1.recordedOn }
    }

    /// 从离线缓存同步预填体重记录与身体档案（SWR：进页即显，后台静默刷新）
    @MainActor func hydrateFromCache(_ app: AppModel) {
        guard !hasData, let key = cacheKey(app) else { return }
        guard let cached = app.offlineCache.load(WeightResponse.self, key: key) else { return }
        hasData = true
        offlineSince = nil
        loadError = ""
        applyResponse(cached.data, userID: app.session.user?.id ?? 0,
                      syncProfile: true, members: app.session.members)
    }

    @MainActor func load(_ app: AppModel, forceProfileSync: Bool = false) async {
        let request = gate.next()
        // 同步预填缓存先于首个挂起点执行：首帧就是缓存数据，不闪骨架
        hydrateFromCache(app)
        isLoading = true
        loadError = ""
        defer {
            if gate.isCurrent(request) {
                isLoading = false
                hasAttemptedLoad = true
            }
        }
        let key = cacheKey(app)
        do {
            let data = try await app.services.weights.list()
            guard gate.isCurrent(request) else { return }
            hasData = true
            offlineSince = nil
            applyResponse(data, userID: app.session.user?.id ?? 0,
                          syncProfile: forceProfileSync || !hasSyncedProfileForm,
                          members: app.session.members)
            if let key {
                app.offlineCache.save(data, key: key)
            }
            await refreshHealthSuggestion(app)
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if let key, let cached = app.offlineCache.load(WeightResponse.self, key: key) {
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
        // 先按纯数字格式校验：Decimal(string:) 会把 "7e1" 这类科学计数法也解析成功
        guard Money.isValidAmount(trimmed), let value = Money.parse(trimmed),
              value >= 20, value <= 500 else {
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
        let request = gate.next()
        do {
            let data = try await app.services.weights.record(WeightRecordRequest(
                weightKg: Money.plain(value),
                recordedOn: dateText == today ? nil : dateText))
            guard gate.isCurrent(request) else { return }
            let userID = app.session.user?.id ?? 0
            applyMutation(data, app: app)
            weightDraft = Money.compact(value)
            recordDate = LedgerDate.parse(today) ?? Date()
            // 每次记录后立即反馈体脂率（有档案才有）——按刚存的这条记录取：
            // 补记历史日期时「最新一条」可能是别的日期，体脂率会张冠李戴
            let mine = WeightsModel.sortedAscending(data.items)
                .last(where: { $0.memberId == userID && $0.recordedOn == dateText })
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
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    /// 删除本人的一条记录；开启健康同步且为本人记录时联动删除本 App 写入 Apple 健康的同日样本
    @MainActor func deleteRecord(_ app: AppModel, _ item: WeightItem) async {
        guard !isSaving, !isHealthSyncing else { return }
        isSaving = true
        defer { isSaving = false }
        let request = gate.next()
        do {
            let data = try await app.services.weights.delete(id: item.id)
            guard gate.isCurrent(request) else { return }
            let userID = app.session.user?.id ?? 0
            applyMutation(data, app: app)
            if app.settings.healthKitSyncEnabled && item.memberId == userID {
                await HealthWeightService.deleteWeight(recordedOn: item.recordedOn)
            }
            app.toast.success("已删除")
            successTick += 1
            // 删掉今日记录后健康建议可能重新成立
            await refreshHealthSuggestion(app)
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }

    /// 身体档案（身高 80–250 / 年龄 10–100，仅本人）保存后重载（历史体脂率按新档案重算）。
    /// 与记录 / 健康导入互斥：saveProfile 收尾的 load() 会涨代数，穿插进行会把
    /// 在途导入 / 记录的在途请求判过期，导入被截停、写入健康被跳过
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
        guard !isProfileSaving, !isSaving, !isHealthSyncing else { return }
        isProfileSaving = true
        profileError = ""
        defer { isProfileSaving = false }
        do {
            try await app.services.weights.saveProfile(
                BodyProfileRequest(heightCm: height, gender: gender, age: age))
            app.dataChanged(domains: .weights)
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

    /// 「从健康同步近 30 天」：读取 → 规划 → 逐日上传（只补空缺日）→ 末尾一次性应用最新响应并写缓存。
    /// 先强制刷新到在线数据再规划：拿离线旧缓存判断「空缺日」会把服务端已有记录再传一遍。
    /// isHealthSyncing 在刷新前就置位（含 defer 复位）：刷新期间 record / saveProfile 等互斥操作
    /// 也能被拦下，且刷新失败（无缓存 + 报错）同样要走出错提示而不是继续导入
    @MainActor func importFromHealth(_ app: AppModel) async {
        guard !isHealthSyncing, !isSaving, !isProfileSaving else { return }
        isHealthSyncing = true
        importProgress = nil
        defer {
            isHealthSyncing = false
            importProgress = nil
        }
        if offlineSince != nil || isLoading || !loadError.isEmpty {
            await load(app)
        }
        guard offlineSince == nil, loadError.isEmpty else {
            // 强刷后仍在离线降级 / 无缓存失败：不导入，避免按旧缓存误判空缺日覆盖服务端记录
            if !loadError.isEmpty {
                healthError = "账本数据还没加载出来（" + loadError + "），联网后再从健康导入"
            } else {
                healthError = "当前展示的是离线数据，联网后再从健康导入"
            }
            healthErrorKind = .other
            errorTick += 1
            return
        }
        let request = gate.next()
        do {
            let samples = try await HealthWeightService.fetchRecentWeights(days: 30)
            guard gate.isCurrent(request) else { return }
            let userID = app.session.user?.id ?? 0
            let today = LedgerDate.today()
            let pending = HealthWeightService.planImport(samples: samples, existing: items, userID: userID)
            if !pending.isEmpty {
                importProgress = (done: 0, total: pending.count)
            }
            var imported = 0
            var failedCount = 0
            var lastFailureMessage = ""
            var abortedMessage = ""
            var latestResponse: WeightResponse?

            for (index, sample) in pending.enumerated() {
                guard gate.isCurrent(request) else { return }
                do {
                    let data = try await app.services.weights.record(WeightRecordRequest(
                        weightKg: Money.plain(sample.weightKg),
                        recordedOn: sample.recordedOn == today ? nil : sample.recordedOn))
                    guard gate.isCurrent(request) else { return }
                    latestResponse = data
                    imported += 1
                } catch {
                    guard gate.isCurrent(request) else { return }
                    if let apiError = error as? APIError {
                        if apiError.isCancelled { return }
                        if apiError.isNetworkError || apiError.isUnauthorized {
                            abortedMessage = apiError.message
                            break
                        }
                    }
                    failedCount += 1
                    lastFailureMessage = APIError.message(error)
                }
                importProgress = (done: index + 1, total: pending.count)
            }

            guard gate.isCurrent(request) else { return }
            if let latestResponse {
                applyMutation(latestResponse, app: app)
            }

            if !abortedMessage.isEmpty {
                healthError = abortedMessage
                healthErrorKind = .other
                errorTick += 1
            } else if failedCount > 0 {
                healthError = "有 \(String(failedCount)) 条记录导入失败：\(lastFailureMessage)"
                healthErrorKind = .other
                errorTick += 1
            } else {
                app.settings.healthKitLastSyncAt = Date()
                healthError = ""
                healthErrorKind = nil
            }

            if imported > 0 {
                app.toast.success("已从健康导入 " + String(imported) + " 条记录")
                successTick += 1
            } else if abortedMessage.isEmpty && failedCount == 0 {
                app.toast.show("近 30 天暂无新的健康体重记录")
            }
            await refreshHealthSuggestion(app)
        } catch {
            guard gate.isCurrent(request) else { return }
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

    /// 离线缓存键 weights:<familyId>（未加入家庭时为 nil）
    private func cacheKey(_ app: AppModel) -> String? {
        guard let familyId = app.session.family?.id else { return nil }
        return "weights:\(String(familyId))"
    }

    /// 记录 / 删除 / 健康导入成功后：应用服务端返回的全量最新数据、落缓存并广播领域变更
    private func applyMutation(_ data: WeightResponse, app: AppModel) {
        hasData = true
        offlineSince = nil
        applyResponse(data, userID: app.session.user?.id ?? 0,
                      syncProfile: false, members: app.session.members)
        app.dataChanged(domains: .weights)
        if let key = cacheKey(app) {
            app.offlineCache.save(data, key: key)
        }
    }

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
        // 按成员分组的升序记录：关键指标与折线共用，只分组一次
        let recordsByMember = Dictionary(grouping: sorted, by: \.memberId)

        // 去重升序日期（x 轴）
        var seenDates = Set<String>()
        var dates: [String] = []
        for item in sorted where !seenDates.contains(item.recordedOn) {
            seenDates.insert(item.recordedOn)
            dates.append(item.recordedOn)
        }
        dedupedDates = dates

        // 成员名单兜底：记录里的 memberId 不在 session.members（成员接口滞后 / 已被移出家庭）
        // 时，用记录自带的 (memberId, nickname) 补一条占位成员——否则这条记录的曲线与摘要直接消失，
        // 明细也只剩一条「查无此人」的孤行
        var effectiveMembers = members
        var knownIDs = Set(members.map(\.id))
        for (memberId, records) in recordsByMember where !knownIDs.contains(memberId) {
            let nickname = records.first(where: { !$0.nickname.isEmpty })?.nickname
                ?? "成员 " + String(memberId)
            effectiveMembers.append(Member(id: memberId, username: "", nickname: nickname))
            knownIDs.insert(memberId)
        }

        // 关键指标摘要：每位有记录的成员 → 起始 / 当前 / 变化 / 最新体脂率
        memberSummaries = effectiveMembers.compactMap { member -> WeightMemberSummary? in
            guard let records = recordsByMember[member.id],
                  let first = records.first, let last = records.last else { return nil }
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
        chartSeries = effectiveMembers.enumerated().compactMap { index, member -> WeightSeries? in
            guard let records = recordsByMember[member.id], !records.isEmpty else { return nil }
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
        chartDataRevision += 1

        // 明细：按日期降序；同一天内按 id 降序（后写入的 id 更大、排前面），排序稳定可复现
        descendingHistory = items.sorted { lhs, rhs in
            if lhs.recordedOn != rhs.recordedOn {
                return lhs.recordedOn > rhs.recordedOn
            }
            return lhs.id > rhs.id
        }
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
