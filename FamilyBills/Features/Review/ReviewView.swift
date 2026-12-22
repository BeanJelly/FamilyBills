import SwiftUI

// 任务 B5 · 月度复盘视图（Model 已拆出至 ReviewModel.swift）

@MainActor
struct ReviewView: View {
    @Environment(AppModel.self) private var app
    @State private var model: ReviewModel

    private var reviewRevisionKey: String {
        String(app.revisions.entries) + ":"
            + String(app.revisions.accounts) + ":"
            + String(app.revisions.budget) + ":"
            + String(app.revisions.categories) + ":"
            + String(app.revisions.statements) + ":"
            + String(app.revisions.receivables) + ":"
            + String(app.revisions.goals)
    }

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
        .onDisappear {
            model.cancelRegenerate()
        }
        .refreshable { await model.reloadOnDataChange(app) }
        .onChange(of: reviewRevisionKey) { _, _ in
            // 仅相关领域变化才刷新；若 AI 摘要正在生成中，自动排队延后不打断模型返回
            Task { await model.reloadOnDataChange(app) }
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
                // 复盘接口的 totals 只有 refundIncome、没有报销抵扣字段（无 reimbursementReduction），
                // 这里的已用只能按资金流口径（支出 − 退款）算；脚注如实说明口径，不与统计页消费口径混淆
                BudgetBar(budget: total,
                          spent: max(totals.expense - (totals.refundIncome ?? 0), 0),
                          carry: budget.carryIn,
                          note: "已用按资金流口径（支出 − 退款收入）计算，报销抵扣在统计页的消费口径明细里查看。")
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
                      model.startRegenerate(app)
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
                .privacyRedacted()
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func moverChangeText(_ mover: ReviewData.Mover) -> String {
        if mover.previous <= 0 {
            // 上月没花、本月有：新增；两个月都没花（pct 无意义）：不再误标「新增」
            return mover.current > 0 ? "新增" : "持平"
        }
        if mover.pct == 0 {
            // 上月有花且舍入后 0%：持平，不显示「+0%」
            return "持平"
        }
        return (mover.pct > 0 ? "+" : "") + String(mover.pct) + "%"
    }

    /// up = 危险色、down = 收入色（同 Web 端 up/down 类）；
    /// 「新增」仅在有金额时算 up，持平一律中性灰
    private func moverChangeColor(_ mover: ReviewData.Mover) -> Color {
        if mover.previous <= 0 {
            return mover.current > 0 ? Theme.danger : Theme.textMuted
        }
        if mover.pct == 0 {
            return Theme.textMuted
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
                    .privacyRedacted()
            }
            // 隐私模式下进度与完成度色都算敏感信息：条画成中性无进度，VoiceOver 一并跳过（同 BudgetBar）
            let privacyOn = app.settings.privacyOn
            ProgressBar(progress: privacyOn ? 0 : Double(goal.pct) / 100,
                        tint: privacyOn ? Theme.textMuted : Theme.primary,
                        height: 6)
                .accessibilityHidden(privacyOn)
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
            if let health = model.health {
                VStack(alignment: .leading, spacing: 10) {
                    healthCards(health)
                    Text("应急金 ≥3 个月支出为健康；信用卡欠款 ≤1 个月支出为健康；储蓄率 ≥20% 为健康。规则固定可核对，不做主观评分。")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if model.isLoadingHealth {
                SkeletonListView(rows: 2)
            } else {
                // 请求失败或被取消（快速切月）：一律给重试入口，不再永久骨架
                healthRetry(message: model.healthError.isEmpty
                    ? "体检还没加载出来"
                    : "体检暂时没算出来：" + model.healthError)
            }
        }
    }

    private func healthRetry(message: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(message)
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
                       // 接口只有文案 hint、没有结构化的「有无信用卡」字段：contains 是目前唯一可靠信号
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
        // 隐私模式下指标数值与好坏配色本身都是敏感信息：数值打码、圆点与描边回落中性灰
        let privacyOn = app.settings.privacyOn
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(privacyOn ? Theme.textMuted : levelColor(level))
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
                    .privacyRedacted()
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
                .strokeBorder(!privacyOn && level == "bad" ? Theme.danger.opacity(0.4) : Color.clear, lineWidth: 1)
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
