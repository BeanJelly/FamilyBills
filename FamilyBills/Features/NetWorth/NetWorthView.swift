import SwiftUI
import Charts

// 任务 B5 · 家庭净资产视图（Model 已拆出至 NetWorthModel.swift）

@MainActor
struct NetWorthView: View {
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 34
    @State private var model = NetWorthModel()

    private var netWorthRevisionKey: String {
        String(app.revisions.accounts) + ":" + String(app.revisions.entries)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if let offlineSince = model.offlineSince {
                    ErrorBanner(message: "当前为离线数据 · 缓存于 " + LedgerDate.clockTime(offlineSince) + "，可能不是最新。",
                                actionTitle: "重新加载",
                                action: { Task { await model.load(app) } })
                }
                if model.isInitialPending {
                    SkeletonListView(rows: 5)
                        .cardSurface()
                } else if !model.loadError.isEmpty && model.data == nil {
                    AsyncStateView(kind: .error, title: "净资产还没加载出来", message: model.loadError,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.load(app) } })
                } else if let data = model.data {
                    hero(data)
                    trendPanel(data)
                    accountsPanel(data)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .navigationTitle("家庭净资产")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.load(app) }
        .contentMargins(.bottom, 96, for: .scrollContent)
        .onAppear {
            model.hydrateFromCache(app)
        }
        .task {
            await model.load(app)
        }
        .onChange(of: netWorthRevisionKey) { _, _ in
            Task { await model.load(app) }
        }
    }

    // MARK: - Hero 卡

    private func hero(_ data: NetWorth) -> some View {
        // −0.004 舍入到分后是 ¥0.00：负号与配色按舍入后的有效负值判断，不给 0 元挂负号
        let netIsNegative = data.net.rounded(toPlaces: 2) < 0
        return VStack(spacing: 10) {
            Text("家庭净资产")
                .font(.caption)
                .foregroundColor(Theme.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                // 负数前置 − 号并整体用危险色：不再用「（负）」后缀标注（同 SummaryCards/年报口径）
                if netIsNegative {
                    Text("−")
                        .font(.system(size: heroSize, weight: .bold))
                        .foregroundColor(Theme.danger)
                }
                Text("¥")
                    .font(.title2)
                    .foregroundColor(netIsNegative ? Theme.danger : Theme.textHeading)
                AnimatedMoneyText(value: data.net.absolute, font: .system(size: heroSize, weight: .bold))
                    .foregroundColor(netIsNegative ? Theme.danger : Theme.textHeading)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .privacyRedacted()
            HStack(alignment: .top, spacing: 36) {
                VStack(spacing: 2) {
                    Text("资产")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                    // 打码只落在金额上：文字标签保持可读（容器级会把「资产」一起遮住）
                    Text("¥" + Money.format(data.assets))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundColor(Theme.income)
                        .privacyRedacted()
                }
                VStack(spacing: 2) {
                    Text("信用卡负债")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                    // 零负债显示「¥0.00」，不再出现「−¥0.00」；
                    // 按展示口径（两位小数四舍五入）判断正负，0.004 这类尾数不渲染成负号
                    Text(data.liabilities.rounded(toPlaces: 2) > 0
                         ? "−¥" + Money.format(data.liabilities)
                         : Money.signed(-data.liabilities))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundColor(Theme.danger)
                        .privacyRedacted()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .cardSurface()
    }

    // MARK: - 近 12 个月走势

    private func trendPanel(_ data: NetWorth) -> some View {
        let points = model.trendPoints
        return PanelCard(title: "近 12 个月走势", caption: "每月末时点的资产、负债与净资产") {
            VStack(alignment: .leading, spacing: 12) {
                trendLegend
                if points.isEmpty {
                    // 没有历史时不再留一段 220pt 空图：给一句有出路的说明
                    Text("近 12 个月还没有账目。开始记账后，这里会按月回放资产、负债与净资产曲线。")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 20)
                } else {
                    // 图表与读出条收进独立子视图自持选区状态：120Hz 划动不再重渲染 Hero 与账户面板
                    NetWorthTrendInteractiveChart(points: points, privacyOn: app.settings.privacyOn)
                    // 折叠表格单独成视图、展开状态自己持有：展开 / 收起不再重算整张 Chart
                    NetWorthHistoryTable(points: points)
                }
                Text("历史曲线按当前有效账目回放：删除或修改历史账目、账户「对账」校准，都会按新口径刷新历史。")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 独立图例：实心圆点 + 细线 = 净资产；虚线示意 = 资产 / 负债（复用 ChartLegendDashed）
    private var trendLegend: some View {
        HStack(spacing: 16) {
            HStack(spacing: 5) {
                Circle()
                    .fill(Theme.primary)
                    .frame(width: 7, height: 7)
                Rectangle()
                    .fill(Theme.primary)
                    .frame(width: 13, height: 2)
                Text("净资产")
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            ChartLegendDashed(color: Theme.income, label: "资产")
            ChartLegendDashed(color: Theme.danger, label: "负债")
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    // MARK: - 账户构成
    private func accountsPanel(_ data: NetWorth) -> some View {
        PanelCard(title: "账户构成", caption: "当前时点的余额明细（归档账户不计入）") {
            VStack(alignment: .leading, spacing: 10) {
                if data.accounts.isEmpty {
                    Text("还没有资金账户。在「我的 → 资金账户」添加后，这里会展示资产与负债全貌。")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(data.accounts.enumerated()), id: \.element.id) { index, account in
                        if index > 0 {
                            Rectangle()
                                .fill(Theme.borderLight)
                                .frame(height: 1)
                        }
                        accountRow(account)
                    }
                }
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
                    .padding(.top, 4)
                Text("家庭共同账户与个人账户一起算——成员间转账只在家庭内部移动钱，不影响净资产。")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func accountRow(_ account: NetWorthAccount) -> some View {
        HStack(alignment: .center, spacing: 12) {
            CategoryIconView(name: account.icon, size: 18)
            HStack(alignment: .center, spacing: 6) {
                Text(account.name)
                    .font(.subheadline)
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
                if account.type == .credit {
                    // 长账户名优先截断：标签与余额不再被挤压换行
                    StatusChip("信用卡", background: Theme.creditTagBackground, foreground: Theme.creditTag)
                        .fixedSize()
                }
            }
            Spacer(minLength: 8)
            // 打码只落在余额单元格：账户名与「信用卡」标签保持可读
            accountBalanceText(account)
                .privacyRedacted()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    /// 欠款 = 危险色「欠款 ¥…」；信用卡**正**余额才标注「（有溢存）」并给收入色——
    /// 零余额信用卡显示中性的「¥0.00」，不再挂着绿色的「（有溢存）」。
    /// 金额单元格整体打码：accountRow 不再做容器级遮蔽（会连账户名一起遮）
    private func accountBalanceText(_ account: NetWorthAccount) -> some View {
        Group {
            if account.balance < 0 {
                Text("欠款 ¥" + Money.format(account.balance.absolute))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Theme.danger)
            } else {
                let hasOverbalance = account.type == .credit && account.balance > 0
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("¥" + Money.format(account.balance))
                    if hasOverbalance {
                        Text("（有溢存）")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(hasOverbalance ? Theme.income : Theme.text)
            }
        }
    }
}

@MainActor
private struct NetWorthTrendInteractiveChart: View {
    let points: [NetWorthTrendPoint]
    let privacyOn: Bool
    @State private var trendSelection: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            trendChart
                .padding(.trailing, 4)
            if let selection = trendSelection, !points.isEmpty {
                let clamped = min(max(Int(selection.rounded()), 0), points.count - 1)
                trendReadout(points[clamped])
            }
        }
        .onChange(of: points.count) { _, _ in
            trendSelection = nil
        }
    }

    private var trendChart: some View {
        // 自适应 Y 轴：跨资产 / 负债 / 净值三条线取区间，刻度走金额专用步长
        //（不再用默认 AxisMarks 自动刻度 + compactAxisAmount，相邻刻度显示同一个数的撞车消失）
        let values = points.flatMap { [$0.assetsDouble, $0.liabilitiesDouble, $0.netDouble] }
        let minVal = values.min() ?? 0
        let maxVal = values.max() ?? 0
        let yTicks = ChartStyle.amountTicks(min: minVal, max: maxVal, baselineAtZero: false)
        let yLow = yTicks.first ?? 0
        let yHigh = Swift.max(yTicks.last ?? 1, yLow + 1)
        let yStep = ChartStyle.tickStep(yTicks)
        // 只有一个数据点时 X 域收窄到点周围，不再留出约七成的空白
        let xDomain: ClosedRange<Double> = points.count == 1
            ? -0.5...0.5
            : -0.3...Double(Swift.max(points.count - 1, 1)) + 0.3
        let xTicks = stride(from: 0, to: points.count, by: 2).map { Double($0) }
        return Chart {
            ForEach(points) { point in
                // 面积基线贴 Y 轴下界：区间含负值时不再默认压到 0 以下填充
                AreaMark(x: .value("x", Double(point.index)),
                         yStart: .value("基线", yLow),
                         yEnd: .value("金额", point.netDouble))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(.linearGradient(colors: [Theme.primary.opacity(0.25), Color.clear],
                                                     startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.netDouble))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                    .foregroundStyle(by: .value("系列", "净资产"))
                PointMark(x: .value("x", Double(point.index)), y: .value("金额", point.netDouble))
                    .foregroundStyle(Theme.primary)
                    .symbolSize(30)
                LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.assetsDouble))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4]))
                    .foregroundStyle(by: .value("系列", "资产"))
                LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.liabilitiesDouble))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4]))
                    .foregroundStyle(by: .value("系列", "负债"))
            }

            // X 轴月份标签：挂透明标线的底部注释上，按标线水平居中（原因见 ChartMonthLabel 的说明）
            ForEach(xTicks, id: \.self) { tick in
                let index = Int(tick)
                let label = points.indices.contains(index) ? points[index].label : ""
                RuleMark(x: .value("月份标签", tick))
                    .foregroundStyle(Color.clear)
                    .annotation(
                        position: .bottom,
                        alignment: .center,
                        spacing: ChartStyle.xLabelSpacing,
                        overflowResolution: .init(x: .disabled, y: .disabled)
                    ) {
                        Text(label)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                    }
            }
        }
        .chartForegroundStyleScale(["净资产": Theme.primary, "资产": Theme.income, "负债": Theme.danger])
        .chartLegend(.hidden)
        .chartXScale(domain: xDomain)
        .chartYScale(domain: yLow...yHigh)
        // X 轴标签由 Chart 里透明标线的底部注释画（见上）：系统轴标签收掉，
        // 绘图区底部留出标签行的高度，注释正好落在这段留白里
        .chartXAxis(.hidden)
        .chartPlotStyle { plotArea in
            plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight)
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine().foregroundStyle(Theme.borderLight)
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(ChartStyle.axisAmountLabel(amount, step: yStep))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .redacted(reason: privacyOn ? .placeholder : [])
                            .accessibilityHidden(privacyOn)
                    }
                }
            }
        }
        // 隐私模式下图表金额（刻度）不进读屏
        .accessibilityHidden(privacyOn)
        .frame(height: 220)
        .chartXSelection(value: $trendSelection)
    }

    private func trendReadout(_ point: NetWorthTrendPoint) -> some View {
        HStack(spacing: 10) {
            Text(point.label)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(Theme.textHeading)
            Spacer(minLength: 8)
            Text("资产 " + Money.compact(point.assets))
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(Theme.income)
                .privacyRedacted()
            Text("负债 " + Money.compact(point.liabilities))
                .font(.caption2)
                .monospacedDigit()
                .foregroundColor(Theme.danger)
                .privacyRedacted()
            Text("净 " + Money.signed(point.net))
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(Theme.textHeading)
                .privacyRedacted()
        }
    }
}

/// 近 12 个月历史表格（可折叠）：独立视图持有展开状态，
/// 展开 / 收起只重算本表格，不再让整张走势 Chart 跟着重评估。
@MainActor
private struct NetWorthHistoryTable: View {
    let points: [NetWorthTrendPoint]
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("查看完整月度数据", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                header
                ForEach(points) { point in
                    row(point)
                }
            }
            .font(.caption)
            .monospacedDigit()
            .padding(.top, 8)
            // 不做容器级遮蔽：月份列是日期，须保持可读；打码落在 row 的三个金额格上
        }
        .font(.subheadline)
        .foregroundColor(Theme.textSecondary)
    }

    private var header: some View {
        HStack(spacing: 8) {
            // minWidth 代替固定宽：大字号下月份不截断，金额列相应收窄
            Text("月份").frame(minWidth: 64, alignment: .leading)
            Text("资产").frame(maxWidth: .infinity, alignment: .trailing)
            Text("负债").frame(maxWidth: .infinity, alignment: .trailing)
            Text("净资产").frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundColor(Theme.textMuted)
    }

    /// 打码只落在三个金额格：月份列保持可读
    private func row(_ point: NetWorthTrendPoint) -> some View {
        HStack(spacing: 8) {
            Text(point.month).frame(minWidth: 64, alignment: .leading)
            // 金额列单行 + 允许缩字：大额月份在窄屏不换行挤压表格
            Text(Money.signed(point.assets))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .privacyRedacted()
            Text(Money.signed(point.liabilities))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .privacyRedacted()
            Text(Money.signed(point.net))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .privacyRedacted()
        }
        .foregroundColor(Theme.textSecondary)
    }
}
