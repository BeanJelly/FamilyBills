import SwiftUI

// 任务 B8 · 待收回列表页（移植 views/ReceivablesView.vue，Route.receivables 目的地）。
// 类型 / 进度 / 只看逾期筛选 + 三格汇总 + 游标分页；点击行打开本地 Sheet 事项详情。

/// 进度文案与胶囊配色（Web 端 receivableProgressLabel + .progress-chip 系列 class）
enum ReceivableProgressLabel {
    /// 已取消 / 已收齐 / 部分收回 / 未收回
    static func text(progress: String, active: Bool) -> String {
        if !active || progress == APIConstants.progressCancelled { return "已取消" }
        if progress == APIConstants.progressSettled { return "已收齐" }
        if progress == APIConstants.progressPartial { return "部分收回" }
        return "未收回"
    }

    /// pending 中性 / partial 主色 / settled 收入色 / cancelled 中性（行上再压透明度）
    static func chipColors(progress: String, active: Bool) -> (background: Color, foreground: Color) {
        if !active || progress == APIConstants.progressCancelled {
            return (Theme.subtleBackground, Theme.textMuted)
        }
        if progress == APIConstants.progressSettled {
            return (Theme.primarySoft, Theme.income)
        }
        if progress == APIConstants.progressPartial {
            return (Theme.primarySoft, Theme.primary)
        }
        return (Theme.subtleBackground, Theme.textSecondary)
    }
}

// MARK: - 页面模型

@MainActor
@Observable
final class ReceivablesModel {
    /// "" = 全部类型 / REIMBURSEMENT / ADVANCE
    var kindFilter = ""
    /// open（默认）/ pending / partial / settled / cancelled / all
    var progressFilter = "open"
    var overdueOnly = false

    private(set) var items: [ReceivableListItem] = []
    private(set) var totals = ReceivableTotals(count: 0, outstanding: 0, overdueOutstanding: 0)
    private(set) var nextCursor: String?
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var error = ""
    /// 至少成功加载过一次（revision 联动刷新只对已加载的列表生效）
    private(set) var loaded = false

    @ObservationIgnored private var generation = 0
    /// 已并入列表的条目 id（跨页去重，翻页只做 O(pageSize) 追加；非观察字段）
    @ObservationIgnored private var seenIDs: Set<Int> = []

    var hasMore: Bool { nextCursor != nil }

    // MARK: - 列表

    @MainActor func load(_ app: AppModel, more: Bool = false) async {
        if more {
            guard !isLoading, !isLoadingMore, nextCursor != nil else { return }
        }
        generation += 1
        let request = generation
        if more {
            isLoadingMore = true
        } else {
            isLoading = true
            isLoadingMore = false
        }
        error = ""
        defer {
            if request == generation {
                isLoading = false
                isLoadingMore = false
            }
        }
        do {
            let page = try await app.services.settlement.receivables(
                kind: kindFilter.isEmpty ? nil : kindFilter,
                progress: progressFilter,
                overdue: overdueOnly ? true : nil,
                cursor: more ? nextCursor : nil,
                size: 20)
            guard request == generation else { return }
            totals = page.totals
            nextCursor = page.nextCursor
            loaded = true
            // 按 id 去重合并，保持出现顺序；翻页不再重建已有行的 order+byID
            if more {
                var appended: [ReceivableListItem] = []
                for item in page.items where !seenIDs.contains(item.id) {
                    seenIDs.insert(item.id)
                    appended.append(item)
                }
                items.append(contentsOf: appended)
            } else {
                var fresh: [ReceivableListItem] = []
                var ids: Set<Int> = []
                for item in page.items where !ids.contains(item.id) {
                    ids.insert(item.id)
                    fresh.append(item)
                }
                seenIDs = ids
                items = fresh
            }
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
        }
    }

    /// 筛选变化：清空列表与汇总后重新加载（同 Web 端 switchFilter）
    @MainActor func switchFilter(_ app: AppModel) async {
        items = []
        seenIDs = []
        nextCursor = nil
        totals = ReceivableTotals(count: 0, outstanding: 0, overdueOutstanding: 0)
        await load(app)
    }

    /// 详情 / 编辑器的写操作成功后（app.revision 变化）静默刷新
    @MainActor func reloadIfLoaded(_ app: AppModel) async {
        guard loaded else { return }
        await load(app)
    }
}

// MARK: - 页面

@MainActor struct ReceivablesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = ReceivablesModel()
    @State private var selectedItem: ReceivableListItem?

    var body: some View {
        ScrollView {
            // 惰性容器：汇总卡 + 筛选条 + 列表，长列表只物化可见行
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                summaryCard
                filterBar
                content
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Theme.pageBackground)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle(Route.receivables.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(app)
        }
        .onChange(of: model.kindFilter) { _, _ in
            Task { await model.switchFilter(app) }
        }
        .onChange(of: model.progressFilter) { _, _ in
            Task { await model.switchFilter(app) }
        }
        .onChange(of: model.overdueOnly) { _, _ in
            Task { await model.switchFilter(app) }
        }
        .onChange(of: app.revision) { _, _ in
            Task { await model.reloadIfLoaded(app) }
        }
        .sheet(item: $selectedItem) { item in
            ReceivableDetailSheet(item: item)
        }
    }

    // MARK: - 筛选胶囊条（导航栏放不下 3 个筛选控件，改为列表内的横向滚动胶囊）

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                kindFilterCapsule
                progressFilterCapsule
                overdueCapsule
            }
        }
    }

    /// 筛选胶囊：面板底 + 细描边；选中态主色浅底 + 主色字
    private func filterCapsuleLabel(_ text: String, selected: Bool,
                                    systemImage: String?, showsChevron: Bool) -> some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.footnote)
            }
            Text(text)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
        }
        .foregroundStyle(selected ? Theme.primary : Theme.textSecondary)
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(
            Capsule().fill(selected ? Theme.primarySoft : Theme.panel)
        )
        .overlay(
            Capsule().strokeBorder(selected ? Theme.primary : Theme.border, lineWidth: 1)
        )
    }

    private var kindFilterCapsule: some View {
        Menu {
            Picker("类型", selection: Binding(
                get: { model.kindFilter },
                set: { model.kindFilter = $0 }
            )) {
                Text("全部类型").tag("")
                Text("报销").tag(APIConstants.receivableReimbursement)
                Text("代垫").tag(APIConstants.receivableAdvance)
            }
        } label: {
            filterCapsuleLabel(kindLabel, selected: !model.kindFilter.isEmpty,
                               systemImage: nil, showsChevron: true)
        }
    }

    private var progressFilterCapsule: some View {
        Menu {
            Picker("进度", selection: Binding(
                get: { model.progressFilter },
                set: { model.progressFilter = $0 }
            )) {
                Text("未收齐（进行中）").tag("open")
                Text("未收回").tag("pending")
                Text("部分收回").tag("partial")
                Text("已收齐").tag("settled")
                Text("已取消").tag("cancelled")
                Text("全部").tag("all")
            }
        } label: {
            filterCapsuleLabel(progressLabel, selected: model.progressFilter != "open",
                               systemImage: nil, showsChevron: true)
        }
    }

    /// 「只看逾期」开关胶囊
    private var overdueCapsule: some View {
        Button {
            model.overdueOnly.toggle()
        } label: {
            filterCapsuleLabel("只看逾期",
                               selected: model.overdueOnly,
                               systemImage: model.overdueOnly
                                   ? "line.3.horizontal.decrease.circle.fill"
                                   : "line.3.horizontal.decrease.circle",
                               showsChevron: false)
        }
        .buttonStyle(.plain)
    }

    private var kindLabel: String {
        switch model.kindFilter {
        case APIConstants.receivableReimbursement: return "报销"
        case APIConstants.receivableAdvance: return "代垫"
        default: return "全部类型"
        }
    }

    private var progressLabel: String {
        switch model.progressFilter {
        case "open": return "未收齐（进行中）"
        case "pending": return "未收回"
        case "partial": return "部分收回"
        case "settled": return "已收齐"
        case "cancelled": return "已取消"
        default: return "全部"
        }
    }

    // MARK: - 汇总卡

    private var summaryCard: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 8) {
                // 无障碍大字号：三格改纵向堆叠，金额不再被压扁
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        summaryCells
                    }
                } else {
                    HStack(alignment: .top, spacing: 10) {
                        summaryCells
                    }
                }
                Text("未收齐＝还没收完的都在内；未收回＝一笔都还没收到过。")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var summaryCells: some View {
        summaryCell("待收回") {
            MoneyText(model.totals.outstanding, showsCurrency: true,
                      font: .subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        summaryCell("已逾期") {
            overdueValue
        }
        summaryCell("事项数") {
            Text(String(model.totals.count))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(Theme.textHeading)
        }
    }

    private func summaryCell(_ title: String, @ViewBuilder value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundColor(Theme.textMuted)
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 已逾期 > 0 时数字用危险色（MoneyText 不带外部着色，走 Money.format 拼装并打码）
    @ViewBuilder
    private var overdueValue: some View {
        if model.totals.overdueOutstanding > 0 {
            Text("¥" + Money.format(model.totals.overdueOutstanding))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(Theme.danger)
                .privacyRedacted()
        } else {
            MoneyText(model.totals.overdueOutstanding, showsCurrency: true,
                      font: .subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: - 列表主体 / 状态三件套

    @ViewBuilder
    private var content: some View {
        if !model.error.isEmpty {
            ErrorBanner(message: model.error, actionTitle: "重试", action: {
                Task { await model.load(app) }
            })
        }
        if model.isLoading && model.items.isEmpty {
            SkeletonListView(rows: 4)
        } else if model.items.isEmpty && model.error.isEmpty {
            AsyncStateView(
                kind: .empty,
                title: emptyTitle,
                message: "在账单的支出详情 · 结算区可以标记待报销或代垫。"
            )
        } else if !model.items.isEmpty {
            // 懒加载：待收回会越翻越多，普通 VStack 每翻一页都要把全部行重新排版
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(model.items) { item in
                    Button {
                        selectedItem = item
                    } label: {
                        receivableRow(item)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .cardSurface()
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(Theme.text)
                }
                loadMoreButton
            }
        }
    }

    /// 非默认筛选（进度 ≠ 未收齐 或 开了只看逾期）→「该筛选下没有事项」
    private var emptyTitle: String {
        if model.progressFilter == "open" && !model.overdueOnly {
            return "当前没有待收回的事项"
        }
        return "该筛选下没有事项"
    }

    private var loadMoreButton: some View {
        Group {
            if model.hasMore {
                Button {
                    Task { await model.load(app, more: true) }
                } label: {
                    Text(model.isLoadingMore ? "加载中…" : "加载更多事项")
                        .font(.footnote)
                        .foregroundColor(Theme.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isLoading || model.isLoadingMore)
                .padding(.top, 4)
            }
        }
    }

    // MARK: - 列表行

    private func receivableRow(_ item: ReceivableListItem) -> some View {
        // 金额格式化一次成型，行重渲染时不重复算
        let sourceAmountText = Money.format(item.sourceAmount)
        let expectedText = Money.format(item.expectedAmount)
        let receivedText = Money.format(item.receivedAmount)
        let outstandingText = Money.format(item.outstandingAmount)
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Text(item.counterparty)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.textHeading)
                        .lineLimit(1)
                    if item.overdue && item.active {
                        StatusChip("已逾期", background: Theme.dangerBackground, foreground: Theme.danger)
                    }
                }
                Text(item.sourceCategoryName + " ¥" + sourceAmountText
                        + " · " + item.sourceOccurredOn + " · 付款 " + item.sourceMemberNickname).privacyRedacted()
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                // 「约定 · 已收 · 待收」合成一句：尾部待收金额加重；脱敏加在整句外（规则 13）。
                // 单行字符串字面量（含插值）不能跨行：先拆 let 局部变量再合成
                let prefixText = "约定 ¥" + expectedText + " · 已收 ¥" + receivedText + " · 待收 "
                let lead = Text(prefixText).foregroundColor(Theme.textMuted)
                let tail = Text("¥" + outstandingText)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.textHeading)
                Text("\(lead)\(tail)")
                    .privacyRedacted()
                    .font(.caption)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                progressChip(item)
                if let expectedOn = item.expectedOn {
                    Text("约定 " + expectedOn)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(1)
                }
            }
            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundColor(Theme.textFaint)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        // 金额脱敏由行内三处金额文本各自的 privacyRedacted 覆盖，不再整行重复套一层
    }

    private func progressChip(_ item: ReceivableListItem) -> some View {
        let colors = ReceivableProgressLabel.chipColors(progress: item.progress, active: item.active)
        return StatusChip(
            ReceivableProgressLabel.text(progress: item.progress, active: item.active),
            background: colors.background,
            foreground: colors.foreground
        )
        .opacity(item.active ? 1 : 0.6)
    }
}
