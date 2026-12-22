import SwiftUI

// 年度报告数据模型与状态机（拆离自 ReportView.swift）：
// 引入 GenerationGate 防止并发重入覆写；load 与 prepareStatements 并发执行并传播取消；
// 关闭分享页时统一清理 temporaryDirectory 中的 PNG 临时文件。

/// 分享卡就绪后的本地 Sheet 数据（文件名 + 临时目录 URL）
struct ReportShareFile: Identifiable {
    let fileName: String
    let url: URL

    var id: String { fileName }
}

/// 月度节奏的单根柱（12 个月补零后的展示数据）
struct ReportMonthBar: Identifiable {
    let month: Int
    let expense: Decimal

    var id: Int { month }
}

/// 「较去年」对比数据（去年无收支数据时不产出）
struct ReportYearDeltas {
    let expensePct: Int?
    let incomePct: Int?
    let balanceDelta: Decimal
}

/// 年度对账网格的单格（该月无对账单 → row = nil）
struct ReportStatementCell: Identifiable {
    let month: Int
    let row: StatementRow?

    var id: Int { month }

    var isClosed: Bool {
        row?.status == APIConstants.statementClosed
    }

    var confirmedText: String? {
        guard let row else { return nil }
        return String(row.confirmedCount) + "/" + String(row.memberCount)
    }
}

/// 年报页三张数字卡的数据
struct ReportTotalCard: Identifiable {
    let label: String
    let value: Decimal
    let color: Color

    var id: String { label }
}

/// 对比 chip 的方向语义：positive = 对家庭有利（收入色）、negative = 不利（危险色）、neutral = 持平。
enum ChipDirection: Hashable {
    case positive
    case negative
    case neutral
}

/// 「较去年」对比 chip（文本 + 方向）
struct ReportDeltaChip: Identifiable {
    let text: String
    let direction: ChipDirection

    var id: String { text }
}

/// TOP5 行（序号 + 分类）
struct ReportRankRow: Identifiable {
    let index: Int
    let category: ReportData.TopCategory

    /// 同名分类可并存：拼上序号保证 id 唯一，避免 ForEach 复用错行
    var id: String { category.name + "#" + String(index) }
}

/// 成员贡献行（序号 + 成员）
struct ReportMemberRow: Identifiable {
    let index: Int
    let member: ReportData.MemberSummary

    /// 成员可重名：拼上序号保证 id 唯一
    var id: String { member.nickname + "#" + String(index) }
}

@MainActor
@Observable
final class ReportModel {
    let year: Int
    private(set) var data: ReportData?
    /// 去年数据（失败忽略，仅用于对比条）
    private(set) var previous: ReportData?
    private(set) var isLoading = false
    private(set) var loadError = ""
    private(set) var statementsEnabled = false
    private(set) var statements: [StatementRow] = []
    private(set) var isSharing = false
    private(set) var hasAttemptedLoad = false
    /// 分享成功计数（驱动触感反馈）
    var shareTick = 0
    var sharedFile: ReportShareFile?

    // —— 派生缓存 ——
    private(set) var monthBars: [ReportMonthBar] = []
    private(set) var maxMonthExpense: Decimal = 1
    private(set) var topMonth: ReportMonthBar?
    private(set) var yearStatementCells: [ReportStatementCell] = []

    @ObservationIgnored private var loadGate = GenerationGate()
    @ObservationIgnored private var statementGate = GenerationGate()
    /// 在途分享长图渲染任务：页面退出时取消并清理产物
    @ObservationIgnored private var shareTask: Task<Void, Never>?

    init(year: Int) {
        // 下界 1900 与统计页翻页下界一致：来自统计页的有效 1900…1999 年份不再被静默改写成当前年；
        // 越界年份（极端时钟 / 外部传参）收敛到最近的合法边界
        let lower = 1900
        let upper = max(lower, LedgerDate.currentYear())
        self.year = min(max(year, lower), upper)
    }

    /// 并发加载年度报告与月度对账状态（父任务取消时两路立刻取消，不再等各自跑完）
    func loadAll(_ app: AppModel) async {
        let reportTask = Task { await load(app) }
        let statementsTask = Task { await prepareStatements(app) }
        await withTaskCancellationHandler {
            await reportTask.value
            await statementsTask.value
        } onCancel: {
            reportTask.cancel()
            statementsTask.cancel()
        }
    }

    func load(_ app: AppModel) async {
        let token = loadGate.next()
        isLoading = true
        loadError = ""
        defer {
            if loadGate.isCurrent(token) {
                isLoading = false
                if !Task.isCancelled {
                    hasAttemptedLoad = true
                }
            }
        }
        do {
            let currentTask = Task { try await app.services.statistics.report(year: year) }
            let lastTask = Task { try await app.services.statistics.report(year: year - 1) }
            // 取消传播：父任务被取消时今年 / 去年两路请求立刻停
            let outcomes = try await withTaskCancellationHandler {
                let current = try await currentTask.value
                let last = try? await lastTask.value
                return (current, last)
            } onCancel: {
                currentTask.cancel()
                lastTask.cancel()
            }
            guard loadGate.isCurrent(token) else { return }
            data = outcomes.0
            previous = outcomes.1
            rebuildDerived()
        } catch {
            guard loadGate.isCurrent(token) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
        }
    }

    /// 月度对账时间线：仅 features.statement.read 开启时拉取，过滤出本年 12 个月
    func prepareStatements(_ app: AppModel) async {
        let token = statementGate.next()
        if let features = try? await app.features.get() {
            guard statementGate.isCurrent(token) else { return }
            statementsEnabled = features.statement.read
        }
        guard statementsEnabled else { return }
        let rows = (try? await app.services.statements.list()) ?? []
        guard statementGate.isCurrent(token) else { return }
        // 带上「-」后缀再前缀匹配：杜绝 yearMonth 日期串误匹配同年号前缀的极端情况
        statements = rows.filter { $0.yearMonth.hasPrefix(String(year) + "-") }
        rebuildDerived()
    }

    /// 视图分享入口：包一层可取消的 Task（页面 onDisappear 时取消）
    func startShare(_ app: AppModel) {
        shareTask = Task { await share(app) }
    }

    /// 渲染分享长图 → PNG 写临时目录 → 本地 Sheet 分享
    func share(_ app: AppModel) async {
        guard let report = data, !isSharing else { return }
        isSharing = true
        defer {
            isSharing = false
            shareTask = nil
        }
        let url = await ReportCardRenderer.render(report: report, year: year)
        if Task.isCancelled {
            // 页面已退出：刚生成的 PNG 立即删掉，不在临时目录残留
            StorageProtection.removeTemporaryFile(url)
            return
        }
        if let url {
            if let oldURL = sharedFile?.url, oldURL != url {
                StorageProtection.removeTemporaryFile(oldURL)
            }
            sharedFile = ReportShareFile(fileName: "小家账本_\(String(year))年度账单.png", url: url)
            shareTick += 1
        } else {
            app.toast.show("当前设备无法生成图片")
        }
    }

    /// 页面退出：取消在途渲染，并把已生成未分享的 PNG 一并清理
    func cancelShare() {
        shareTask?.cancel()
        closeSharedFile()
    }

    /// 分享弹层关闭时清理临时 PNG 文件，避免 tmp 残留
    func closeSharedFile() {
        StorageProtection.removeTemporaryFile(sharedFile?.url)
        sharedFile = nil
    }

    // MARK: - 派生数据

    var isCurrentYear: Bool {
        year == LedgerDate.currentYear()
    }

    var currentMonthNumber: Int {
        LedgerDate.monthNumber(of: LedgerDate.currentMonth())
    }

    private func rebuildDerived() {
        var byMonth: [Int: ReportData.MonthExpense] = [:]
        for item in data?.months ?? [] {
            byMonth[item.month] = item
        }
        let bars = (1...12).map { month in
            ReportMonthBar(month: month, expense: byMonth[month]?.expense ?? 0)
        }
        monthBars = bars
        let rawPeak = bars.map(\.expense).max() ?? 0
        maxMonthExpense = rawPeak
        topMonth = rawPeak > 0 ? bars.first(where: { $0.expense == rawPeak }) : nil

        var rowByMonth: [Int: StatementRow] = [:]
        for row in statements {
            rowByMonth[Int(row.yearMonth.suffix(2)) ?? 0] = row
        }
        yearStatementCells = (1...12).map { month in
            ReportStatementCell(month: month, row: rowByMonth[month])
        }
    }

    var yearDeltas: ReportYearDeltas? {
        guard let last = previous, let now = data,
              !(last.totals.expense <= 0 && last.totals.income <= 0) else { return nil }
        func pct(_ nowValue: Decimal, _ lastValue: Decimal) -> Int? {
            guard lastValue > 0 else { return nil }
            return ((nowValue - lastValue) / lastValue * 100).rounded(toPlaces: 0).intValue
        }
        return ReportYearDeltas(
            expensePct: pct(now.totals.expense, last.totals.expense),
            incomePct: pct(now.totals.income, last.totals.income),
            balanceDelta: now.totals.balance - last.totals.balance
        )
    }
}
