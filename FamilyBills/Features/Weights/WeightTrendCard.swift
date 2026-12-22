import SwiftUI
import Charts

/// 趋势图按数据与选中成员预计算的只读快照：拖拽手势高频帧只读缓存，不再反复过滤、排序与算刻度
private struct WeightTrendCache {
    let revision: Int
    let visibleSeries: [WeightSeries]
    let hasCurve: Bool
    let recordedIndices: [Int]
    let yMin: Double
    let yMax: Double
    let yTicks: [Double]
    let yLower: Double
    let yUpper: Double
    let minX: Int
    let maxX: Int
    let xLower: Double
    let xUpper: Double
    let xTicks: [Int]
    let areaPoints: [WeightChartPoint]
    let areaColor: Color
    let showAllDots: Bool
    let baseDisplaySeries: [WeightDisplaySeries]
    let pointsBySeriesAndIndex: [Int: [Int: WeightChartPoint]]
    let readoutsByIndex: [Int: [WeightPointReadout]]
    let latestReadouts: [WeightPointReadout]
}

/// 体重趋势卡：成员筛选胶囊、顶部读数摘要、自适应 Y 轴折线图与点按/划动交互
@MainActor
struct WeightTrendCard: View {
    let model: WeightsModel
    let myID: Int

    @Environment(AppModel.self) private var app
    /// 趋势图当前筛选成员（nil = 全部；多人家庭首次加载默认聚焦本人，避免跨成员大跨度压平曲线）
    @State private var selectedMemberID: Int?
    /// 是否已完成过默认成员聚焦（用户手动切到「全部」后不再覆盖）
    @State private var memberFilterInitialized: Bool
    /// 图表交互选中 X 坐标（chartXSelection）
    @State private var selectedChartX: Double? = nil
    /// 抬手后保留最近一次点选的日期索引，方便从容看数值
    @State private var pinnedDateIndex: Int? = nil
    /// 随 chartDataRevision 与 selectedMemberID 刷新的图表派生缓存
    @State private var cache: WeightTrendCache

    init(model: WeightsModel, myID: Int) {
        self.model = model
        self.myID = myID
        let initial = Self.resolveDefaultMemberFilter(
            series: model.chartSeries,
            myID: myID,
            alreadyInitialized: false,
            currentSelection: nil
        )
        _selectedMemberID = State(initialValue: initial.selectedMemberID)
        _memberFilterInitialized = State(initialValue: initial.initialized)
        _cache = State(initialValue: Self.buildCache(
            revision: model.chartDataRevision,
            series: model.chartSeries,
            dates: model.dedupedDates,
            selectedMemberID: initial.selectedMemberID
        ))
    }

    var body: some View {
        let dates = model.dedupedDates
        let activeIndex = resolveActiveIndex(recordedIndices: cache.recordedIndices)

        PanelCard(title: "趋势", caption: "单位：kg") {
            if dates.count > 1 && !cache.visibleSeries.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if model.chartSeries.count > 1 {
                        memberFilterBar
                    }
                    if cache.hasCurve {
                        trendHighlightHeader(dates: dates, activeIndex: activeIndex)
                        trendChart(dates: dates, activeIndex: activeIndex)
                    } else {
                        singleDayHint(text: "当前筛选成员仅记录 1 天——再记一天，或切到「全部」查看家庭趋势。")
                    }
                }
                .onChange(of: selectedChartX) { _, next in
                    if let next, let snapped = Self.nearestIndex(to: next, in: cache.recordedIndices) {
                        pinnedDateIndex = snapped
                    }
                }
                .sensoryFeedback(.selection, trigger: activeIndex)
            } else if dates.count > 1 {
                // 日期多于一天却没有任何可绘制的成员序列（理论上已被模型兜底拦下）：
                // 不再误报「已记录 1 天」
                singleDayHint(text: "记录还没同步到家庭成员，下拉刷新后再试试。")
            } else {
                singleDayHint(text: "已记录 1 天——再记一天，或把之前的体重补记进来，就能看到体重趋势线。")
            }
        }
        // 这三个触发器必须挂外层 PanelCard：分支条件读的是 cache（@State 快照），
        // 初始缓存为空时分支内容永不出现，挂在里面的话重建触发器也永远不会挂上——图表死锁在空态
        .onChange(of: selectedMemberID) { _, nextMemberID in
            selectedChartX = nil
            pinnedDateIndex = nil
            rebuildCache(selectedMemberID: nextMemberID)
        }
        .onChange(of: model.chartDataRevision) { _, _ in
            selectedChartX = nil
            pinnedDateIndex = nil
            syncDefaultMemberFilterAndRebuild()
        }
        .onAppear {
            if cache.revision != model.chartDataRevision {
                syncDefaultMemberFilterAndRebuild()
            }
        }
    }

    private func syncDefaultMemberFilterAndRebuild() {
        let next = Self.resolveDefaultMemberFilter(
            series: model.chartSeries,
            myID: myID,
            alreadyInitialized: memberFilterInitialized,
            currentSelection: selectedMemberID
        )
        memberFilterInitialized = next.initialized
        if selectedMemberID != next.selectedMemberID {
            selectedMemberID = next.selectedMemberID
        }
        rebuildCache(selectedMemberID: next.selectedMemberID)
    }

    private func rebuildCache(selectedMemberID: Int?) {
        cache = Self.buildCache(
            revision: model.chartDataRevision,
            series: model.chartSeries,
            dates: model.dedupedDates,
            selectedMemberID: selectedMemberID
        )
    }

    private func singleDayHint(text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.xyaxis.line")
                .font(.title)
                .foregroundStyle(Theme.primary.opacity(0.4))
            Text(text)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    /// 成员切换胶囊（兼具图例与 Y 轴聚焦：多人差距大时点单人即可放大观察细节波动）
    private var memberFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.chartSeries) { series in
                    memberFilterChip(
                        title: series.nickname,
                        dotColor: series.color,
                        isSelected: selectedMemberID == series.memberID
                    ) {
                        withAnimation(.snappy) { selectedMemberID = series.memberID }
                    }
                }
                memberFilterChip(title: "全部", dotColor: nil, isSelected: selectedMemberID == nil) {
                    withAnimation(.snappy) { selectedMemberID = nil }
                }
            }
        }
    }

    private func memberFilterChip(
        title: String,
        dotColor: Color?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                Text(title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.textHeading : Theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isSelected ? Theme.panel : Theme.insetBackground)
                    .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0), radius: 2, x: 0, y: 1)
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Theme.border : Color.clear, lineWidth: 0.5)
            )
            // 胶囊外观不变，命中区扩到 44pt
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 顶部健康风数值读数：点按/划动点位时展示该日精确体重、较前次变化与体脂
    private func trendHighlightHeader(
        dates: [String],
        activeIndex: Int?
    ) -> some View {
        let rangeText = "区间 \(ChartStyle.compactDecimalValue(cache.yMin)) – \(ChartStyle.compactDecimalValue(cache.yMax)) kg"

        return VStack(alignment: .leading, spacing: 4) {
            if let index = activeIndex, dates.indices.contains(index) {
                let readouts = cache.readoutsByIndex[index] ?? []
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(dates[index])
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Button {
                        withAnimation(.snappy) {
                            pinnedDateIndex = nil
                            selectedChartX = nil
                        }
                    } label: {
                        Text("重置")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Theme.primary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if cache.visibleSeries.count == 1, let item = readouts.first {
                    singlePointHero(item)
                } else {
                    // 点选态下所有成员读的是同一天，无需再标日期
                    multiPointReadout(readouts, showsDate: false)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(rangeText)
                        .privacyRedacted()
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text("点按曲线查看数值")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                }

                if cache.visibleSeries.count == 1, let item = cache.latestReadouts.first {
                    singlePointHero(item, suffix: "最新 · \(String(item.point.date.suffix(5)))")
                } else {
                    // 未点选时各成员最新记录日期不同：逐个标上日期，避免「谁是谁的数」对不上
                    multiPointReadout(cache.latestReadouts, showsDate: true)
                }
            }
        }
    }

    private func singlePointHero(_ item: WeightPointReadout, suffix: String? = nil) -> some View {
        let privacyOn = app.settings.privacyOn
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Money.compact(item.point.weightKg) + " kg")
                    .privacyRedacted()
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textHeading)
                    .contentTransition(.numericText())
                if let suffix {
                    Text(suffix)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                }
            }

            HStack(spacing: 8) {
                if let delta = item.point.deltaFromPrevious {
                    if delta == 0 {
                        // 「持平」也暴露了「和上次一样」：隐私模式下随数值一起打码
                        Text("较前次持平")
                            .foregroundStyle(Theme.textSecondary)
                            .redacted(reason: privacyOn ? .placeholder : [])
                    } else {
                        let sign = delta < 0 ? "−" : "+"
                        Text("较前次 " + sign + Money.compact(delta.absolute) + " kg")
                            .privacyRedacted()
                            .foregroundStyle(delta < 0 ? Theme.income : Theme.danger)
                    }
                } else if item.point.bodyFatPct == nil {
                    Text("首条记录")
                        .foregroundStyle(Theme.textMuted)
                }
                if let fat = item.point.bodyFatPct {
                    Text("体脂 " + Money.compact(fat) + "%")
                        .privacyRedacted()
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .font(.caption)
            .monospacedDigit()
        }
    }

    /// 多成员读数行；showsDate = 逐个标注记录日期（各成员最新日期不同时用）
    private func multiPointReadout(_ readouts: [WeightPointReadout], showsDate: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(readouts) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Circle()
                            .fill(item.color)
                            .frame(width: 7, height: 7)
                        Text(item.nickname)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                        Text(Money.compact(item.point.weightKg) + " kg")
                            .privacyRedacted()
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.textHeading)
                        if let fat = item.point.bodyFatPct {
                            Text(Money.compact(fat) + "%")
                                .privacyRedacted()
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(Theme.textMuted)
                        }
                        if showsDate {
                            Text("· " + String(item.point.date.suffix(5)))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(Theme.textMuted)
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    /// 体重趋势图：自适应 Y 轴区间（不从 0 起步）、单人带贴底渐变面积、点按/划动标线与气泡读数
    private func trendChart(
        dates: [String],
        activeIndex: Int?
    ) -> some View {
        let privacyOn = app.settings.privacyOn
        let focusMarks: [Int] = activeIndex.map { [$0] } ?? []
        let displaySeries = resolveDisplaySeries(activeIndex: activeIndex)
        let calloutAlignment = resolveCalloutAlignment(activeIndex: activeIndex)
        let calloutText = activeIndex.map { pointCalloutText(at: $0, dates: dates) } ?? ""

        return Chart {
            // 选中点位竖向标线 + 紧贴点位上方的轻量数值胶囊
            ForEach(focusMarks, id: \.self) { selected in
                RuleMark(x: .value("选中", Double(selected)))
                    .foregroundStyle(Theme.chartSelectionLine)
                    .lineStyle(ChartStyle.selectionLineStyle)
                    .annotation(position: .top, alignment: calloutAlignment, spacing: 4) {
                        Text(calloutText)
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.chartCapsuleForeground)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(Theme.chartCapsuleBackground)
                            )
                            .privacyRedacted()
                    }
            }

            // 单人视角使用 yStart = yLower 的面积渐变（不再把 Y 轴拉回 0）；
            // .monotone 单调三次插值：平滑且绝不越过实际极值，避免在紧凑 Y 轴下刺穿上下界
            ForEach(cache.areaPoints, id: \.index) { point in
                AreaMark(
                    x: .value("x", Double(point.index)),
                    yStart: .value("基线", cache.yLower),
                    yEnd: .value("体重", point.value)
                )
                .interpolationMethod(.monotone)
                .foregroundStyle(ChartStyle.areaGradient(tint: cache.areaColor))
            }

            ForEach(displaySeries) { item in
                ForEach(item.series.points, id: \.index) { point in
                    LineMark(
                        x: .value("x", Double(point.index)),
                        y: .value("体重", point.value),
                        series: .value("成员", item.series.memberID)
                    )
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: ChartStyle.lineWidth, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(item.series.color)
                }

                ForEach(item.dotPoints, id: \.index) { point in
                    let isSelected = activeIndex == point.index
                    PointMark(
                        x: .value("x", Double(point.index)),
                        y: .value("体重", point.value)
                    )
                    .foregroundStyle(item.series.color)
                    .symbolSize(isSelected ? 82 : 28)
                }
            }

            // X 轴日期标签：挂透明标线的底部注释上，按标线水平居中（原因见 ChartMonthLabel 的说明）
            ForEach(cache.xTicks, id: \.self) { tick in
                let label = dates.indices.contains(tick) ? String(dates[tick].suffix(5)) : ""
                RuleMark(x: .value("日期标签", Double(tick)))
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
                            .foregroundStyle(activeIndex == tick ? Theme.textHeading : Theme.textMuted)
                    }
            }
        }
        .chartYScale(domain: cache.yLower...cache.yUpper)
        .chartXScale(domain: cache.xLower...cache.xUpper)
        // X 轴标签由 Chart 里透明标线的底部注释画（见上）：系统轴标签收掉，
        // 绘图区底部留出标签行的高度，注释正好落在这段留白里
        .chartXAxis(.hidden)
        .chartPlotStyle { plotArea in
            plotArea.padding(.bottom, ChartStyle.xLabelAreaHeight)
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: cache.yTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: ChartStyle.gridLineWidth))
                    .foregroundStyle(Theme.chartGrid)
                AxisValueLabel {
                    if let kg = value.as(Double.self) {
                        Text(ChartStyle.compactDecimalValue(kg))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textMuted)
                            // 隐私模式下 Y 轴体重刻度打码（按任务约定用本地 privacyOn 直控 .redacted）
                            .redacted(reason: privacyOn ? .placeholder : [])
                    }
                }
            }
        }
        .chartXSelection(value: $selectedChartX)
        .chartLegend(.hidden)
        .padding(.top, 18)
        .frame(height: 236)
        .frame(maxWidth: .infinity)
        // 读屏摘要：一句话说清成员数 / 记录天数 / 最新值；隐私模式下整图隐藏，数值不被读出
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chartAccessibilitySummary(dates: dates))
        .accessibilityHidden(privacyOn)
    }

    /// 图表的读屏摘要（隐私模式已隐藏整图，此处才敢带最新数值）
    private func chartAccessibilitySummary(dates: [String]) -> String {
        var text = "体重趋势折线图，" + String(cache.visibleSeries.count) + " 位成员、"
            + String(cache.recordedIndices.count) + " 个记录日"
        if cache.visibleSeries.count == 1, let latest = cache.visibleSeries.first?.points.last,
           dates.indices.contains(latest.index) {
            text += "，最新 " + String(dates[latest.index].suffix(5))
                + " " + Money.compact(latest.weightKg) + " kg"
        }
        return text
    }

    // MARK: - 趋势交互辅助（只读缓存，O(1)）

    private func resolveActiveIndex(recordedIndices: [Int]) -> Int? {
        if let selectedChartX {
            return Self.nearestIndex(to: selectedChartX, in: recordedIndices)
        }
        if let pinnedDateIndex, cache.readoutsByIndex[pinnedDateIndex] != nil {
            return pinnedDateIndex
        }
        return nil
    }

    private func resolveDisplaySeries(activeIndex: Int?) -> [WeightDisplaySeries] {
        if cache.showAllDots {
            return cache.baseDisplaySeries
        }
        guard let activeIndex else {
            return cache.baseDisplaySeries
        }
        return cache.visibleSeries.map { series in
            let point = cache.pointsBySeriesAndIndex[series.memberID]?[activeIndex]
            return WeightDisplaySeries(series: series, dotPoints: point.map { [$0] } ?? [])
        }
    }

    private func resolveCalloutAlignment(activeIndex: Int?) -> Alignment {
        guard let active = activeIndex else { return .center }
        let span = Swift.max(cache.maxX - cache.minX, 1)
        let progress = Double(active - cache.minX) / Double(span)
        if progress < 0.25 { return .leading }
        if progress > 0.75 { return .trailing }
        return .center
    }

    private func pointCalloutText(at index: Int, dates: [String]) -> String {
        let readouts = cache.readoutsByIndex[index] ?? []
        let shortDate = dates.indices.contains(index) ? String(dates[index].suffix(5)) : ""
        if readouts.count == 1, let only = readouts.first {
            return "\(Money.compact(only.point.weightKg)) kg"
        }
        if readouts.count == 2 {
            return readouts.map { Money.compact($0.point.weightKg) }.joined(separator: " / ") + " kg"
        }
        return readouts.isEmpty ? shortDate : "\(String(readouts.count)) 人 · \(shortDate)"
    }

    // MARK: - 静态缓存构建（init 与 onChange 共用）

    private static func resolveDefaultMemberFilter(
        series: [WeightSeries],
        myID: Int,
        alreadyInitialized: Bool,
        currentSelection: Int?
    ) -> (selectedMemberID: Int?, initialized: Bool) {
        guard !alreadyInitialized, series.count > 1 else {
            return (currentSelection, alreadyInitialized)
        }
        if let mine = series.first(where: { $0.memberID == myID && $0.points.count > 1 }) {
            return (mine.memberID, true)
        }
        return (currentSelection, true)
    }

    private static func buildCache(
        revision: Int,
        series: [WeightSeries],
        dates: [String],
        selectedMemberID: Int?
    ) -> WeightTrendCache {
        let visible: [WeightSeries]
        if let selectedMemberID {
            let matched = series.filter { $0.memberID == selectedMemberID }
            visible = matched.isEmpty ? series : matched
        } else {
            visible = series
        }

        let hasCurve = visible.contains { $0.points.count > 1 }

        var indexSet = Set<Int>()
        var lo = Double.greatestFiniteMagnitude
        var hi = -Double.greatestFiniteMagnitude
        var minX = Int.max
        var maxX = Int.min
        var pointsBySeriesAndIndex: [Int: [Int: WeightChartPoint]] = [:]
        var readoutsByIndex: [Int: [WeightPointReadout]] = [:]
        var latestReadouts: [WeightPointReadout] = []

        for item in visible {
            var memberPoints: [Int: WeightChartPoint] = [:]
            memberPoints.reserveCapacity(item.points.count)
            for point in item.points {
                indexSet.insert(point.index)
                if point.value < lo { lo = point.value }
                if point.value > hi { hi = point.value }
                if point.index < minX { minX = point.index }
                if point.index > maxX { maxX = point.index }
                memberPoints[point.index] = point
                let readout = WeightPointReadout(
                    memberID: item.memberID,
                    nickname: item.nickname,
                    color: item.color,
                    point: point
                )
                readoutsByIndex[point.index, default: []].append(readout)
            }
            pointsBySeriesAndIndex[item.memberID] = memberPoints
            if let latest = item.points.last {
                latestReadouts.append(WeightPointReadout(
                    memberID: item.memberID,
                    nickname: item.nickname,
                    color: item.color,
                    point: latest
                ))
            }
        }

        let recordedIndices = indexSet.sorted()
        let yMin = lo <= hi ? lo : 0
        let yMax = lo <= hi ? hi : 1
        let yTicks = ChartStyle.niceRangeTicks(min: yMin, max: yMax, maxIntervals: 4)
        let yLower = yTicks.first ?? 0
        let yUpper = Swift.max(yTicks.last ?? (yLower + 2), yLower + 0.5)

        let resolvedMinX = minX <= maxX ? minX : 0
        let resolvedMaxX = minX <= maxX ? maxX : Swift.max(dates.count - 1, 1)
        let xLower = Double(resolvedMinX) - (resolvedMinX == resolvedMaxX ? 0.5 : 0.35)
        let xUpper = Double(resolvedMaxX) + (resolvedMinX == resolvedMaxX ? 0.5 : 0.35)
        let xTicks = xAxisTickIndices(minX: resolvedMinX, maxX: resolvedMaxX)

        let areaPoints: [WeightChartPoint] = visible.count == 1 ? (visible.first?.points ?? []) : []
        let areaColor = visible.first?.color ?? Theme.primary
        let showAllDots = (resolvedMaxX - resolvedMinX) <= 40
        let baseDisplaySeries: [WeightDisplaySeries] = visible.map { item in
            WeightDisplaySeries(series: item, dotPoints: showAllDots ? item.points : [])
        }

        return WeightTrendCache(
            revision: revision,
            visibleSeries: visible,
            hasCurve: hasCurve,
            recordedIndices: recordedIndices,
            yMin: yMin,
            yMax: yMax,
            yTicks: yTicks,
            yLower: yLower,
            yUpper: yUpper,
            minX: resolvedMinX,
            maxX: resolvedMaxX,
            xLower: xLower,
            xUpper: xUpper,
            xTicks: xTicks,
            areaPoints: areaPoints,
            areaColor: areaColor,
            showAllDots: showAllDots,
            baseDisplaySeries: baseDisplaySeries,
            pointsBySeriesAndIndex: pointsBySeriesAndIndex,
            readoutsByIndex: readoutsByIndex,
            latestReadouts: latestReadouts
        )
    }

    private static func nearestIndex(to target: Double, in sortedIndices: [Int]) -> Int? {
        guard let first = sortedIndices.first else { return nil }
        var best = first
        var bestDistance = abs(Double(first) - target)
        for candidate in sortedIndices {
            let distance = abs(Double(candidate) - target)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best
    }

    private static func xAxisTickIndices(minX: Int, maxX: Int) -> [Int] {
        let span = maxX - minX
        if span <= 0 { return [minX] }
        let step = Swift.max(1, Int(ceil(Double(span) / 4.0)))
        var ticks: [Int] = []
        var cursor = minX
        while cursor <= maxX {
            ticks.append(cursor)
            cursor += step
        }
        if let last = ticks.last, last != maxX {
            if maxX - last >= Swift.max(step / 2, 1) {
                ticks.append(maxX)
            } else {
                ticks[ticks.count - 1] = maxX
            }
        }
        return ticks
    }
}
