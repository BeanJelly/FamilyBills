import SwiftUI

// 任务 B6 · 还款计划 Sheet（移植 Web 端 RecurringManager.vue 的还款计划弹层）。
// 进度汇总 + 剩余期次列表（第 n 期 · 下次 / 日期 / 金额）；期次计算全部走 RecurringMath.plan。

@MainActor
struct RepaymentPlanSheet: View {
    @Environment(\.dismiss) private var dismiss
    let rule: Recurring

    // —— 构建时一次算好：渲染多少次都不再重复跑 RecurringMath 与金额格式化 ——
    private let plan: RecurringPlan?
    private let progress: RecurringProgress?
    private let formattedAmount: String
    private let planTitle: String

    init(rule: Recurring) {
        self.rule = rule
        let today = LedgerDate.today()
        self.plan = RecurringMath.plan(rule, today: today)
        self.progress = RecurringMath.progress(rule, today: today)
        self.formattedAmount = "¥" + Money.format(rule.amount)
        // 收入周期规则（房租收入这类）不是「还款」：标题与正文措辞随类型切换
        let planKind = rule.type == .income ? "收款计划" : "还款计划"
        self.planTitle = planKind + " · " + (rule.noteText.isEmpty ? rule.categoryName : rule.noteText)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                    if let plan, let progress {
                        summary(plan, progress)
                        entries(plan)
                    } else {
                        Text("起始与截止都填好后才有还款计划。")
                            .font(.footnote)
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(planTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .accessibilityLabel("关闭")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 汇总

    private func summary(_ plan: RecurringPlan, _ progress: RecurringProgress) -> some View {
        let paidVerb = rule.type == .income ? "已收" : "已还"
        let remainVerb = rule.type == .income ? "待收" : "剩"
        var line = paidVerb + " ¥" + Money.compactFormatted(progress.paidAmount)
            + "（" + String(plan.paid) + "/" + String(plan.total) + " 期）"
        if progress.remainingPeriods > 0 {
            line += " · " + remainVerb + " ¥" + Money.compactFormatted(progress.remainingAmount)
                + "（" + RecurringMath.remainingDuration(rule, remainingPeriods: progress.remainingPeriods) + "）"
        }
        return VStack(alignment: .leading, spacing: 6) {
            ProgressBar(progress: Double(progress.pct) / 100,
                        tint: rule.type == .income ? Theme.income : Theme.primary,
                        height: 6)
            // 汇总行整句以金额为主，整行遮罩（不再遮整块容器）
            Text(line)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .privacyRedacted()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 剩余期次

    @ViewBuilder
    private func entries(_ plan: RecurringPlan) -> some View {
        if plan.upcoming.isEmpty {
            Text("已全部结清，共 " + String(plan.total) + " 期。")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
        } else {
            // 期次最多 200 条：懒加载容器；金额在行内单独遮罩，容器整体不再统一脱敏
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(plan.upcoming) { entry in
                    planRow(entry, nextIndex: plan.paid + 1)
                    Divider()
                }
                if plan.truncated {
                    Text("…共 " + String(plan.total - plan.paid) + " 期，仅展示前 " + String(plan.upcoming.count) + " 期")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 10)
                }
            }
        }
    }

    private func planRow(_ entry: RecurringPlanEntry, nextIndex: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(entry.due)
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Theme.textHeading)
            Text("第 " + String(entry.index) + " 期")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(Theme.textMuted)
            if entry.index == nextIndex {
                Text("· 下次")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.primary)
            }
            Spacer(minLength: 8)
            Text(formattedAmount)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
                .privacyRedacted()
        }
        .padding(.vertical, 8)
    }
}
