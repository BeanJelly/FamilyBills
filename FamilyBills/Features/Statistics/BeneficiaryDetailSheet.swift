import SwiftUI

// 任务 B4 · 归属支出明细抽屉（移植 BeneficiaryDetailDrawer.vue）：
// 按归属查看支出明细，按金额 / 日期排序，分页 20、上限 200，「在账单页查看与筛选」跳转账单页。

/// 归属明细加载状态（分页 + 排序 + 去重合并，上限 200）
@MainActor
@Observable
final class BeneficiaryDetailModel {
    private(set) var items: [Entry] = []
    private(set) var total = 0
    @ObservationIgnored private var page = 1
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var hasAttemptedLoad = false
    private(set) var error = ""
    var sort: EntrySort = .amountDesc

    /// 渲染上限：达到后停用「加载更多」
    static let maxItems = 200

    @ObservationIgnored private var generation = 0

    /// 首次 / 条件变化后的整页加载
    func load(_ app: AppModel, selection: BeneficiarySegment,
              start: String, end: String, memberID: Int?) async {
        generation += 1
        let request = generation
        isLoading = true
        isLoadingMore = false
        items = []
        total = 0
        page = 1
        error = ""
        defer {
            if request == generation {
                isLoading = false
                hasAttemptedLoad = true
            }
        }
        await fetch(app, selection: selection, start: start, end: end, memberID: memberID,
                    page: 1, more: false, generation: request)
    }

    /// 下一页（按 id 去重合并，截断到 200）
    func loadMore(_ app: AppModel, selection: BeneficiarySegment,
                  start: String, end: String, memberID: Int?) async {
        guard !isLoading, !isLoadingMore, items.count < total,
              items.count < Self.maxItems else { return }
        generation += 1
        let request = generation
        isLoadingMore = true
        error = ""
        defer {
            if request == generation {
                isLoadingMore = false
            }
        }
        await fetch(app, selection: selection, start: start, end: end, memberID: memberID,
                    page: page + 1, more: true, generation: request)
    }

    private func fetch(_ app: AppModel, selection: BeneficiarySegment,
                       start: String, end: String, memberID: Int?,
                       page: Int, more: Bool, generation request: Int) async {
        do {
            let result = try await app.services.entries.list(EntryListQuery(
                start: start,
                end: end,
                type: .expense,
                categoryId: nil,
                memberId: memberID,
                beneficiary: selection.key,
                accountId: nil,
                amountMin: nil,
                amountMax: nil,
                tagId: nil,
                keyword: nil,
                sort: sort,
                page: page,
                size: 20
            ))
            guard request == generation else { return }
            let merged = more ? OrderedPageMerger.merge(existing: items, incoming: result.items) : result.items
            items = Array(merged.prefix(Self.maxItems))
            total = result.total
            self.page = page
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
        }
    }

    /// 是否还能继续加载（已显示 x / y）
    var canLoadMore: Bool {
        items.count < total && items.count < Self.maxItems
    }
}

@MainActor struct BeneficiaryDetailSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let selection: BeneficiarySegment
    let start: String
    let end: String
    let periodLabel: String
    let memberID: Int?

    @State private var model = BeneficiaryDetailModel()

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                header
                meta
                content
                footer
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 20)
            .background(Theme.pageBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭归属明细")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: sortTaskKey) {
            await model.load(app, selection: selection, start: start, end: end, memberID: memberID)
        }
    }

    /// 排序变化即重载（selection / 区间由 sheet 身份固定）
    private var sortTaskKey: String {
        [selection.key, start, end, model.sort.rawValue, memberID.map(String.init) ?? ""].joined(separator: "|")
    }

    // MARK: - 头部

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 3)
                .fill(selection.tone.color)
                .frame(width: 10, height: 10)
            Text("\(selection.label) · \(periodLabel)")
                .font(.headline)
                .foregroundColor(Theme.textHeading)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 大号金额 + 排序

    private var meta: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 大字号辅助功能下金额与排序上下分层，不再挤在一行
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    MoneyText(selection.amount, font: .title2.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    sortSegment
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    MoneyText(selection.amount, font: .title2.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 12)
                    sortSegment
                }
            }
            Text(metaCaption)
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .privacyRedacted()
        }
        .padding(.bottom, 8)
    }

    private var metaCaption: String {
        var text = "占支出 \(String(format: "%.1f", selection.pct))%"
        if model.error.isEmpty && !model.isLoading {
            text += " · \(String(model.total)) 笔"
        }
        return text
    }

    private var sortSegment: some View {
        HStack(spacing: 2) {
            sortButton("按金额", target: .amountDesc)
            sortButton("按日期", target: .dateDesc)
        }
        .padding(3)
        .background(Capsule().fill(Theme.insetBackground))
        .sensoryFeedback(.selection, trigger: model.sort)
    }

    private func sortButton(_ title: String, target: EntrySort) -> some View {
        let isSelected = model.sort == target
        return Button {
            model.sort = target
        } label: {
            Text(title)
                .font(.caption)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundColor(isSelected ? Theme.textHeading : Theme.textMuted)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(isSelected ? Theme.panel : Color.clear)
                )
                // 44pt 命中面：负内边距收回视觉空隙，胶囊外观不变
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, -14)
    }

    // MARK: - 列表

    @ViewBuilder
    private var content: some View {
        if !model.hasAttemptedLoad || (model.isLoading && model.items.isEmpty) {
            // .task(id:) 启动前的首帧也保持骨架态，不再闪一帧「没有对应的支出记录」假空态
            SkeletonListView(rows: 4)
        } else if !model.error.isEmpty && model.items.isEmpty {
            AsyncStateView(kind: .error, title: "明细加载失败", message: model.error,
                           actionTitle: "重试",
                           action: { Task {
                               await model.load(app, selection: selection, start: start, end: end,
                                                memberID: memberID)
                           } })
        } else if model.items.isEmpty {
            AsyncStateView(kind: .empty, title: "没有对应的支出记录",
                           message: "这段时间内没有该归属的支出明细。")
        } else {
            list
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, entry in
                    row(entry, index: index)
                }
                if !model.error.isEmpty {
                    // 分页中途失败：保留已有列表，给出错误与重试入口
                    VStack(spacing: 2) {
                        Text(model.error)
                            .font(.caption)
                            .foregroundColor(Theme.danger)
                            .multilineTextAlignment(.center)
                        Button {
                            Task {
                                await model.loadMore(app, selection: selection, start: start,
                                                     end: end, memberID: memberID)
                            }
                        } label: {
                            Text("重试")
                                .font(.footnote.weight(.medium))
                                .foregroundColor(Theme.primary)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, -12)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                if model.canLoadMore {
                    loadMoreButton
                }
                if model.items.count >= BeneficiaryDetailModel.maxItems
                    && model.total > BeneficiaryDetailModel.maxItems {
                    // 渲染上限与总数一致（正好 200 笔）时不提示，避免「已显示前 200 笔」的虚假截断感
                    Text("已显示前 \(String(BeneficiaryDetailModel.maxItems)) 笔，可在账单页查看更多。")
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 10)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// 备注 + 时刻 + 成员分层（同 LedgerRow）：备注最多两行，「MM-dd HH:mm · 成员」等宽数字单独一行
    private func row(_ entry: Entry, index: Int) -> some View {
        HStack(alignment: .center, spacing: 11) {
            CategoryIconView(name: entry.categoryIcon, color: entry.categoryColor, size: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.categoryName)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(Theme.textHeading)
                    .lineLimit(1)
                if entry.noteText.isEmpty {
                    Text((entry.type == .expense ? "日常支出" : "一份收入") + " · " + stampLine(entry))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(1)
                } else {
                    TaggedNoteText(entry.noteText, font: .caption)
                        .lineLimit(2)
                    Text(stampLine(entry))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundColor(Theme.textMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            MoneyText(entry.amount, sign: .expense, showsCurrency: true,
                      font: .subheadline.weight(.semibold))
        }
        .padding(.vertical, 10)
        .overlay(alignment: .top) {
            // 行间细分隔线：只在非首行画，末行不再拖一条孤线
            if index > 0 {
                Rectangle()
                    .fill(Theme.borderLight)
                    .frame(height: 1)
            }
        }
        // 行内不再整行打码：金额走 MoneyText 自带脱敏，分类 / 备注 / 时刻保持读屏可读
    }

    /// 「MM-dd HH:mm · 成员」时刻行文本
    private func stampLine(_ entry: Entry) -> String {
        var text = String(entry.occurredOn.suffix(5))
        if !entry.timeText.isEmpty {
            text += " " + entry.timeText
        }
        return text + " · " + entry.memberNickname
    }

    private var loadMoreButton: some View {
        Button {
            Task {
                await model.loadMore(app, selection: selection, start: start, end: end,
                                     memberID: memberID)
            }
        } label: {
            HStack(spacing: 8) {
                if model.isLoadingMore {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(model.isLoadingMore
                        ? "正在加载…"
                        : "加载更多（已显示 \(String(model.items.count)) / \(String(model.total))）")
            }
            .font(.footnote.weight(.medium))
            .foregroundColor(Theme.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isLoadingMore)
    }

    // MARK: - 底部跳转

    private var footer: some View {
        Button {
            dismiss()
            app.router.requestLedgerFilter(LedgerFilterRequest(
                type: .expense,
                beneficiary: selection.key,
                memberID: memberID,
                start: start,
                end: end,
                sort: model.sort
            ))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.right")
                    .font(.footnote)
                Text("在账单页查看与筛选")
                    .font(.subheadline.weight(.medium))
            }
            .foregroundColor(Theme.primary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.subtleBackground)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }
}
