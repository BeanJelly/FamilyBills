import SwiftUI

// 任务 B5 · 年度账单分享长图（移植 Web 端 lib/reportCard.ts 的 Canvas 版式到 SwiftUI）
// 固定宽 375pt 竖版长图（Web 端 750 逻辑宽的一半），ReportCardRenderer 以 scale = 2 出图（750px）。
// 分享图不打码（同 Web 端），金额直接用 Money.format 拼接，不走 privacyRedacted。

@MainActor
struct ReportCardView: View {
    let report: ReportData
    let year: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            totalsCard
            monthsCard
            if !report.topCategories.isEmpty {
                topCard
            }
            if !report.members.isEmpty {
                membersCard
            }
            statsCard
            footer
        }
        .padding(18)
        .frame(width: 375, alignment: .topLeading)
        .background(Theme.pageBackground)
    }

    // MARK: - 卡面

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Theme.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Theme.border, lineWidth: 1)
            )
    }

    private func cardHeader(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.headline)
                .foregroundColor(Theme.textHeading)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
            }
        }
    }

    // MARK: - 品牌头

    private var header: some View {
        VStack(spacing: 8) {
            Text("小 家 账 本")
                .font(.headline)
                .foregroundColor(Theme.primary)
            Text("\(String(year)) 年度账单")
                .font(.largeTitle.weight(.bold))
                .foregroundColor(Theme.textHeading)
            Text(headerSubtitle)
                .font(.footnote)
                .foregroundColor(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
    }

    /// 成员数自适应文案：一人 / 两人 / 多口之家不再一律写「两个人」
    private var headerSubtitle: String {
        switch report.members.count {
        case ..<2:
            return "一个人的家庭账本 · 记下这一年"
        case 2:
            return "两个人的家庭账本 · 记下这一年"
        default:
            return String(report.members.count) + " 口人的家庭账本 · 记下这一年"
        }
    }

    // MARK: - 三大数字

    private var totalsCard: some View {
        let columns: [(String, Decimal, Color)] = [
            ("全年支出", report.totals.expense, Theme.textHeading),
            ("全年收入", report.totals.income, Theme.income),
            ("收支结余", report.totals.balance, report.totals.balance < 0 ? Theme.danger : Theme.primary),
        ]
        return card {
            HStack(alignment: .center, spacing: 8) {
                ForEach(columns.indices, id: \.self) { index in
                    VStack(alignment: .center, spacing: 4) {
                        Text(columns[index].0)
                            .font(.caption)
                            .foregroundColor(Theme.textSecondary)
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            // 负号按舍入到分后的有效负值判断：−0.004 显示「¥0.00」，不再出现「−¥0.00」
                            if columns[index].1.rounded(toPlaces: 2) < 0 {
                                Text("−")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(columns[index].2)
                            }
                            Text("¥" + Money.format(columns[index].1.absolute))
                                .font(.title3.weight(.bold))
                                .monospacedDigit()
                                .foregroundColor(columns[index].2)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - 月度节奏（12 柱，峰值高亮）

    private var monthsCard: some View {
        let bars = normalizedMonths()
        let rawPeak = bars.map(\.expense).max() ?? 0
        return card {
            VStack(alignment: .leading, spacing: 12) {
                cardHeader("月度节奏", "1–12 月支出对比")
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(bars.indices, id: \.self) { index in
                        let expense = bars[index].expense
                        let ratio = rawPeak > 0 ? expense.doubleValue / rawPeak.doubleValue : 0
                        let isPeak = rawPeak > 0 && expense == rawPeak
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(isPeak ? Theme.primary : Theme.primary.opacity(0.38))
                                .frame(height: max(ratio * 60, expense > 0 ? 4 : 2))
                            Text(String(index + 1))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundColor(Theme.textMuted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    /// 12 个月补零（同 Web 端 months 数组）
    private func normalizedMonths() -> [ReportData.MonthExpense] {
        var byMonth: [Int: ReportData.MonthExpense] = [:]
        for item in report.months {
            byMonth[item.month] = item
        }
        return (1...12).map { month in
            byMonth[month] ?? ReportData.MonthExpense(month: month, expense: 0, income: 0)
        }
    }

    // MARK: - TOP5 分类

    private var topCard: some View {
        let categories = Array(report.topCategories.prefix(5))
        // 进度条基准取全部候选里的最大金额（接口顺序不保证降序），无正数金额时为 0（比例一律 0）
        let topAmount = max(categories.map(\.amount).max() ?? 0, 0)
        return card {
            VStack(alignment: .leading, spacing: 12) {
                cardHeader("钱花在哪里", "TOP 5 支出分类")
                ForEach(categories.indices, id: \.self) { index in
                    let category = categories[index]
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 8) {
                            Text(String(index + 1))
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundColor(Theme.textMuted)
                            Text(category.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(Theme.textHeading)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("¥" + Money.format(category.amount))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundColor(Theme.textHeading)
                                Text(String(category.count) + " 笔")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundColor(Theme.textMuted)
                            }
                        }
                        ProgressBar(progress: cardRatio(category.amount, topAmount),
                                    tint: Theme.categoryColor(category.color), height: 4)
                    }
                }
            }
        }
    }

    private func cardRatio(_ value: Decimal, _ maxAmount: Decimal) -> Double {
        guard maxAmount > 0 else { return 0 }
        return min(max((value / maxAmount).doubleValue, 0), 1)
    }

    // MARK: - 成员贡献

    /// 成员数自适应文案：一人 / 两人 / 多口之家不再一律写「两个人」
    private var membersTitle: String {
        switch report.members.count {
        case ..<2:
            return "这一年的贡献"
        case 2:
            return "两个人的贡献"
        default:
            return "一家人的贡献"
        }
    }

    private var membersCard: some View {
        let members = report.members
        let stacked = members.count > 2
        return card {
            VStack(alignment: .leading, spacing: 14) {
                cardHeader(membersTitle, "按成员统计的全年收支")
                if stacked {
                    // 三人以上改竖排单列：行内放得下完整收支，不再挤成窄列
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(members.indices, id: \.self) { index in
                            HStack(alignment: .center, spacing: 10) {
                                AvatarView(name: members[index].nickname,
                                           tone: index == 0 ? .owner : .partner, size: 32)
                                Text(members[index].nickname)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(Theme.textHeading)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text("支出 ¥" + Money.format(members[index].expense)
                                     + " · " + String(members[index].entryCount) + " 笔")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundColor(Theme.textSecondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        ForEach(members.indices, id: \.self) { index in
                            let member = members[index]
                            VStack(spacing: 6) {
                                AvatarView(name: member.nickname, tone: index == 0 ? .owner : .partner, size: 36)
                                Text(member.nickname)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(Theme.textHeading)
                                    .lineLimit(1)
                                Text("支出 ¥" + Money.format(member.expense) + " · " + String(member.entryCount) + " 笔")
                                    .font(.caption2)
                                    .monospacedDigit()
                                    .foregroundColor(Theme.textSecondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 这一年的一些数字

    private var statsCard: some View {
        let stats: [(String, String)] = [
            (String(report.activeDays), "记账天数"),
            (String(report.entryCount), "总笔数"),
            ("¥" + Money.format(report.avgDailyExpense), "日均支出"),
        ]
        return card {
            VStack(alignment: .leading, spacing: 12) {
                cardHeader("这一年的一些数字", "")
                HStack(alignment: .center, spacing: 8) {
                    ForEach(stats.indices, id: \.self) { index in
                        VStack(spacing: 3) {
                            Text(stats[index].0)
                                .font(.title3.weight(.bold))
                                .monospacedDigit()
                                .foregroundColor(Theme.textHeading)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                            Text(stats[index].1)
                                .font(.caption2)
                                .foregroundColor(Theme.textMuted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    // MARK: - 页脚

    private var footer: some View {
        Text("小家账本 · \(String(year)) 年度记录")
            .font(.caption)
            .foregroundColor(Theme.textMuted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 4)
    }
}
