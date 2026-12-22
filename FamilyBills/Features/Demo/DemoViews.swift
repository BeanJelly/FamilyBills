import SwiftUI

// 任务 A7 · 示例模式（移植 Web 端 components/DemoLedger.vue / DemoStats.vue / lib/demoData.ts）
// 只读渲染 DemoData 的静态示例：不发任何网络请求，不触发任何写路径。
// DemoLedgerView / DemoStatsView 由 MainTabView 在 app.demo 时替换真实 Tab 内容。

/// 按天分组的示例账目
private struct DemoDayGroup: Identifiable {
    let date: String
    let items: [DemoEntry]
    var id: String { date }
}

/// 「示例模式 · 点击退出」浮动胶囊（两个示例页共用）
@MainActor struct DemoExitPill: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            app.exitDemo()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                Text("示例模式 · 点击退出")
                    .font(.footnote.weight(.medium))
            }
            .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
        .glassCapsule()
        // 命中区拉到 44pt 高，视觉胶囊保持紧凑
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityLabel("退出示例模式")
    }
}

/// 示例模式「我的」页：只读说明 + 退出入口。
/// 绝不挂真实 SettingsHomeView——它会发真实 API 请求、暴露真实账号信息，还允许改真实数据。
@MainActor struct DemoSettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "person.2")
                        .font(.system(size: 26))
                        .foregroundStyle(Theme.primary)
                    Text("这是示例模式")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.textHeading)
                    Text("示例模式下看不到账号与家庭设置。这里展示的账目都是编出来的演示数据，不会写入你的真实账本。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface()
                Button {
                    app.exitDemo()
                } label: {
                    Label("退出示例", systemImage: "xmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                Text("退出后回到你的真实账本，示例数据不会留下任何痕迹。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            DemoExitPill()
                .padding(.vertical, 6)
        }
    }
}

/// 示例账单页：汇总（近 7 天支出 / 收入 / 结余 / 预算提示）+ 按天分组的只读列表
@MainActor struct DemoLedgerView: View {
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 32

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                summaryCard
                listCard
                Text("示例数据只在这里存在——退出示例，这些都会消失，你的真实账本不受影响。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle("示例账本")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            DemoExitPill()
                .padding(.vertical, 6)
        }
    }

    // MARK: - 汇总卡

    private var summaryCard: some View {
        let totals = DemoData.totals
        return VStack(alignment: .leading, spacing: 12) {
            // 示例账目是相对今天回看的近 7 天数据：标题跟着数据口径写，不再冒充「本月」
            Text("近 7 天支出")
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
            MoneyText(totals.expense, font: .system(size: heroSize, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            HStack(alignment: .center, spacing: 26) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("收入")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                    MoneyText(totals.income, font: .body.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("结余")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                    MoneyText(totals.surplus, font: .body.weight(.semibold))
                }
            }
            budgetLine
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var budgetLine: some View {
        let over = DemoData.totals.expense > DemoData.budgetTotal
        // 隐私模式下文案已打码，但红色图标本身还在喊「超支了」：跟着文案一起回落中性灰
        let privacyOn = app.settings.privacyOn
        return VStack(alignment: .leading, spacing: 11) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "target")
                    .font(.system(size: 13))
                    .foregroundStyle(privacyOn ? Theme.textMuted : (over ? Theme.danger : Theme.textSecondary))
                Text("本月预算 " + Money.format(DemoData.budgetTotal) + "，已用 " + String(DemoData.budgetSpentPercent)
                    + "%" + (over ? "，超支了——真实账本会在这里提醒你" : "")).privacyRedacted()
                    .font(.caption)
                    .foregroundStyle(privacyOn ? Theme.textMuted : (over ? Theme.danger : Theme.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 按天分组列表

    private var dayGroups: [DemoDayGroup] {
        var dates: [String] = []
        var byDate: [String: [DemoEntry]] = [:]
        for item in DemoData.entries {
            if byDate[item.date] == nil {
                dates.append(item.date)
                byDate[item.date] = []
            }
            byDate[item.date]?.append(item)
        }
        return dates.map { date in
            DemoDayGroup(date: date, items: byDate[date] ?? [])
        }
    }

    private var listCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(dayGroups) { group in
                Text(LedgerDate.dayLabel(group.date))
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .padding(.top, 9)
                    .padding(.bottom, 4)
                ForEach(group.items) { item in
                    entryRow(item)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func entryRow(_ item: DemoEntry) -> some View {
        HStack(spacing: 11) {
            CategoryIconView(name: item.icon, color: nil, size: 15)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 6) {
                    Text(item.categoryName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.text)
                    if let kind = item.kind {
                        StatusChip(kind, background: Theme.primarySoft, foreground: Theme.income)
                    }
                }
                Text(item.note + " · " + item.payer + "付的 · " + item.time)
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(item.isRefund ? "+" : "−")
                Text(Money.format(item.amount))
            }
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(item.isRefund ? Theme.income : Theme.text)
            .privacyRedacted()
        }
        .padding(.vertical, 8)
    }
}

/// 示例统计页：近 12 个月收支双柱（自绘）+ TOP 分类 + 谁付的钱
@MainActor struct DemoStatsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                trendCard
                categoryCard
                memberCard
                Text("示例数据只在这里存在——退出示例，这些都会消失，你的真实账本不受影响。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle("示例统计")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            DemoExitPill()
                .padding(.vertical, 6)
        }
    }

    // MARK: - 收支趋势（双柱自绘）

    private var trendCard: some View {
        PanelCard(title: "近 12 个月收支趋势",
                  caption: "单位：元 · 双柱为当月收入与支出", content: {
                VStack(alignment: .leading, spacing: 10) {
                    bars
                    legend
                }
        })
    }

    private var bars: some View {
        let months = DemoData.months
        let top = months.map { item in
            max(item.income, item.expense)
        }.max() ?? 0
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(months.enumerated()), id: \.element.label) { index, month in
                VStack(spacing: 5) {
                    HStack(alignment: .bottom, spacing: 2) {
                        bar(color: Theme.income.opacity(0.8), value: month.income, top: top, outlined: false)
                        bar(color: Theme.primary, value: month.expense, top: top, outlined: month.isCurrent)
                    }
                    .frame(height: 130, alignment: .bottom)
                    Text(month.label)
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .opacity(index % 2 == 0 ? 1 : 0)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func bar(color: Color, value: Decimal, top: Decimal, outlined: Bool) -> some View {
        let percent = top > 0 ? (value / top * 100).doubleValue : 0
        let height = CGFloat(max(6, percent.rounded()) / 100 * 130)
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        return shape
            .fill(color)
            .frame(width: 9, height: height)
            .overlay {
                if outlined {
                    shape.stroke(Theme.textSecondary, lineWidth: 1)
                }
            }
    }

    private var legend: some View {
        HStack(alignment: .center, spacing: 14) {
            ChartLegendDot(color: Theme.income, label: "收入")
            ChartLegendDot(color: Theme.primary, label: "支出")
            Spacer(minLength: 12)
            // 描边画在「本月」柱上（isCurrent 标记的是本月），图例说明与实现对齐
            Text("描边月为本月")
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
        }
    }

    // MARK: - 钱花在哪里（TOP 分类）

    private var categoryCard: some View {
        // 占比 / 条宽的基数只算一次，逐行复用
        let expense = DemoData.totals.expense
        let top = DemoData.categories.first?.amount ?? 0
        return PanelCard(title: "钱花在哪里", caption: "本月 TOP 分类 · 支出金额 / 占比", content: {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(DemoData.categories.indices, id: \.self) { index in
                        categoryRow(DemoData.categories[index], index: index,
                                    totalExpense: expense, topAmount: top)
                    }
                }
        })
    }

    private func categoryRow(_ item: DemoCategoryRank, index: Int,
                             totalExpense: Decimal, topAmount: Decimal) -> some View {
        let percent = totalExpense > 0 ? Int((item.amount / totalExpense * 100).doubleValue.rounded()) : 0
        let fraction = topAmount > 0 ? max((item.amount / topAmount).doubleValue, 0) : 0
        // 三行层次与统计页排行一致：名次与金额 / 全宽占比条 / 环比与预算提示
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                CategoryIconView(name: item.icon, color: item.color, size: 17)
                Text(String(index + 1))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                Text(item.name)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Money.format(item.amount))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
                    .privacyRedacted()
                Text(String(percent) + "%")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .frame(width: 34, alignment: .trailing)
            }
            ProgressBar(progress: fraction, tint: Theme.categoryColor(item.color), height: 6)
            if item.delta != 0 || index == 0 {
                HStack(spacing: 6) {
                    if item.delta != 0 {
                        Text("较上月 " + (item.delta > 0 ? "+" : "−") + String(abs(item.delta)) + "%")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(item.delta > 0 ? Theme.danger : Theme.income)
                    }
                    if index == 0 {
                        StatusChip("已用 " + String(DemoData.budgetSpentPercent) + "%",
                                   background: Theme.dangerBackground, foreground: Theme.danger)
                    }
                }
            }
        }
        .padding(.vertical, 9)
    }

    // MARK: - 谁付的钱

    private var memberCard: some View {
        let totals = DemoData.totals
        let members = DemoData.memberTotals
        return PanelCard(title: "谁付的钱", caption: "按收付款人统计", content: {
                VStack(alignment: .leading, spacing: 0) {
                    // 收支直接从 entries 按收付款人聚合：与列表逐笔金额永远一致
                    ForEach(Array(members.enumerated()), id: \.element.name) { index, member in
                        memberRow(name: member.name,
                                  tone: index == 0 ? .owner : .partner,
                                  income: "收入 ¥" + Money.format(member.income),
                                  expense: "支出 ¥" + Money.format(member.expense))
                        if index < members.count - 1 {
                            Rectangle()
                                .fill(Theme.borderLight)
                                .frame(height: 1)
                        }
                    }
                    Text("支出 " + Money.format(totals.expense) + " · " + String(totals.count)
                        + " 笔——每一笔都能在示例账本里翻到。").privacyRedacted()
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 11)
                }
        })
    }

    private func memberRow(name: String, tone: BeneficiaryTone, income: String, expense: String) -> some View {
        HStack(spacing: 11) {
            AvatarView(name: name, tone: tone, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.text)
                Text(income)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .privacyRedacted()
            }
            Spacer(minLength: 8)
            Text(expense)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
                .privacyRedacted()
        }
        .padding(.vertical, 11)
    }
}
