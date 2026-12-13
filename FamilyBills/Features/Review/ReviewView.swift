import SwiftUI

// 任务 B5 · 月度复盘（移植 Web 端 views/ReviewView.vue）
// 一页聚合收支汇总 / 预算 / AI 月报摘要 / 分类异动 / 储蓄目标 / 对账闭环 / 财务体检。
// 数据来自 GET /review 单端点；浏览只读不打模型，只有「生成摘要 / 重新生成」走 regenerate=true。

@MainActor
@Observable
final class ReviewModel {
    var month: String
    private(set) var data: ReviewData?
    /// 已成功加载的月份；与 month 不一致时 current 返回 nil（切月即重载）
    private(set) var loadedMonth = ""
    /// 「生成于 … · 已缓存 · …」元信息缓存（数据到达时拼好一次，渲染不再分配 DateFormatter）
    private(set) var summaryMeta = ""
    private(set) var isLoading = false
    private(set) var isRegenerating = false
    private(set) var loadError = ""
    private(set) var health: HealthReport?
    private(set) var healthError = ""
    var successTick = 0
    var errorTick = 0

    @ObservationIgnored private var generation = 0
    /// 首次加载已发起：isPending 借它覆盖「进场第一帧」，避免骨架与空态之间的空白闪帧
    @ObservationIgnored private var hasAttemptedLoad = false

    init(initialMonth: String?) {
        let current = LedgerDate.currentMonth()
        // 深链带入的月份：合法且不超过当月才采用，否则回当月（同 Web 端 period 初始化）
        if let initialMonth, LedgerDate.isValidMonth(initialMonth), initialMonth <= current {
            month = initialMonth
        } else {
            month = current
        }
    }

    /// 同 Web 端 current：仅当已加载月份仍是当前选择时返回数据
    var current: ReviewData? {
        loadedMonth == month ? data : nil
    }

    var isPending: Bool {
        (!hasAttemptedLoad || isLoading) && current == nil
    }

    // MARK: - 加载

    func load(_ app: AppModel, regenerate: Bool) async {
        hasAttemptedLoad = true
        if regenerate {
            isRegenerating = true
        } else {
            isLoading = true
            loadError = ""
            // 切月进场复位「生成中」，避免被中止的生成请求把按钮永久卡住（同 Web 端 r6 P1-5）
            isRegenerating = false
        }
        generation += 1
        let request = generation
        defer {
            // 过期请求不再回落加载态，避免把新请求的转圈瞬间扑灭
            if request == generation {
                isLoading = false
                isRegenerating = false
            }
        }
        do {
            let next = try await app.services.statistics.review(
                year: LedgerDate.year(of: month),
                month: LedgerDate.monthNumber(of: month),
                regenerate: regenerate
            )
            guard request == generation else { return }
            data = next
            loadedMonth = month
            summaryMeta = Self.summaryMetaText(for: next)
            // regenerate 是唯一会打模型的路径：失败时后端仍 200（summary = nil + summaryError），不能误报成功
            if regenerate {
                if next.summary != nil {
                    successTick += 1
                    app.toast.success("摘要已重新生成")
                } else {
                    errorTick += 1
                    app.toast.show(next.summaryError ?? "摘要生成失败，请稍后重试")
                }
            }
            // 财务体检：首次拿到数据后请求一次，切月复用（同 Web 端 watch(current)）
            await loadHealthIfNeeded(app)
        } catch {
            guard request == generation else { return }
            // 失败 / 取消时：切了月的场景把元信息清空（同旧 current == nil 时的空串口径）
            if loadedMonth != month {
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
    }

    private func loadHealthIfNeeded(_ app: AppModel) async {
        guard health == nil else { return }
        healthError = ""
        do {
            health = try await app.services.statistics.healthCheck()
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            healthError = APIError.message(error)
        }
    }

    /// 体检失败后的手动重试入口
    func retryHealth(_ app: AppModel) async {
        await loadHealthIfNeeded(app)
    }

    // MARK: - 摘要元信息

    /// 「生成于 yyyy-MM-dd HH:mm · 已缓存 · 账目有更新，点「重新生成」刷新」（数据到达时拼好缓存）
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

    /// 设备本地时区 "yyyy-MM-dd HH:mm"（后端给 UTC Instant，展示前转本地，同 Web 端 r5 P2-6）。
    /// Calendar.dateComponents 手工拼位，body 渲染零 DateFormatter 分配
    private static func localStamp(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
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
        case "CLOSED":
            return "该月已对清"
        case "OPEN":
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

@MainActor
struct ReviewView: View {
    @Environment(AppModel.self) private var app
    @State private var model: ReviewModel

    init(initialMonth: String?) {
        _model = State(initialValue: ReviewModel(initialMonth: initialMonth))
    }

    var body: some View {
        @Bindable var model = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if model.isPending {
                    skeleton
                } else if !model.loadError.isEmpty && model.current == nil {
                    AsyncStateView(kind: .error, title: "复盘没加载出来", message: model.loadError,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.load(app, regenerate: false) } })
                } else if let data = model.current {
                    summarySection(data)
                    summaryPanel(data)
                    moversPanel(data)
                    if !data.goals.isEmpty {
                        goalsPanel(data)
                    }
                    statementPanel
                    healthPanel
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .navigationTitle("月度复盘")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                MonthPicker(month: $model.month, allowFuture: false)
            }
        }
        .task(id: model.month) {
            await model.load(app, regenerate: false)
        }
        .refreshable { await model.load(app, regenerate: false) }
        .onChange(of: app.revision) { _, _ in
            // 账目在他处变动（记一笔 / 改账）后复盘数字自动跟上；AI 摘要仍只走手动重新生成
            Task { await model.load(app, regenerate: false) }
        }
        .contentMargins(.bottom, 96, for: .scrollContent)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
    }

    // MARK: - 骨架

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .fill(Theme.subtleBackground)
                .frame(height: 132)
            SkeletonListView(rows: 6)
                .cardSurface()
        }
    }

    // MARK: - 汇总 + 预算

    private func summarySection(_ data: ReviewData) -> some View {
        let totals = data.statistics.totals
        return VStack(alignment: .leading, spacing: 12) {
            SummaryCards(totals: toSummaryTotals(totals),
                         expenseLabel: Beneficiary.label(APIConstants.beneficiaryHome, members: app.session.members) + "支出")
            if let budget = data.budget, let total = budget.total, total > 0 {
                BudgetBar(budget: total,
                          spent: max(totals.expense - (totals.refundIncome ?? 0), 0),
                          carry: budget.carryIn)
            }
        }
    }

    /// ReviewData.ReviewTotals → 资金流口径的 Totals（SummaryCards 的入参）
    private func toSummaryTotals(_ totals: ReviewData.ReviewTotals) -> Totals {
        Totals(income: totals.income, expense: totals.expense, balance: totals.balance,
               count: totals.count, ordinaryIncome: nil, refundIncome: totals.refundIncome,
               discountTotal: nil)
    }

    // MARK: - 月报摘要

    private func summaryPanel(_ data: ReviewData) -> some View {
        PanelCard(title: "月报摘要",
                  caption: model.summaryMeta.isEmpty ? nil : model.summaryMeta,
                  systemImage: "sparkles",
                  action: Button {
                      Task { await model.load(app, regenerate: true) }
                  } label: {
                      // 生成中给转圈反馈；44pt 高度保证面板标题行的触控目标
                      HStack(spacing: 6) {
                          if model.isRegenerating {
                              ProgressView()
                                  .controlSize(.small)
                                  .tint(Theme.primary)
                          }
                          Text(model.regenerateButtonTitle)
                              .font(.footnote.weight(.semibold))
                              .foregroundColor(Theme.primary)
                      }
                      // 标题行空间紧张时不压缩按钮文案：保持完整宽度优先
                      .fixedSize(horizontal: true, vertical: false)
                      .frame(minHeight: 44)
                      .contentShape(Rectangle())
                  }
                  .disabled(model.isRegenerating || model.isPending)) {
            Group {
                if let summary = data.summary {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .privacyRedacted()
                } else if let summaryError = data.summaryError {
                    Text(summaryError + "（其余复盘内容不受影响）")
                        .font(.subheadline)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("点「生成摘要」，AI 会根据本月数据写一段家常复盘。")
                        .font(.subheadline)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - 分类异动（最多 8 条）

    private func moversPanel(_ data: ReviewData) -> some View {
        PanelCard(title: "分类异动", caption: "本月 vs 上月 · 净支出") {
            if data.movers.isEmpty {
                Text("这个月还没有分类数据。")
                    .font(.subheadline)
                    .foregroundColor(Theme.textMuted)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(data.movers.prefix(8).enumerated()), id: \.element.id) { index, mover in
                        if index > 0 {
                            Rectangle()
                                .fill(Theme.borderLight)
                                .frame(height: 1)
                        }
                        moverRow(mover)
                    }
                }
            }
        }
    }

    private func moverRow(_ mover: ReviewData.Mover) -> some View {
        HStack(alignment: .center, spacing: 10) {
            CategoryIconView(name: mover.icon, color: mover.color, size: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 6) {
                    Text(mover.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                        .lineLimit(1)
                    if mover.anomaly {
                        StatusChip("异常", background: Theme.dangerBackground, foreground: Theme.danger)
                    }
                }
                Text("上月 ¥" + Money.format(mover.previous) + " → 本月 ¥" + Money.format(mover.current)).privacyRedacted()
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
            }
            Spacer(minLength: 8)
            Text(moverChangeText(mover))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(moverChangeColor(mover))
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func moverChangeText(_ mover: ReviewData.Mover) -> String {
        if mover.previous <= 0 {
            return "新增"
        }
        return (mover.pct > 0 ? "+" : "") + String(mover.pct) + "%"
    }

    /// up = 危险色、down = 收入色（同 Web 端 up/down 类；「新增」仅在有金额时算 up）
    private func moverChangeColor(_ mover: ReviewData.Mover) -> Color {
        if mover.previous <= 0 {
            return mover.current > 0 ? Theme.danger : Theme.textSecondary
        }
        return mover.pct > 0 ? Theme.danger : Theme.income
    }

    // MARK: - 储蓄目标

    private func goalsPanel(_ data: ReviewData) -> some View {
        PanelCard(title: "储蓄目标", caption: "进度与目标日") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(data.goals) { goal in
                    goalRow(goal)
                }
            }
        }
    }

    private func goalRow(_ goal: ReviewData.GoalProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(goal.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                        .lineLimit(1)
                    Text(goalMeta(goal))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .privacyRedacted()
                }
                Spacer(minLength: 8)
                Text(String(goal.pct) + "%")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Theme.text)
            }
            ProgressBar(progress: Double(goal.pct) / 100, height: 6)
        }
        .accessibilityElement(children: .combine)
    }

    private func goalMeta(_ goal: ReviewData.GoalProgress) -> String {
        var text = "¥" + Money.format(goal.contributedTotal) + " / ¥" + Money.format(goal.targetAmount)
        if let targetOn = goal.targetOn {
            text += " · 目标 " + targetOn
        }
        return text
    }

    // MARK: - 对账闭环

    private var statementPanel: some View {
        PanelCard(title: "对账闭环", caption: "月度对账单") {
            HStack(alignment: .center, spacing: 12) {
                Text(model.statementStatusLabel)
                    .font(.subheadline)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button {
                    app.router.showLedgerStatement(month: model.month)
                } label: {
                    Text("去账单页处理")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .frame(minHeight: 44)
        }
    }

    // MARK: - 财务体检

    private var healthPanel: some View {
        PanelCard(title: "财务体检", caption: "静态规则 · 口径与净资产/统计一致") {
            if !model.healthError.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("体检暂时没算出来：" + model.healthError)
                        .font(.subheadline)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        Task { await model.retryHealth(app) }
                    } label: {
                        Text("重试")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(Theme.primary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, -12)
                }
            } else if let health = model.health {
                VStack(alignment: .leading, spacing: 10) {
                    healthCards(health)
                    Text("应急金 ≥3 个月支出为健康；信用卡欠款 ≤1 个月支出为健康；储蓄率 ≥20% 为健康。规则固定可核对，不做主观评分。")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                SkeletonListView(rows: 2)
            }
        }
    }

    private func healthCards(_ health: HealthReport) -> some View {
        let latest = health.savings.last
        // 三行对称卡片列表：每张卡上「圆点 + 指标名 | 粗体数值」、下说明，高度一致不再参差
        return VStack(alignment: .leading, spacing: 10) {
            healthCard(label: "应急金覆盖",
                       value: health.emergency.level == "unknown" ? "—" : Money.compact(health.emergency.value) + " 个月",
                       hint: health.emergency.hint,
                       level: health.emergency.level)
            healthCard(label: "信用卡使用",
                       value: health.credit.hint.contains("无信用卡") ? "无欠款" : Money.compact(health.credit.value) + " 个月支出",
                       hint: health.credit.hint,
                       level: health.credit.level)
            healthCard(label: "最近储蓄率",
                       value: latestSavingsValue(latest),
                       hint: latestSavingsHint(latest),
                       level: savingsLevel(latest))
        }
    }

    private func healthCard(label: String, value: String, hint: String, level: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(levelColor(level))
                        .frame(width: 8, height: 8)
                    Text(label)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.text)
                }
                Spacer(minLength: 8)
                Text(value)
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textHeading)
            }
            Text(hint)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .privacyRedacted()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.insetBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .strokeBorder(level == "bad" ? Theme.danger.opacity(0.4) : Color.clear, lineWidth: 1)
        )
    }

    private func latestSavingsValue(_ latest: HealthReport.Savings?) -> String {
        guard let latest else { return "—" }
        return String(latest.ratePct) + "%"
    }

    private func latestSavingsHint(_ latest: HealthReport.Savings?) -> String {
        guard let latest else { return "近 12 个月无收入记录" }
        let monthSuffix = latest.month.count >= 7 ? String(latest.month.suffix(2)) : latest.month
        return monthSuffix + " 月：收入 ¥" + Money.format(latest.income) + "，支出 ¥" + Money.format(latest.expense)
    }

    private func savingsLevel(_ latest: HealthReport.Savings?) -> String {
        guard let latest else { return "unknown" }
        if latest.ratePct >= 20 { return "good" }
        if latest.ratePct >= 0 { return "warn" }
        return "bad"
    }

    /// good = 收入色、warn = 预警色、bad = 危险色、unknown = 弱文字色
    private func levelColor(_ level: String) -> Color {
        switch level {
        case "good":
            return Theme.income
        case "warn":
            return Theme.warning
        case "bad":
            return Theme.danger
        default:
            return Theme.textFaint
        }
    }
}
