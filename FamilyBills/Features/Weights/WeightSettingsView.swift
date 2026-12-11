import SwiftUI
import Charts

// 任务 B7 · 体重记录（移植 Web 端 components/WeightManager.vue）
// 家庭共享、每人每天一条（同日重记覆盖）、趋势双线（配方 b：x = 去重日期序号）。
// 体脂率由服务端按身体档案（Deurenberg 公式）在每次记体重时计算。

@MainActor
@Observable
final class WeightsModel {
    var items: [WeightItem] = []
    var profiles: [BodyProfile] = []
    var isLoading = false
    var loadError = ""

    // —— 记录表单（默认体重 = 上次记录值；日期默认今天，可补记）——
    var weightDraft = ""
    var recordDate = LedgerDate.parse(LedgerDate.today()) ?? Date()
    var isSaving = false

    // —— 身体档案 ——
    var heightDraft = ""
    var gender = "MALE"
    var ageDraft = ""
    var isProfileSaving = false
    var profileError = ""
    /// 折叠态：首次加载时定态（已设档案收起、未设展开），用户手动切换后不再干预
    var profileOpen = true
    @ObservationIgnored var profileTouched = false

    // —— 派生缓存：applyResponse 里一次性算好，body 渲染 / 按键零排序零映射 ——
    /// 关键指标摘要（按家庭成员顺序）
    private(set) var memberSummaries: [WeightMemberSummary] = []
    /// 全部记录去重后的升序日期（图表 x 轴）
    private(set) var dedupedDates: [String] = []
    /// 每位成员一条折线的图表系列（点值已转 Double，绘图零转换）
    private(set) var chartSeries: [WeightSeries] = []
    /// 明细列表（按日期降序）
    private(set) var descendingHistory: [WeightItem] = []

    /// 使在途 load 过期（记录 / 删除后旧响应不得回写）
    @ObservationIgnored private var generation = 0

    /// 记录按日期升序
    nonisolated private static func sortedAscending(_ list: [WeightItem]) -> [WeightItem] {
        list.sorted { $0.recordedOn < $1.recordedOn }
    }

    @MainActor func load(_ app: AppModel) async {
        generation += 1
        let request = generation
        isLoading = true
        loadError = ""
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let data = try await app.services.weights.list()
            guard request == generation else { return }
            applyResponse(data, userID: app.session.user?.id ?? 0,
                          syncProfile: true, members: app.session.members)
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
        }
    }

    /// 记下（20–500 kg；日期 ≤ 今天，同一天覆盖）
    @MainActor func record(_ app: AppModel) async {
        let trimmed = weightDraft.trimmingCharacters(in: .whitespaces)
        guard let value = Money.parse(trimmed), value >= 20, value <= 500 else {
            app.toast.show("请输入 20–500 之间的体重", style: .warning)
            return
        }
        let dateText = LedgerDate.string(from: recordDate)
        let today = LedgerDate.today()
        guard dateText >= "1900-01-01", dateText <= today else {
            app.toast.show("记录日期须在今天及之前", style: .warning)
            return
        }
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        generation += 1
        do {
            let data = try await app.services.weights.record(WeightRecordRequest(
                weightKg: Money.plain(value),
                recordedOn: dateText == today ? nil : dateText))
            let userID = app.session.user?.id ?? 0
            applyResponse(data, userID: userID, syncProfile: false,
                          members: app.session.members)
            weightDraft = Money.compact(value)
            recordDate = LedgerDate.parse(today) ?? Date()
            // 每次记录后立即反馈体脂率（有档案才有）
            let mine = WeightsModel.sortedAscending(data.items).last(where: { $0.memberId == userID })
            if let fat = mine?.bodyFatPct {
                app.toast.success("已记录 · 体脂 " + Money.compact(fat) + "%")
            } else {
                app.toast.success("已记录")
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
        }
    }

    /// 删除本人的一条记录
    @MainActor func deleteRecord(_ app: AppModel, _ item: WeightItem) async {
        guard !isSaving else { return }
        generation += 1
        do {
            let data = try await app.services.weights.delete(id: item.id)
            applyResponse(data, userID: app.session.user?.id ?? 0,
                          syncProfile: false, members: app.session.members)
            app.toast.success("已删除")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
        }
    }

    /// 身体档案（身高 80–250 / 年龄 10–100，仅本人）保存后重载（历史体脂率按新档案重算）
    @MainActor func saveProfile(_ app: AppModel) async {
        let heightText = heightDraft.trimmingCharacters(in: .whitespaces)
        guard let height = Int(heightText), height >= 80, height <= 250 else {
            profileError = "身高须为 80–250 的整数厘米"
            return
        }
        let ageText = ageDraft.trimmingCharacters(in: .whitespaces)
        guard let age = Int(ageText), age >= 10, age <= 100 else {
            profileError = "年龄须为 10–100 的整数"
            return
        }
        guard !isProfileSaving else { return }
        isProfileSaving = true
        profileError = ""
        defer { isProfileSaving = false }
        do {
            try await app.services.weights.saveProfile(
                BodyProfileRequest(heightCm: height, gender: gender, age: age))
            app.toast.success("身体档案已保存")
            await load(app)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            profileError = APIError.message(error)
        }
    }

    // MARK: - 内部

    private func applyResponse(_ data: WeightResponse, userID: Int,
                               syncProfile: Bool, members: [Member]) {
        items = data.items
        profiles = data.profiles ?? []
        rebuildDerivedData(members: members)
        // 默认体重 = 上次记录值：日常只需微调小数，不用每次重输
        if weightDraft.isEmpty {
            let mine = WeightsModel.sortedAscending(items).last(where: { $0.memberId == userID })
            if let mine {
                weightDraft = Money.compact(mine.weightKg)
            }
        }
        if syncProfile {
            syncProfileForm(userID: userID)
        }
    }

    /// 一次性算好全部派生数据（摘要 / 图表系列 / 去重日期 / 降序明细），
    /// 之后 body 无论渲染多少次、表单敲多少个字都只读缓存
    private func rebuildDerivedData(members: [Member]) {
        let sorted = WeightsModel.sortedAscending(items)

        // 去重升序日期（x 轴）
        var seenDates = Set<String>()
        var dates: [String] = []
        for item in sorted where !seenDates.contains(item.recordedOn) {
            seenDates.insert(item.recordedOn)
            dates.append(item.recordedOn)
        }
        dedupedDates = dates

        // 关键指标摘要：每位有记录的成员 → 起始 / 当前 / 变化 / 最新体脂率
        memberSummaries = members.compactMap { member -> WeightMemberSummary? in
            let records = sorted.filter { $0.memberId == member.id }
            guard let first = records.first, let last = records.last else { return nil }
            let change = (last.weightKg - first.weightKg).rounded(toPlaces: 1)
            // 最新一条带体脂率的记录（旧记录可能没有）
            let fat = records.reversed().first(where: { $0.bodyFatPct != nil })?.bodyFatPct
            let profile = profiles.first(where: { $0.memberId == member.id })
            let band = fat.map { fatBand($0, gender: profile?.gender ?? "MALE") }
            return WeightMemberSummary(memberID: member.id, nickname: member.nickname,
                                       start: first.weightKg, current: last.weightKg,
                                       currentOn: last.recordedOn, change: change,
                                       fat: fat, fatBand: band)
        }

        // 图表系列：每位成员一条折线；颜色按下标（0 → 品牌绿，其余 → 青蓝）。
        // 成员头像用的金 / 玫色面积填充发灰，折线图里不用
        let lineColors: [Color] = [Theme.primary, Theme.income, Theme.beneficiaryChild, Theme.memberPartner]
        chartSeries = members.enumerated().compactMap { index, member -> WeightSeries? in
            let records = sorted.filter { $0.memberId == member.id }
            guard !records.isEmpty else { return nil }
            let byDate = Dictionary(records.map { ($0.recordedOn, $0.weightKg) },
                                    uniquingKeysWith: { first, _ in first })
            let points = dates.enumerated().compactMap { position, date -> WeightChartPoint? in
                guard let value = byDate[date] else { return nil }
                return WeightChartPoint(index: position, value: value.doubleValue)
            }
            guard !points.isEmpty else { return nil }
            return WeightSeries(memberID: member.id, nickname: member.nickname,
                                color: lineColors[index % lineColors.count],
                                points: points)
        }

        // 明细：按日期降序
        descendingHistory = items.sorted { $0.recordedOn > $1.recordedOn }
    }

    private func syncProfileForm(userID: Int) {
        let profile = profiles.first(where: { $0.memberId == userID })
        heightDraft = profile.map { String($0.heightCm) } ?? ""
        gender = profile?.gender ?? "MALE"
        ageDraft = profile.map { String($0.age) } ?? ""
        if !profileTouched {
            profileOpen = (profile == nil)
        }
    }

    // MARK: - 体脂等级

    /// MALE [10, 20, 25] / FEMALE [18, 25, 30]
    private func fatBand(_ pct: Decimal, gender: String) -> FatBand {
        let bands: [Int] = gender == "FEMALE" ? [18, 25, 30] : [10, 20, 25]
        if pct < Decimal(bands[0]) { return FatBand(label: "偏低", color: Theme.textMuted) }
        if pct < Decimal(bands[1]) { return FatBand(label: "正常", color: Theme.income) }
        if pct < Decimal(bands[2]) { return FatBand(label: "偏高", color: Theme.warning) }
        return FatBand(label: "偏高多", color: Theme.danger)
    }
}

/// 趋势图的单点（x = 去重日期列表里的序号；值直接存 Double，绘图零转换）
private struct WeightChartPoint: Hashable {
    let index: Int
    let value: Double
}

/// 一位成员的折线
private struct WeightSeries: Identifiable {
    let memberID: Int
    let nickname: String
    let color: Color
    let points: [WeightChartPoint]

    var id: Int { memberID }
}

/// 关键指标里一位成员的摘要
private struct WeightMemberSummary: Identifiable {
    let memberID: Int
    let nickname: String
    let start: Decimal
    let current: Decimal
    let currentOn: String
    let change: Decimal
    let fat: Decimal?
    let fatBand: FatBand?

    var id: Int { memberID }
}

/// 体脂等级（中文成人常用区间）
private struct FatBand: Hashable {
    let label: String
    let color: Color
}

@MainActor
struct WeightSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = WeightsModel()
    /// 待确认删除的本人记录（确认 Sheet）
    @State private var deleting: WeightItem?
    /// 明细分页大小：一次只布局一页，点「加载更多」追加
    @State private var historyLimit = 20

    private var myID: Int {
        app.session.user?.id ?? 0
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                if !model.loadError.isEmpty {
                    AsyncStateView(kind: .error, title: "体重记录没加载出来", message: model.loadError,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.load(app) } })
                        .cardSurface()
                } else if model.isLoading && model.items.isEmpty {
                    SkeletonListView(rows: 5)
                        .cardSurface()
                } else {
                    if !model.memberSummaries.isEmpty {
                        metricsCard
                    }
                    WeightRecordCard(model: model)
                    WeightProfileCard(model: model)
                    if model.items.isEmpty {
                        emptyState
                    } else {
                        trendCard
                        historyCard
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .navigationTitle(Route.weight.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(app)
        }
        .sheet(item: $deleting) { item in
            deleteSheet(item)
        }
    }

    // MARK: - 关键指标

    private var metricsCard: some View {
        PanelCard(title: "关键指标") {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(model.memberSummaries.enumerated()), id: \.element.id) { index, summary in
                    if index > 0 {
                        Rectangle()
                            .fill(Theme.borderLight)
                            .frame(height: 1)
                    }
                    memberSummary(summary)
                }
            }
        }
    }

    private func memberSummary(_ summary: WeightMemberSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(summary.nickname)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                changeText(summary)
            }
            numsRow(summary)
        }
        .padding(.vertical, 2)
    }

    /// 变化：减为好事（income 绿）、增为 danger 红、持平中性
    private func changeText(_ summary: WeightMemberSummary) -> some View {
        Group {
            if summary.change == 0 {
                Text("持平")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text((summary.change < 0 ? "−" : "+") + Money.compact(summary.change.absolute) + " kg").privacyRedacted()
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(summary.change < 0 ? Theme.income : Theme.danger)
            }
        }
        .monospacedDigit()
    }

    /// 起始 / 当前 / 体脂：三列等宽网格，每列是「小标题在上、数值在下」，各列上下对齐。
    /// （以前三列结构不同又按首行基线对齐，「起始」的数值会掉到下一行）
    @ViewBuilder
    private func numsRow(_ summary: WeightMemberSummary) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                metricCell("起始", value: Money.compact(summary.start))
                metricCell("当前", value: Money.compact(summary.current),
                           detail: String(summary.currentOn.suffix(5)))
                fatCell(summary)
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                metricCell("起始", value: Money.compact(summary.start))
                metricCell("当前", value: Money.compact(summary.current),
                           detail: String(summary.currentOn.suffix(5)))
                fatCell(summary)
            }
        }
    }

    private func metricCell(_ title: String, value: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).privacyRedacted()
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.textHeading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 体脂列；没有体脂数据时留空，保持三列宽度
    @ViewBuilder
    private func fatCell(_ summary: WeightMemberSummary) -> some View {
        if let fat = summary.fat {
            VStack(alignment: .leading, spacing: 4) {
                Text("体脂")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Money.compact(fat) + "%").privacyRedacted()
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textHeading)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if let band = summary.fatBand {
                        Text(band.label)
                            .font(.caption2)
                            .foregroundStyle(band.color)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Color.clear
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
    }

    // MARK: - 趋势

    @ViewBuilder
    private var trendCard: some View {
        let dates = model.dedupedDates
        PanelCard(title: "趋势", caption: "单位：kg") {
            if dates.count > 1 {
                VStack(alignment: .leading, spacing: 12) {
                    legend
                    trendChart(dates: dates)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.title)
                        .foregroundStyle(Theme.primary.opacity(0.4))
                    Text("已记录 1 天——再记一天，或把之前的体重补记进来，就能看到体重趋势线。")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
        }
    }

    private var legend: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(model.chartSeries) { series in
                    HStack(spacing: 4) {
                        Circle()
                            .fill(series.color)
                            .frame(width: 8, height: 8)
                        Text(series.nickname)
                            .font(.caption2)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    .fixedSize()
                }
            }
        }
    }

    /// 配方 (b)：面积渐变 + 折线 + 数据点；缺失日直接跳过（同 Web 的 connectNulls）；每位成员一个系列，面积不堆叠
    private func trendChart(dates: [String]) -> some View {
        Chart {
            ForEach(model.chartSeries) { series in
                // 超过 40 天时隐藏数据点标记（面积 + 折线已足够），一屏内保持轻量
                ForEach(dates.count <= 40 ? series.points : [], id: \.index) { point in
                    // AreaMark 默认堆叠：两位成员的面积会叠在一起。按成员分成不同的系列，并且不堆叠
                    AreaMark(x: .value("x", Double(point.index)),
                             y: .value("体重", point.value),
                             series: .value("成员", series.memberID),
                             stacking: .unstacked)
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(.linearGradient(
                            colors: [series.color.opacity(0.25), .clear],
                            startPoint: .top, endPoint: .bottom))
                    // 折线同样按成员分系列：否则两位成员的线首尾会硬连成一条大斜线
                    LineMark(x: .value("x", Double(point.index)),
                             y: .value("体重", point.value),
                             series: .value("成员", series.memberID))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .foregroundStyle(series.color)
                    PointMark(x: .value("x", Double(point.index)),
                              y: .value("体重", point.value))
                        .foregroundStyle(series.color)
                        .symbolSize(30)
                }
            }
        }
        // Y 轴不从 0 起步：54–90 kg 的区间才能舒展展开，趋势变化一目了然
        .chartYScale(domain: .automatic(includesZero: false))
        // 两侧各留 0.3 的边距，最右的数据点不贴边
        .chartXScale(domain: -0.3...Double(max(dates.count - 1, 1)) + 0.3)
        .chartXAxis {
            // 刻度按天数自适应：始终约 6 个标签，天数多时不挤成一团
            AxisMarks(values: stride(from: 0, to: dates.count, by: max(1, dates.count / 6)).map { Double($0) }) { value in
                AxisValueLabel {
                    if let i = value.as(Double.self), dates.indices.contains(Int(i)) {
                        Text(dates[Int(i)].suffix(5))
                    }
                }
            }
        }
        .chartYAxis {
            // 数值标在左边；放右边会压住最右的数据点
            AxisMarks(position: .leading) {
                AxisGridLine().foregroundStyle(Theme.borderLight)
                AxisValueLabel()
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .chartLegend(.hidden)
        .frame(height: 220)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 明细

    /// 明细分页展示：先布局前 20 行，点「加载更多」再追加，长列表首帧不卡
    private var historyCard: some View {
        let history = model.descendingHistory
        return PanelCard(title: "明细", caption: "\(String(history.count)) 条") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(history.prefix(historyLimit)) { item in
                    historyRow(item)
                }
                if history.count > historyLimit {
                    Button {
                        historyLimit += 20
                    } label: {
                        Text("加载更多（还有 \(String(history.count - historyLimit)) 条）")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    @ViewBuilder
    private func historyRow(_ item: WeightItem) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(item.recordedOn)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
            Text(item.nickname)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(historyValue(item))
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
            if item.memberId == myID {
                Button {
                    deleting = item
                } label: {
                    Image(systemName: "trash")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 32, minHeight: 44)
                .accessibilityLabel("删除 " + item.recordedOn + " 的体重记录")
            } else {
                Color.clear
                    .frame(width: 32, height: 1)
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
        }
    }

    /// "75 kg · 体脂 22%"
    private func historyValue(_ item: WeightItem) -> String {
        var text = Money.compact(item.weightKg) + " kg"
        if let fat = item.bodyFatPct {
            text += " · 体脂 " + Money.compact(fat) + "%"
        }
        return text
    }

    // MARK: - 空态 / 删除确认

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "figure.activity")
                .font(.largeTitle)
                .foregroundStyle(Theme.textFaint)
            Text("记录第一天的体重开始追踪")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .cardSurface()
    }

    private func deleteSheet(_ item: WeightItem) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Text("删除这条记录？")
                    .font(.headline)
                    .foregroundStyle(Theme.textHeading)
                Spacer(minLength: 8)
                Button {
                    deleting = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("关闭")
            }
            Text(item.recordedOn + " · " + item.nickname + " · " + Money.compact(item.weightKg) + " kg").privacyRedacted()
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 10) {
                Button {
                    deleting = nil
                } label: {
                    Text("取消")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                Button {
                    let target = item
                    deleting = nil
                    Task { await model.deleteRecord(app, target) }
                } label: {
                    Text("删除")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass(.regular.tint(Theme.danger)))
            }
        }
        .padding(16)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 记录卡（独立子视图：按键只重算自己）

@MainActor
private struct WeightRecordCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app

    /// 记录日期下限 1900-01-01：只解析一次
    private static let minRecordDate = LedgerDate.parse("1900-01-01") ?? Date.distantPast

    /// 今天 00:00（Asia/Shanghai 口径）
    private var todayDate: Date {
        LedgerDate.parse(LedgerDate.today()) ?? Date()
    }

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 10) {
                AmountField("体重（kg）", text: Binding(
                    get: { model.weightDraft },
                    set: { model.weightDraft = String($0.prefix(11)) }
                ), placeholder: "如 75.2")
                DateField("记录日期", date: Binding(
                    get: { model.recordDate },
                    set: { model.recordDate = $0 }
                ), in: Self.minRecordDate ... todayDate)
                Button {
                    Task { await model.record(app) }
                } label: {
                    HStack(spacing: 8) {
                        if model.isSaving {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text("记下")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.onPrimary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .disabled(model.isSaving || model.weightDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                Text("重记同一天直接覆盖；改日期可补记历史")
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }
}

// MARK: - 身体档案卡（独立子视图：档案表单按键只重算自己）

@MainActor
private struct WeightProfileCard: View {
    @Bindable var model: WeightsModel
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var myID: Int {
        app.session.user?.id ?? 0
    }

    private var myProfile: BodyProfile? {
        model.profiles.first(where: { $0.memberId == myID })
    }

    var body: some View {
        PanelCard {
            DisclosureGroup(isExpanded: Binding(
                get: { model.profileOpen },
                set: {
                    model.profileOpen = $0
                    model.profileTouched = true
                }
            )) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("体脂率按身高·性别·年龄估算（Deurenberg 公式），每次记体重自动计算")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    profileFields
                    if !model.profileError.isEmpty {
                        Text(model.profileError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("修改档案后，历史记录会按新档案重新计算体脂率。")
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 10)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "ruler")
                        .font(.subheadline)
                        .foregroundStyle(Theme.primary)
                    Text("身体档案")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 8)
                    Text(profileSummary)
                        .font(.caption)
                        .foregroundStyle(myProfile == nil ? Theme.primary : Theme.textMuted)
                        .lineLimit(1)
                }
            }
        }
    }

    private var profileSummary: String {
        if let profile = myProfile {
            return "\(String(profile.heightCm))cm · " + (profile.gender == "MALE" ? "男" : "女") + " · \(String(profile.age)) 岁"
        }
        return "去设置，解锁体脂率"
    }

    @ViewBuilder
    private var profileFields: some View {
        let heightField = VStack(alignment: .leading, spacing: 5) {
            Text("身高（cm）")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("178", text: Binding(
                get: { model.heightDraft },
                set: { model.heightDraft = String($0.prefix(3)) }
            ))
            .font(.body)
            .monospacedDigit()
            .keyboardType(.numberPad)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .accessibilityLabel("身高（厘米）")
        }
        let genderField = VStack(alignment: .leading, spacing: 5) {
            Text("性别")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            Picker("性别", selection: Binding(
                get: { model.gender },
                set: { model.gender = $0 }
            )) {
                Text("男").tag("MALE")
                Text("女").tag("FEMALE")
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .accessibilityLabel("性别")
        }
        let ageField = VStack(alignment: .leading, spacing: 5) {
            Text("年龄（岁）")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            TextField("34", text: Binding(
                get: { model.ageDraft },
                set: { model.ageDraft = String($0.prefix(3)) }
            ))
            .font(.body)
            .monospacedDigit()
            .keyboardType(.numberPad)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .accessibilityLabel("年龄（岁）")
        }
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                heightField
                genderField
                ageField
                saveProfileButton
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    heightField
                    genderField
                    ageField
                }
                saveProfileButton
            }
        }
    }

    private var saveProfileButton: some View {
        Button {
            Task { await model.saveProfile(app) }
        } label: {
            HStack(spacing: 8) {
                if model.isProfileSaving {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(myProfile == nil ? "保存" : "更新")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.onPrimary)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(model.isProfileSaving)
    }
}
