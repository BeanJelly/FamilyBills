import SwiftUI

// LedgerView 导航栏控件、排序菜单、搜索层与批量改分类 Sheet（从 LedgerView.swift 拆分，行为保持完全一致）

/// 明细区头排序菜单
@MainActor struct LedgerSortMenu: View {
    let model: LedgerModel

    private struct SortOption {
        let sort: EntrySort
        let title: String
    }

    private var sortOptions: [SortOption] {
        [
            SortOption(sort: .dateDesc, title: "日期 · 最新"),
            SortOption(sort: .dateAsc, title: "日期 · 最早"),
            SortOption(sort: .amountDesc, title: "金额 · 高→低"),
            SortOption(sort: .amountAsc, title: "金额 · 低→高"),
        ]
    }

    var body: some View {
        Menu {
            ForEach(sortOptions, id: \.sort) { option in
                Button {
                    model.sort = option.sort
                } label: {
                    if model.sort == option.sort {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 12, weight: .medium))
                Text("排序")
                    .font(.caption)
            }
            .foregroundColor(Theme.textSecondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("排序方式")
    }
}

/// 批量管理模式导航栏中间区：已选笔数 + 全选已加载
@MainActor struct LedgerManageToolbarPrincipal: View {
    let selectedCount: Int
    let onSelectAll: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("已选 \(String(selectedCount)) 笔")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Button("全选已加载") {
                onSelectAll()
            }
            .font(.footnote)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// 批量管理模式导航栏右侧操作：改分类 + 删除
@MainActor struct LedgerManageToolbarTrailing: View {
    let isDisabled: Bool
    let onChangeCategory: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button {
                onChangeCategory()
            } label: {
                Text("改分类")
                    .font(.footnote)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
            }
            .disabled(isDisabled)
            Button {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .medium))
                    // iOS 26 导航栏按钮自带外层玻璃胶囊，内部保持紧凑，
                    // 不再用 44×44 挤爆中间「已选 N 笔 / 全选本页」
                    .frame(width: 34, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(isDisabled)
            .accessibilityLabel("删除所选")
        }
    }
}

/// 导航栏左侧筛选按钮（带条件数角标）
@MainActor struct LedgerFilterToolbarButton: View {
    let filterCount: Int
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(filterCount > 0 ? Theme.primary : Theme.text)
                // iOS 26 导航栏自带外层玻璃圆钮，内部保持 36×36 给中间月份胶囊留出宽度
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if filterCount > 0 {
                        Text(String(filterCount))
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Theme.danger))
                            .offset(x: 3, y: -2)
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            filterCount > 0 ? "筛选，\(String(filterCount)) 项条件生效" : "筛选"
        )
    }
}

/// 导航栏右上角「…」更多操作菜单
@MainActor struct LedgerMoreToolbarMenu: View {
    @Environment(AppModel.self) private var app
    let model: LedgerModel
    let onSelectExport: (EntryExportFormat) -> Void

    var body: some View {
        Menu {
            Button {
                Task { await model.refresh(app) }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            Button {
                model.toggleManage()
            } label: {
                Label(model.isManageMode ? "完成批量管理" : "批量管理", systemImage: "checklist")
            }
            Section("导出") {
                Button("标准 CSV") {
                    onSelectExport(.standard)
                }
                Button("含结算列 CSV") {
                    onSelectExport(.settlementV1)
                }
                Button("Excel 表格") {
                    onSelectExport(.xlsx)
                }
            }
            Button {
                app.sheets.present(.transfers(
                    month: model.month,
                    start: model.range.start,
                    end: model.range.end
                ))
            } label: {
                Label("转账", systemImage: "arrow.left.arrow.right")
            }
            Toggle("隐私模式", isOn: privacyBinding)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 32, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
    }

    private var privacyBinding: Binding<Bool> {
        Binding(
            get: { app.settings.privacyOn },
            set: { app.settings.privacyOn = $0 }
        )
    }
}

/// 搜索层子视图：持有搜索草稿与聚焦态。每次键入 / 聚焦只让这一小层重算，
/// LedgerView.body 与整张列表（dayGroups 等大对象）不再参与逐字符 diff。
@MainActor struct LedgerSearchLayer<Content: View>: View {
    @Environment(AppModel.self) private var app
    let model: LedgerModel
    @ViewBuilder let content: Content

    /// 搜索框本地草稿：打字不再写回 model（避免每个字符触发 queryKey 级联重算）
    @State private var searchDraft = ""
    /// 其它页面请求聚焦搜索框（Router.requestLedgerSearchFocus）
    @FocusState private var searchFocused: Bool

    var body: some View {
        content
            .searchable(
                text: $searchDraft,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "搜索备注或 #标签"
            )
            .searchFocused($searchFocused)
            .searchSuggestions {
                suggestions
            }
            .onChange(of: app.router.ledgerSearchFocusTick) { _, _ in
                searchFocused = true
            }
            .onSubmit(of: .search) {
                model.searchDraft = searchDraft
                model.applySearch(app)
            }
            .onChange(of: model.searchDraft, initial: true) { _, value in
                // 外部改动（清空搜索 / applyFilterRequest）同步进本地草稿，双向一致
                if searchDraft != value {
                    searchDraft = value
                }
            }
            .onChange(of: searchDraft) { _, newValue in
                // 搜索框的 X / Cancel 不走 onSubmit：草稿被清空而关键词仍生效时立即清除并刷新
                if newValue.isEmpty && !model.appliedKeyword.isEmpty {
                    model.clearSearch()
                }
            }
    }

    // MARK: - 搜索建议（最近 8 条）

    @ViewBuilder
    private var suggestions: some View {
        if !model.searchHistory.isEmpty {
            ForEach(model.searchHistory, id: \.self) { keyword in
                Text(keyword)
                    .searchCompletion(keyword)
            }
            Button {
                model.clearSearchHistory(app)
            } label: {
                Text("清除搜索历史")
                    .font(.caption)
                    .foregroundColor(Theme.textMuted)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 批量改分类 Sheet（分类网格 → 确认）

@MainActor struct BatchCategorySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let model: LedgerModel
    @State private var selection: Int?
    @State private var showConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("为已选 \(String(model.selectedIDs.count)) 笔选择目标分类；收支类型不匹配的账目会自动跳过。")
                        .font(.footnote)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    // 只列已选账目涉及类型的分类：支出账目不再点到收入分类上白挨一次跳过
                    ForEach(typeGroups, id: \.type) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.type.label + "分类")
                                .font(.caption)
                                .foregroundColor(Theme.textMuted)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                                ForEach(group.categories) { category in
                                    categoryCell(category)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("改到哪个分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                    }
                    .accessibilityLabel("关闭")
                }
            }
            .safeAreaInset(edge: .bottom) {
                SheetActionBar(
                    cancelTitle: "取消",
                    saveTitle: "改 \(String(model.selectedIDs.count)) 笔分类",
                    isSaving: model.isBatchBusy,
                    isSaveDisabled: selection == nil,
                    onCancel: { dismiss() },
                    onSave: { showConfirm = true }
                )
            }
        }
        .presentationDetents([.medium, .large])
        .confirmationDialog(
            "改 \(String(model.selectedIDs.count)) 笔的分类？",
            isPresented: $showConfirm,
            titleVisibility: .visible
        ) {
            Button("确认修改") {
                guard let selection else { return }
                // 批量执行期间弹层保持打开（底栏显示 isSaving），完成后再关
                Task {
                    await model.batchChangeCategory(app, to: selection)
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("类型不匹配或有关联结算的账目会自动跳过；操作逐笔留痕。")
        }
    }

    /// 已选账目涉及的收支类型（保持出现顺序；空选时退回两类全列，避免弹层空白）
    private var typeGroups: [(type: EntryType, categories: [Category])] {
        var seen: Set<EntryType> = []
        var order: [EntryType] = []
        for entry in model.items where model.selectedIDs.contains(entry.id) {
            if !seen.contains(entry.type) {
                seen.insert(entry.type)
                order.append(entry.type)
            }
        }
        if order.isEmpty {
            order = [.expense, .income]
        }
        return order.map { ($0, app.session.categories(of: $0)) }
    }

    private func categoryCell(_ category: Category) -> some View {
        let selected = selection == category.id
        return Button {
            selection = category.id
        } label: {
            VStack(spacing: 6) {
                CategoryIconView(name: category.icon, color: category.color, size: 22)
                Text(category.name)
                    .font(.caption)
                    .foregroundColor(Theme.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(selected ? Theme.primarySoft : Theme.subtleBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .strokeBorder(selected ? Theme.primary : Theme.borderLight, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
