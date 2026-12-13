import SwiftUI
import Charts

// 任务 B5 · 家庭净资产（移植 Web 端 views/NetWorthView.vue）
// 资产 − 信用卡负债 + 近 12 个月末回放曲线（按当前有效账目重算）+ 账户构成；
// 失败可降级离线缓存（networth:<familyId>）。

/// 走势图数据点（x = 点序号）
private struct NetWorthTrendPoint: Identifiable {
    let index: Int
    let label: String
    let month: String
    let assets: Decimal
    let liabilities: Decimal
    let net: Decimal

    var id: Int { index }
}

@MainActor
@Observable
final class NetWorthModel {
    private(set) var data: NetWorth?
    private(set) var isLoading = false
    private(set) var hasAttemptedLoad = false
    private(set) var loadError = ""
    /// 离线降级数据的时间；nil = 当前展示在线数据
    private(set) var offlineSince: Date?

    var isInitialPending: Bool {
        data == nil && loadError.isEmpty && (isLoading || !hasAttemptedLoad)
    }
    /// 走势数据点（数据到达时构建一次，图表 / 表格渲染不再逐帧 map）
    fileprivate private(set) var trendPoints: [NetWorthTrendPoint] = []

    @ObservationIgnored private var generation = 0

    /// 从离线缓存同步预填净资产（SWR：进页即显，后台静默刷新）
    func hydrateFromCache(_ app: AppModel) {
        guard data == nil, let familyId = app.session.family?.id else { return }
        guard let cached = app.offlineCache.load(NetWorth.self, key: "networth:\(String(familyId))") else {
            return
        }
        data = cached.data
        offlineSince = nil
        loadError = ""
        rebuildTrendPoints()
    }

    func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        hydrateFromCache(app)
        isLoading = true
        loadError = ""
        defer {
            if request == generation {
                isLoading = false
                hasAttemptedLoad = true
            }
        }
        var cacheKey: String?
        if let familyId = app.session.family?.id { cacheKey = "networth:\(String(familyId))" }
        do {
            let result = try await app.services.accounts.netWorth()
            guard request == generation else { return }
            data = result
            offlineSince = nil
            rebuildTrendPoints()
            if let cacheKey {
                // 形状校验（同 Web 端 Array.isArray）：Codable 保证 accounts / history 是数组，解码失败不会走到这里
                app.offlineCache.save(result, key: cacheKey)
            }
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            // 离线降级：有缓存则展示缓存数据并标注时间
            if let cacheKey, let cached = app.offlineCache.load(NetWorth.self, key: cacheKey) {
                data = cached.data
                offlineSince = cached.savedAt
                loadError = ""
                rebuildTrendPoints()
            } else {
                offlineSince = nil
                loadError = APIError.message(error)
            }
        }
    }

    private func rebuildTrendPoints() {
        guard let data else {
            trendPoints = []
            return
        }
        trendPoints = data.history.enumerated().map { index, point in
            NetWorthTrendPoint(
                index: index,
                // "2024-01" → "24/01"（同 Web 端 month.slice(2).replace('-', '/')）
                label: String(point.month.dropFirst(2)).replacingOccurrences(of: "-", with: "/"),
                month: point.month,
                assets: point.assets,
                liabilities: point.liabilities,
                net: point.net
            )
        }
    }
}

@MainActor
struct NetWorthView: View {
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 34
    @State private var model = NetWorthModel()
    /// 走势图点按 / 拖动的 x 选区（点序号）；nil = 未选中
    @State private var trendSelection: Double?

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
    }

    // MARK: - Hero 卡

    private func hero(_ data: NetWorth) -> some View {
        VStack(spacing: 10) {
            Text("家庭净资产")
                .font(.caption)
                .foregroundColor(Theme.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                // 负数前置 − 号并整体用危险色：不再用「（负）」后缀标注（同 SummaryCards/年报口径）
                if data.net < 0 {
                    Text("−")
                        .font(.system(size: heroSize, weight: .bold))
                        .foregroundColor(Theme.danger)
                }
                Text("¥")
                    .font(.title2)
                    .foregroundColor(data.net < 0 ? Theme.danger : Theme.textHeading)
                AnimatedMoneyText(value: data.net.absolute, font: .system(size: heroSize, weight: .bold))
                    .foregroundColor(data.net < 0 ? Theme.danger : Theme.textHeading)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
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
                    Text("−¥" + Money.format(data.liabilities))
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
                    trendChart(points)
                        .padding(.trailing, 4)
                    // 点按 / 拖动图表时的读出条（无选中则不占位）
                    if let selection = trendSelection,
                       points.indices.contains(Int(selection.rounded())) {
                        trendReadout(points[Int(selection.rounded())])
                    }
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

    /// 选中月的读出条：金额逐个脱敏，月份与标签保持可读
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

    /// 独立图例：实心圆点 + 细线 = 净资产；虚线示意 = 资产 / 负债（系统图例会压住 Y 轴顶部刻度，改自绘）
    private var trendLegend: some View {
        HStack(spacing: 16) {
            HStack(spacing: 5) {
                Circle()
                    .fill(Theme.primary)
                    .frame(width: 7, height: 7)
                legendLine(Theme.primary, dashed: false)
                legendText("净资产")
            }
            HStack(spacing: 5) {
                legendLine(Theme.income, dashed: true)
                legendText("资产")
            }
            HStack(spacing: 5) {
                legendLine(Theme.danger, dashed: true)
                legendText("负债")
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func legendText(_ label: String) -> some View {
        Text(label)
            .font(.caption2)
            .foregroundColor(Theme.textSecondary)
            .lineLimit(1)
            .fixedSize()
    }

    /// 图例细线：实线，或三段小段模拟虚线示意
    private func legendLine(_ color: Color, dashed: Bool) -> some View {
        Group {
            if dashed {
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        Rectangle()
                            .fill(color)
                            .frame(width: 3, height: 2)
                    }
                }
            } else {
                Rectangle()
                    .fill(color)
                    .frame(width: 13, height: 2)
            }
        }
    }

    /// 三条线：净资产 = 主色 + 面积；资产 / 负债 = 虚线（图例在卡片上方自绘）
    private func trendChart(_ points: [NetWorthTrendPoint]) -> some View {
        let privacyOn = app.settings.privacyOn
        return Chart {
            ForEach(points) { point in
                AreaMark(x: .value("x", Double(point.index)), y: .value("金额", point.net.doubleValue))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(.linearGradient(colors: [Theme.primary.opacity(0.25), Color.clear],
                                                     startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.net.doubleValue))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                    .foregroundStyle(by: .value("系列", "净资产"))
                PointMark(x: .value("x", Double(point.index)), y: .value("金额", point.net.doubleValue))
                    .foregroundStyle(Theme.primary)
                    .symbolSize(30)
                LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.assets.doubleValue))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4]))
                    .foregroundStyle(by: .value("系列", "资产"))
                LineMark(x: .value("x", Double(point.index)), y: .value("金额", point.liabilities.doubleValue))
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4]))
                    .foregroundStyle(by: .value("系列", "负债"))
            }
        }
        .chartForegroundStyleScale(["净资产": Theme.primary, "资产": Theme.income, "负债": Theme.danger])
        .chartLegend(.hidden)
        // 两侧各留 0.3 的边距，最右的月份标签（26/11）不贴边
        .chartXScale(domain: -0.3...Double(max(points.count - 1, 1)) + 0.3)
        .chartXAxis {
            AxisMarks(values: stride(from: 0, to: points.count, by: 2).map { Double($0) }) { value in
                AxisValueLabel {
                    if let index = value.as(Double.self), points.indices.contains(Int(index)) {
                        Text(points[Int(index)].label)
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
        }
        .chartYAxis {
            // 数值标在左边；放右边会压住最右的数据点。
            // 刻度显式用 compactAxisAmount 渲染成 Text，隐私模式下对金额刻度打码（AxisValueLabel 本体是 ChartContent，挂不了 .redacted）
            AxisMarks(position: .leading) { value in
                AxisGridLine().foregroundStyle(Theme.borderLight)
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(ChartStyle.compactAxisAmount(amount))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            .redacted(reason: privacyOn ? .placeholder : [])
                    }
                }
            }
        }
        .frame(height: 220)
        // 点按 / 拖动读出选中月的资产 / 负债 / 净资产（读出条在 trendPanel 内）
        .chartXSelection(value: $trendSelection)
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

    /// 欠款 = 危险色「欠款 ¥…」；信用卡正余额标注「（有溢存）」。
    /// 金额单元格整体打码：accountRow 不再做容器级遮蔽（会连账户名一起遮）
    private func accountBalanceText(_ account: NetWorthAccount) -> some View {
        Group {
            if account.balance < 0 {
                Text("欠款 ¥" + Money.format(account.balance.absolute))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundColor(Theme.danger)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("¥" + Money.format(account.balance))
                    if account.type == .credit {
                        Text("（有溢存）")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(account.type == .credit ? Theme.income : Theme.text)
            }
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
