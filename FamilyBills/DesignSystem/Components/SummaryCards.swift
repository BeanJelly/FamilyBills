import SwiftUI

// 任务 A4 · 收支摘要卡 + 净支出预算条（移植 Web 端 components/SummaryCards.vue、BudgetBar.vue）

/// 收支摘要：支出大字（沉稳翡翠渐变实底卡）+ 分隔线 + 收入 / 结余等宽两列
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
        VStack(alignment: .leading, spacing: 10) {
            heroSection
                .padding(.bottom, 2)
            Rectangle()
                .fill(Theme.onHero.opacity(0.16))
                .frame(height: 1)
            HStack(alignment: .top, spacing: 16) {
                smallColumn(label: incomeLabel, showMinus: false, value: totals?.income)
                    .frame(maxWidth: .infinity, alignment: .leading)
                smallColumn(label: "结余", showMinus: balanceIsNegative,
                            value: totals.map { $0.balance.absolute })
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(LinearGradient(
                    colors: [Theme.heroStart, Theme.heroEnd],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
                // 阴影挂在渐变形状上：CoreAnimation 用显式路径画阴影，不再离屏合成整卡子视图
                .shadow(color: Theme.primaryDark.opacity(0.18), radius: 12, x: 0, y: 6)
        )
    }

    // MARK: - 上层：支出大字

    private var heroSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(expenseLabel)
                .font(.caption)
                .foregroundColor(Theme.onHero.opacity(0.78))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("¥")
                    .font(.title2)
                    .foregroundColor(Theme.onHero.opacity(0.85))
                AnimatedMoneyText(value: totals?.expense,
                                  font: .system(size: heroSize, weight: .semibold))
                    .foregroundColor(Theme.onHero)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .redacted(reason: pending ? .placeholder : [])
            }
        }
    }

    private var balanceIsNegative: Bool {
        // 以「舍入到分」为准：-0.004 舍入成 0.00 后不得再挂负号（显示成 −¥0.00）
        (totals?.balance ?? 0).rounded(toPlaces: 2) < 0
    }

    // MARK: - 下层：收入 / 结余（等宽两列，加载占位与大金额下都稳定对齐）

    private func smallColumn(label: String, showMinus: Bool, value: Decimal?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundColor(Theme.onHero.opacity(0.78))
            // 整行打码（含负号）：隐私模式下「结余」的 − 号本身也是余额方向的信息，不能漏
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if showMinus {
                    // 负号就用一个减号字符（品牌渐变卡上不用危险色徽标，太重）
                    Text("−").foregroundColor(Theme.onHero)
                }
                Text("¥").foregroundColor(Theme.onHero.opacity(0.8))
                AnimatedMoneyText(value: value, font: .body)
                    .foregroundColor(Theme.onHero)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .redacted(reason: pending ? .placeholder : [])
            .privacyRedacted()
        }
    }

}

/// 净支出预算条：可用 = 预算 + 结转；≥80% 预警（warning）、≥100% 超支（danger）；
/// 点击展开「已用 / 可用」详情与「调整预算」；仅当 budget > 0 渲染
@MainActor struct BudgetBar: View {
    @Environment(AppModel.self) private var app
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

    var body: some View {
        if budget > 0 {
            // pct / over / warn 只算一次：pct 里的 Decimal 除法原来每次取值都会重算
            let currentPct = pct
            // 超支以「剩余 < 0」为准（可用 ≤ 0 且结转大幅为负吃掉预算时 pct 恒为 0，一并处理）：
            // 恰好花满（remaining == 0）不算超支，走「已用完」；旧口径 currentPct >= 100
            // 会把花满 100% 显示成「超支 ¥0.00」
            let overspentByNegativeCarry = available <= 0 && remaining < 0
            let over = overspentByNegativeCarry || remaining < 0
            let usedUp = !over && remaining == 0
            let warn = !over && (currentPct >= 80 || usedUp)
            let barProgress = overspentByNegativeCarry ? (spent > 0 ? 1 : 0) : currentPct / 100
            let privacyOn = app.settings.privacyOn
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 6) {
                            Text(carry != 0 ? "净支出预算 · 含结转" : "净支出预算")
                                .font(.caption.weight(.medium))
                                .foregroundColor(Theme.textMuted)
                            Spacer(minLength: 12)
                            Text(statusText(over: over, usedUp: usedUp))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundColor(statusColor(over: over, warn: warn, privacyOn: privacyOn))
                                .privacyRedacted()
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                                .foregroundColor(Theme.textMuted)
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        // 隐私模式下进度比例与预警色都算敏感信息：
                        // 条画成中性无进度，VoiceOver 一并跳过
                        ProgressBar(progress: privacyOn ? 0 : barProgress,
                                    tint: privacyOn ? Theme.textMuted : fillColor(over: over, warn: warn),
                                    height: 7)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(privacyOn)
                    }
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
                        .privacyRedacted()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .cardSurface(radius: Theme.cardRadius)
            .sensoryFeedback(.selection, trigger: expanded)
        }
    }

    // MARK: - 第一行：标签 + 剩余 / 超支 + 展开箭头（进度条独占第二行整宽）

    private func statusText(over: Bool, usedUp: Bool) -> String {
        if over {
            return "超支 ¥" + Money.format(remaining.absolute)
        }
        if usedUp {
            return "已用完（剩余 ¥" + Money.format(remaining) + "）"
        }
        return "剩余 ¥" + Money.format(remaining)
    }

    private func fillColor(over: Bool, warn: Bool) -> Color {
        if over { return Theme.danger }
        if warn { return Theme.warning }
        return Theme.primary
    }

    /// 隐私模式下预警/超支的橙红配色本身也泄露「花超了」，一律回落中性灰
    private func statusColor(over: Bool, warn: Bool, privacyOn: Bool) -> Color {
        if privacyOn { return Theme.textMuted }
        if over { return Theme.danger }
        if warn { return Theme.warning }
        return Theme.textMuted
    }

    // MARK: - 展开详情

    private var detailSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(detailText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .privacyRedacted()
                    .fixedSize(horizontal: false, vertical: true)
                if let onAdjust {
                    Spacer(minLength: 8)
                    Button {
                        onAdjust()
                    } label: {
                        Text("调整预算")
                            .padding(.horizontal, 8)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .font(.caption)
                    .foregroundColor(Theme.primary)
                    .buttonStyle(.plain)
                }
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
