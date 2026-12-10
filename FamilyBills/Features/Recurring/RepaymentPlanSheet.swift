import SwiftUI

// 任务 B6 · 还款计划 Sheet（移植 Web 端 RecurringManager.vue 的还款计划弹层）。
// 进度汇总 + 剩余期次列表（第 n 期 · 下次 / 日期 / 金额）；期次计算全部走 RecurringMath.plan。

@MainActor
struct RepaymentPlanSheet: View {
    @Environment(\.dismiss) private var dismiss
    let rule: Recurring

    private var plan: RecurringPlan? {
        RecurringMath.plan(rule)
    }

    private var progress: RecurringProgress? {
        RecurringMath.progress(rule)
    }

    private var planTitle: String {
        "还款计划 · " + (rule.noteText.isEmpty ? rule.categoryName : rule.noteText)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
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
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 汇总

    private func summary(_ plan: RecurringPlan, _ progress: RecurringProgress) -> some View {
        let paidVerb = rule.type == .income ? "已收" : "已还"
        let remainVerb = rule.type == .income ? "待收" : "剩"
        var line = paidVerb + " ¥" + RecurringMoneyLabel.compact(progress.paidAmount)
            + "（" + String(plan.paid) + "/" + String(plan.total) + " 期）"
        if progress.remainingPeriods > 0 {
            line += " · " + remainVerb + " ¥" + RecurringMoneyLabel.compact(progress.remainingAmount)
                + "（" + RecurringMath.remainingDuration(rule, remainingPeriods: progress.remainingPeriods) + "）"
        }
        return VStack(alignment: .leading, spacing: 6) {
            ProgressBar(progress: Double(progress.pct) / 100,
                        tint: rule.type == .income ? Theme.income : Theme.primary,
                        height: 6)
            Text(line)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .privacyRedacted()
    }

    // MARK: - 剩余期次

    @ViewBuilder
    private func entries(_ plan: RecurringPlan) -> some View {
        if plan.upcoming.isEmpty {
            Text("已全部结清，共 " + String(plan.total) + " 期。")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
        } else {
            VStack(alignment: .leading, spacing: 0) {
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
            .privacyRedacted()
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
            Text("¥" + Money.format(rule.amount)).privacyRedacted()
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
        }
        .padding(.vertical, 8)
    }
}
