import SwiftUI

// 任务 B8 · 待收回事项历史（移植 ReceivablesView.vue 的历史弹层，本地 Sheet）。
// GET /receivables/{id}/history 游标分页（20 条 / 页）；动作 = 标记 / 更新 / 取消 / 恢复。

/// 历史行渲染快照：时间戳在分页合并时格式化好，body 零格式化
struct ReceivableHistoryRowSnapshot: Identifiable {
    let item: ReceivableHistoryItem
    let stampText: String

    init(item: ReceivableHistoryItem) {
        self.item = item
        self.stampText = LedgerDate.timestamp(item.createdAt)
    }

    var id: Int { item.id }
}

// MARK: - 历史模型

@MainActor
@Observable
final class ReceivableHistoryModel {
    private(set) var rows: [ReceivableHistoryRowSnapshot] = []
    private(set) var nextCursor: String?
    private(set) var isLoading = false
    private(set) var error = ""

    @ObservationIgnored private var generation = 0
    /// 已并入列表的条目 id（跨页去重，翻页只做 O(pageSize) 追加；非观察字段）
    @ObservationIgnored private var seenIDs: Set<Int> = []

    var hasMore: Bool { nextCursor != nil }

    @MainActor func load(_ app: AppModel, receivableID: Int, more: Bool) async {
        if more {
            guard !isLoading, nextCursor != nil else { return }
        }
        generation += 1
        let request = generation
        isLoading = true
        error = ""
        defer {
            if request == generation {
                isLoading = false
            }
        }
        do {
            let page = try await app.services.settlement.receivableHistory(
                id: receivableID,
                beforeID: more ? nextCursor : nil,
                size: 20)
            guard request == generation else { return }
            nextCursor = page.nextCursor
            // 按 id 去重合并，保持出现顺序；翻页不再重建已有行的 order+byID
            if more {
                var appended: [ReceivableHistoryRowSnapshot] = []
                for row in page.items where !seenIDs.contains(row.id) {
                    seenIDs.insert(row.id)
                    appended.append(ReceivableHistoryRowSnapshot(item: row))
                }
                rows.append(contentsOf: appended)
            } else {
                var fresh: [ReceivableHistoryRowSnapshot] = []
                var ids: Set<Int> = []
                for row in page.items where !ids.contains(row.id) {
                    ids.insert(row.id)
                    fresh.append(ReceivableHistoryRowSnapshot(item: row))
                }
                seenIDs = ids
                rows = fresh
            }
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
        }
    }
}

// MARK: - 历史视图

@MainActor struct ReceivableHistorySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let receivableID: Int
    @State private var model = ReceivableHistoryModel()

    var body: some View {
        NavigationStack {
            ScrollView {
                // 惰性容器：历史会越翻越多，只物化可见行
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !model.error.isEmpty {
                        errorRow
                    }
                    historyList
                    if model.isLoading && model.rows.isEmpty {
                        Text("加载中…")
                            .font(.caption)
                            .foregroundColor(Theme.textMuted)
                    }
                    loadMoreButton
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(Theme.pageBackground)
            .navigationTitle("事项历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭历史")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            await model.load(app, receivableID: receivableID, more: false)
        }
    }

    // MARK: - 列表

    @ViewBuilder
    private var historyList: some View {
        if !model.isLoading && model.error.isEmpty && model.rows.isEmpty {
            Text("暂无事项历史。")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
        } else {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(model.rows) { row in
                    historyRow(row)
                }
            }
        }
    }

    private func historyRow(_ row: ReceivableHistoryRowSnapshot) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(row.item.action == APIConstants.actionCreate ? Theme.primary : Theme.textFaint)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(actionLabel(row.item.action) + " · " + row.item.actorNickname)
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(row.item.change ?? "—")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(row.stampText)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textFaint)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var errorRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(model.error)
                .font(.caption)
                .foregroundColor(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
            Button("重试") {
                Task { await model.load(app, receivableID: receivableID, more: false) }
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.semibold))
            .foregroundColor(Theme.primary)
            .disabled(model.isLoading)
        }
    }

    private var loadMoreButton: some View {
        Group {
            if model.hasMore {
                Button {
                    Task { await model.load(app, receivableID: receivableID, more: true) }
                } label: {
                    Text(model.isLoading ? "加载中…" : "加载更早事项历史")
                        .font(.footnote)
                        .foregroundColor(Theme.primary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isLoading)
            }
        }
    }

    // MARK: - 文案（CREATE 标记 / UPDATE 更新 / CANCEL 取消 / RESTORE 恢复）

    private func actionLabel(_ action: String) -> String {
        switch action {
        case APIConstants.actionCreate: return "标记"
        case APIConstants.actionUpdate: return "更新"
        case "CANCEL": return "取消"
        case APIConstants.actionRestore: return "恢复"
        default: return action
        }
    }
}
