import SwiftUI

// 任务 B7 · 体重记录主页面组装（关键指标、卡片组装与历史明细列表）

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
                if let offlineSince = model.offlineSince {
                    ErrorBanner(message: "当前为离线数据 · 缓存于 " + LedgerDate.clockTime(offlineSince) + "，可能不是最新。",
                                actionTitle: "重新加载",
                                action: { Task { await model.load(app) } })
                } else if !model.loadError.isEmpty && !model.items.isEmpty {
                    ErrorBanner(message: model.loadError + " 当前保留上次结果。",
                                actionTitle: "重试",
                                action: { Task { await model.load(app) } })
                }
                if !model.loadError.isEmpty && model.items.isEmpty {
                    AsyncStateView(kind: .error, title: "体重记录没加载出来", message: model.loadError,
                                   actionTitle: "重新加载",
                                   action: { Task { await model.load(app) } })
                        .cardSurface()
                } else if model.isInitialPending {
                    SkeletonListView(rows: 5)
                        .cardSurface()
                } else {
                    if !model.memberSummaries.isEmpty {
                        metricsCard
                    }
                    WeightRecordCard(model: model)
                    WeightProfileCard(model: model)
                    WeightHealthSyncCard(model: model)
                    if model.items.isEmpty {
                        emptyState
                    } else {
                        WeightTrendCard(model: model, myID: myID)
                        historyCard
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Route.weight.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.hydrateFromCache(app)
        }
        .task {
            await model.load(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .confirmationDialog(
            "删除这条记录？",
            isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let deleting {
                    Task { await model.deleteRecord(app, deleting) }
                }
                self.deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            // 系统弹窗上的 .privacyRedacted() 不生效（弹窗脱离视图环境），隐私模式下直接换脱敏文案
            if let deleting {
                if app.settings.privacyOn {
                    Text("删除这条记录后将从趋势与明细中移除。")
                } else {
                    Text(deleting.recordedOn + " · " + deleting.nickname + " · "
                         + Money.compact(deleting.weightKg) + " kg")
                }
            }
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

    /// 起始 / 当前 / 体脂：三列等宽网格，每列是「小标题在上、数值在下」，各列上下对齐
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
                .privacyRedacted()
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
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("删除 " + item.recordedOn + " 的体重记录")
            } else {
                Color.clear
                    .frame(width: 44, height: 1)
            }
        }
        .padding(.vertical, 8)
        // 行间细分隔线；第一行上面不再画线（与卡片标题距离更自然）
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
                .opacity(model.descendingHistory.first?.id == item.id ? 0 : 1)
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

    // MARK: - 空态

    private var emptyState: some View {
        AsyncStateView(kind: .empty, title: "记录第一天的体重开始追踪")
            .cardSurface()
    }
}
