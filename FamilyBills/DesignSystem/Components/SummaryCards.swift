import SwiftUI

// 任务 A4 · 收支摘要卡 + 净支出预算条（移植 Web 端 components/SummaryCards.vue、BudgetBar.vue）

/// 收支摘要：支出大字（品牌渐变实底卡）+ 收入 / 结余；窄屏（或超大字体）自动上下排列
@MainActor struct SummaryCards: View {
    private let totals: Totals?
    private let pending: Bool
    private let expenseLabel: String
    private let incomeLabel: String
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 34

    init(totals: Totals?, pending: Bool = false,
         expenseLabel: String = "本月支出", incomeLabel: String = "收入") {
        self.totals = totals
        self.pending = pending
        self.expenseLabel = expenseLabel
        self.incomeLabel = incomeLabel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 28) {
                    heroSection
                    Spacer(minLength: 0)
                    secondarySection
                }
                VStack(alignment: .leading, spacing: 16) {
                    heroSection
                    secondarySection
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius)
                .fill(LinearGradient(
                    colors: [Theme.primaryDark, Theme.primary],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
        )
    }

    // MARK: - 左侧：支出大字

    private var heroSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(expenseLabel)
                .font(.caption)
                .foregroundColor(Theme.onPrimary.opacity(0.75))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("¥")
                    .font(.title2)
                    .foregroundColor(Theme.onPrimary.opacity(0.8))
                AnimatedMoneyText(value: totals?.expense,
                                  font: .system(size: heroSize, weight: .semibold))
                    .foregroundColor(Theme.onPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .redacted(reason: pending ? .placeholder : [])
            }
        }
    }

    // MARK: - 右侧：收入 / 结余

    private var secondarySection: some View {
        HStack(alignment: .firstTextBaseline, spacing: 32) {
            smallColumn(label: incomeLabel, showMinus: false,
                        value: totals?.income, negative: false)
            smallColumn(label: "结余", showMinus: balanceIsNegative,
                        value: totals.map { $0.balance.absolute }, negative: balanceIsNegative)
        }
    }

    private var balanceIsNegative: Bool {
        (totals?.balance ?? 0) < 0
    }

    private func smallColumn(label: String, showMinus: Bool,
                             value: Decimal?, negative: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundColor(Theme.onPrimary.opacity(0.75))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                if showMinus {
                    // 品牌渐变卡上直接用危险色文字对比度不足：负号做成危险色小徽标，数字仍用 onPrimary
                    Text("−")
                        .font(.body.weight(.bold))
                        .foregroundColor(Theme.onPrimary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Theme.danger))
                }
                Text("¥").foregroundColor(amountColor(negative).opacity(0.8))
                AnimatedMoneyText(value: value, font: .body)
                    .foregroundColor(amountColor(negative))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .redacted(reason: pending ? .placeholder : [])
        }
    }

    /// 卡面上的金额一律 onPrimary（深浅色下都与品牌渐变有足够对比度）
    private func amountColor(_ negative: Bool) -> Color {
        Theme.onPrimary
    }

}

/// 净支出预算条：可用 = 预算 + 结转；≥80% 预警（warning）、≥100% 超支（danger）；
/// 点击展开「已用 / 可用」详情与「调整预算」；仅当 budget > 0 渲染
@MainActor struct BudgetBar: View {
    private let budget: Decimal
    private let spent: Decimal
    private let carry: Decimal
    private let note: String?
    private let onAdjust: (() -> Void)?
    @State private var expanded = false

    init(budget: Decimal, spent: Decimal, carry: Decimal = 0, note: String? = nil,
         onAdjust: (() -> Void)? = nil) {
        self.budget = budget
        self.spent = spent
        self.carry = carry
        self.note = note
        self.onAdjust = onAdjust
    }

    private var available: Decimal { budget + carry }
    /// 0–100
    private var pct: Double {
        guard available > 0 else { return 0 }
        return max(spent / available * 100, 0).doubleValue
    }
    private var remaining: Decimal { available - spent }
    private var isOver: Bool { pct >= 100 }
    private var isWarn: Bool { pct >= 80 }

    var body: some View {
        if budget > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    summaryRow
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expanded {
                    detailSection
                        .transition(.opacity)
                }
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 10)
        }
    }

    // MARK: - 一行：标签 + 进度条 + 剩余 / 超支

    private var summaryRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(statusLabel)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            ProgressBar(progress: pct / 100, tint: fillColor, height: 6)
                .frame(maxWidth: .infinity)
            Text(statusText)
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(statusColor)
        }
    }

    private var statusLabel: String {
        carry != 0 ? "净支出预算 · 含结转" : "净支出预算"
    }

    private var statusText: String {
        if isOver {
            return "超支 ¥" + Money.format(remaining.absolute)
        }
        return "剩余 ¥" + Money.format(remaining)
    }

    private var fillColor: Color {
        if isOver { return Theme.danger }
        if isWarn { return Theme.warning }
        return Theme.primary
    }

    private var statusColor: Color {
        if isOver { return Theme.danger }
        if isWarn { return Theme.warning }
        return Theme.textMuted
    }

    // MARK: - 展开详情

    private var detailSection: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(detailText)
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if let onAdjust {
                Button("调整预算") {
                    onAdjust()
                }
                .font(.caption)
                .foregroundColor(Theme.primary)
                .buttonStyle(.plain)
            }
        }
    }

    private var detailText: String {
        var text = "已用 ¥" + Money.format(spent) + " / 可用 ¥" + Money.format(available)
        if carry != 0 {
            text += "（预算 ¥" + Money.format(budget) + " + 结转 ¥" + Money.format(carry) + "）"
        }
        return text
    }
}
