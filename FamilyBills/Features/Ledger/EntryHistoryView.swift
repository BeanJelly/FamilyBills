import SwiftUI

// 任务 B3 · 账目变更历史（移植 components/EntryHistory.vue）。
// 折叠按钮常显；展开时拉取 GET /entries/{id}/history（20 条 / 页，游标 beforeId）。
// entryID 或 active 变化时清空并收起（同 Web 的 watch 行为）。

@MainActor struct EntryHistoryView: View {
    @Environment(AppModel.self) private var app
    let entryID: Int
    /// 呈现弹层是否仍打开；false 时强制收起
    let active: Bool

    @State private var items: [HistoryItem] = []
    @State private var hasMore = false
    @State private var loading = false
    @State private var error = ""
    @State private var expanded = false
    @State private var nextBeforeID: String?
    @State private var retryMore = false
    /// 竞态防护：entryID / active / 折叠状态变化后，旧响应不得再应用
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            toggleButton
            if expanded {
                historyBody
            }
        }
        .onChange(of: entryID) { _, _ in
            resetAndReloadIfNeeded()
        }
        .onChange(of: active) { _, newActive in
            resetAndReloadIfNeeded(active: newActive)
        }
    }

    // MARK: - 折叠按钮

    private var toggleButton: some View {
        Button {
            expanded.toggle()
            reset()
            if expanded {
                Task { await load(more: false) }
            }
        } label: {
            Label(expanded ? "收起变更历史" : "查看变更历史",
                  systemImage: "clock.arrow.circlepath")
                .font(.footnote)
                .frame(minHeight: 44)
                .foregroundColor(Theme.textSecondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 历史列表

    @ViewBuilder
    private var historyBody: some View {
        if loading && items.isEmpty {
            Text("正在加载历史…")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
        }
        if !error.isEmpty {
            errorRow
        }
        if !loading && error.isEmpty && items.isEmpty {
            Text("暂无历史记录。")
                .font(.caption)
                .foregroundColor(Theme.textMuted)
        }
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(items) { item in
                    historyRow(item)
                }
            }
        }
        if hasMore {
            Button {
                Task { await load(more: true) }
            } label: {
                Text(loading ? "正在加载…" : "加载更多历史")
                    .font(.footnote)
                    .foregroundColor(Theme.primary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loading)
        }
    }

    private func historyRow(_ item: HistoryItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(dotColor(item.action))
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(actionLabel(item.action) + " · " + item.actor.nickname + " · "
                        + LedgerDate.timestamp(item.createdAt))
                    .font(.caption)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if item.labelsSource == "CURRENT_FALLBACK" {
                    Text("早期记录未保存当时名称，此处使用当前名称。")
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(item.changes, id: \.field) { change in
                    Text(change.label + "：" + (change.before ?? "") + " → " + (change.after ?? ""))
                        .font(.caption2)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .privacyRedacted()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var errorRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(error)
                .font(.caption)
                .foregroundColor(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
            Button("重试") {
                Task { await load(more: retryMore) }
            }
            .buttonStyle(.plain)
            .font(.caption.weight(.semibold))
            .foregroundColor(Theme.primary)
            .disabled(loading)
        }
    }

    // MARK: - 数据

    private func load(more: Bool) async {
        if more && (loading || nextBeforeID == nil) { return }
        generation += 1
        let request = generation
        retryMore = more
        loading = true
        error = ""
        defer {
            if request == generation {
                loading = false
            }
        }
        do {
            let page = try await app.services.entries.history(
                entryID: entryID,
                beforeID: more ? nextBeforeID : nil)
            guard request == generation else { return }
            // 按 id 去重合并，保持出现顺序
            var order: [String] = []
            var byID: [String: HistoryItem] = [:]
            if more {
                for item in items where byID[item.id] == nil {
                    order.append(item.id)
                    byID[item.id] = item
                }
            }
            for item in page.items where byID[item.id] == nil {
                order.append(item.id)
                byID[item.id] = item
            }
            items = order.compactMap { byID[$0] }
            nextBeforeID = page.nextBeforeId
            hasMore = page.hasMore
        } catch {
            guard request == generation else { return }
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
        }
    }

    /// entryID / active / 重新展开：清空状态；非 active 时强制收起
    private func reset() {
        generation += 1
        items = []
        nextBeforeID = nil
        hasMore = false
        error = ""
        loading = false
    }

    private func resetAndReloadIfNeeded(active: Bool = true) {
        reset()
        if !active {
            expanded = false
            return
        }
        if expanded {
            Task { await load(more: false) }
        }
    }

    // MARK: - 文案

    private func actionLabel(_ action: String) -> String {
        switch action {
        case APIConstants.actionCreate: return "新增"
        case APIConstants.actionUpdate: return "修改"
        case APIConstants.actionDelete: return "删除"
        case APIConstants.actionRestore: return "恢复"
        default: return action
        }
    }

    private func dotColor(_ action: String) -> Color {
        switch action {
        case APIConstants.actionCreate: return Theme.primary
        case APIConstants.actionUpdate: return Theme.warning
        case APIConstants.actionDelete: return Theme.danger
        case APIConstants.actionRestore: return Theme.income
        default: return Theme.textFaint
        }
    }
}
