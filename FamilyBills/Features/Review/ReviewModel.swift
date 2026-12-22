import SwiftUI

// 月度复盘状态机（拆离自 ReviewView.swift）：
// 1. 并发拉取 review 与 healthCheck，下拉刷新 / 领域变更支持强制刷新体检数据；
// 2. 隔离 isRegenerating（AI 摘要耗时 10~30s）与外部 revision 变更，避免中途打断丢弃 AI 生成结果。

@MainActor
@Observable
final class ReviewModel {
    var month: String
    private(set) var data: ReviewData?
    /// 已成功加载的月份；与 month 不一致时 current 返回 nil（切月即重载）
    private(set) var loadedMonth = ""
    private(set) var summaryMeta = ""
    private(set) var isLoading = false
    private(set) var isRegenerating = false
    private(set) var loadError = ""
    private(set) var health: HealthReport?
    private(set) var healthError = ""
    var successTick = 0
    var errorTick = 0
    private(set) var hasAttemptedLoad = false
    /// 体检请求在途：被取消（快速切月 / 刷新）时视图据此区分「还在算」与「没算出来」，不再永久骨架
    private(set) var isLoadingHealth = false

    @ObservationIgnored private var gate = GenerationGate()
    @ObservationIgnored private var healthGate = GenerationGate()
    @ObservationIgnored private var regenerateTask: Task<Void, Never>?
    /// AI 摘要生成期间若收到外部领域变更，暂存标志待生成完毕后再静默补刷，避免打断 AI 请求
    @ObservationIgnored private var pendingReloadAfterRegenerate = false

    init(initialMonth: String?) {
        let current = LedgerDate.currentMonth()
        if let initialMonth, LedgerDate.isValidMonth(initialMonth), initialMonth <= current {
            month = initialMonth
        } else {
            month = current
        }
    }

    var current: ReviewData? {
        loadedMonth == month ? data : nil
    }

    var isPending: Bool {
        (!hasAttemptedLoad || isLoading) && current == nil
    }

    // MARK: - 加载

    /// 外部领域变更或下拉刷新触发：AI 重新生成期间延迟执行，不覆盖正在进行的模型请求
    func reloadOnDataChange(_ app: AppModel) async {
        if isRegenerating {
            pendingReloadAfterRegenerate = true
            return
        }
        await load(app, regenerate: false, forceHealth: true)
    }

    func startRegenerate(_ app: AppModel) {
        guard !isRegenerating else { return }
        regenerateTask?.cancel()
        regenerateTask = Task { [weak self] in
            guard let self else { return }
            await self.load(app, regenerate: true)
        }
    }

    func cancelRegenerate() {
        regenerateTask?.cancel()
        regenerateTask = nil
    }

    func load(_ app: AppModel, regenerate: Bool, forceHealth: Bool = false) async {
        let targetMonth = month
        if regenerate {
            isRegenerating = true
        } else {
            cancelRegenerate()
            isLoading = true
            loadError = ""
            isRegenerating = false
            pendingReloadAfterRegenerate = false
        }
        let request = gate.next()
        defer {
            if gate.isCurrent(request) {
                isLoading = false
                isRegenerating = false
                if !Task.isCancelled {
                    hasAttemptedLoad = true
                }
            }
        }
        do {
            let reviewTask = Task {
                try await app.services.statistics.review(
                    year: LedgerDate.year(of: targetMonth),
                    month: LedgerDate.monthNumber(of: targetMonth),
                    regenerate: regenerate
                )
            }
            let healthTask: Task<Void, Never>?
            if forceHealth || health == nil {
                healthTask = Task { await self.loadHealth(app, force: forceHealth) }
            } else {
                healthTask = nil
            }
            // 取消传播：重新生成是 10~60s 的长请求，切月 / 关页时父任务一取消就立刻停，不再等它跑完
            try await withTaskCancellationHandler {
                let next = try await reviewTask.value
                guard gate.isCurrent(request) else { return }
                data = next
                loadedMonth = targetMonth
                summaryMeta = Self.summaryMetaText(for: next)
                if regenerate {
                    if next.summary != nil {
                        successTick += 1
                        app.toast.success("摘要已重新生成")
                    } else {
                        errorTick += 1
                        app.toast.show(next.summaryError ?? "摘要生成失败，请稍后重试")
                    }
                }
                if let healthTask {
                    await healthTask.value
                }
            } onCancel: {
                reviewTask.cancel()
                healthTask?.cancel()
            }
        } catch {
            guard gate.isCurrent(request) else { return }
            if loadedMonth != targetMonth {
                summaryMeta = ""
            }
            if (error as? APIError)?.isCancelled == true { return }
            if regenerate {
                errorTick += 1
                app.toast.show(APIError.message(error))
            } else {
                loadError = APIError.message(error)
            }
        }
        // 生成期间外部数据变了：无论本轮成功或失败（除被取消 / 被更新请求取代），都补一次普通刷新，
        // 暂存标志必须消费掉，不然一直挂着
        if regenerate, pendingReloadAfterRegenerate, gate.isCurrent(request), !Task.isCancelled {
            pendingReloadAfterRegenerate = false
            isRegenerating = false
            await load(app, regenerate: false, forceHealth: true)
        }
    }

    private func loadHealth(_ app: AppModel, force: Bool) async {
        if !force, health != nil { return }
        let token = healthGate.next()
        isLoadingHealth = true
        healthError = ""
        defer {
            if healthGate.isCurrent(token) {
                isLoadingHealth = false
            }
        }
        do {
            let report = try await app.services.statistics.healthCheck()
            guard healthGate.isCurrent(token) else { return }
            health = report
        } catch {
            guard healthGate.isCurrent(token) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            healthError = APIError.message(error)
        }
    }

    /// 体检失败后的手动重试入口
    func retryHealth(_ app: AppModel) async {
        await loadHealth(app, force: true)
    }

    // MARK: - 摘要元信息

    private static func summaryMetaText(for data: ReviewData) -> String {
        guard let generatedAt = data.summaryGeneratedAt else { return "" }
        var parts = ["生成于 " + localStamp(generatedAt)]
        if data.summaryCached {
            parts.append("已缓存")
        }
        if data.summaryStale {
            parts.append("账目有更新，点「重新生成」刷新")
        }
        return parts.joined(separator: " · ")
    }

    private static func localStamp(_ date: Date) -> String {
        let parts = LedgerDate.shanghaiCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        func two(_ value: Int?) -> String {
            let number = value ?? 0
            return number >= 10 ? String(number) : "0" + String(number)
        }
        let year = String(parts.year ?? 0)
        return year + "-" + two(parts.month) + "-" + two(parts.day)
            + " " + two(parts.hour) + ":" + two(parts.minute)
    }

    var statementStatusLabel: String {
        switch current?.statementStatus {
        case APIConstants.statementClosed:
            return "该月已对清"
        case APIConstants.statementOpen:
            return "对账单确认中"
        default:
            return "当月还没有对账单"
        }
    }

    var regenerateButtonTitle: String {
        if isRegenerating { return "生成中…" }
        return current?.summary != nil ? "重新生成" : "生成摘要"
    }
}
