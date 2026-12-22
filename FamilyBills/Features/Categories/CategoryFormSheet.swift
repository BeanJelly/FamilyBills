import SwiftUI

// 任务 B7 · 分类新建 / 编辑表单（移植 CategoryManager.vue 的底部弹层）
// 名称 ≤ 24；新建时展示类型；图标 20 选 / 色板 14 选（键与中文名照 Web 端 ICONS / ICON_LABELS / COLORS / COLOR_LABELS）。

/// 图标键 + 读屏中文名（与默认分类命名同源）
private enum CategoryIconOptions {
    static let icons: [(key: String, label: String)] = [
        ("utensils", "餐具"), ("carrot", "蔬菜"), ("train", "轨道交通"), ("house", "居家"),
        ("shopping-bag", "购物袋"), ("coffee", "咖啡"), ("heart-pulse", "健康"), ("book-open", "书本"),
        ("gamepad", "游戏"), ("gift", "礼物"), ("shapes", "通用"), ("briefcase", "公文包"),
        ("award", "奖牌"), ("trending-up", "理财"), ("rotate-ccw", "循环"), ("wallet", "钱包"),
        ("plane", "出行"), ("film", "影视"), ("paw-print", "宠物"), ("car", "汽车"),
    ]
}

/// 色板（14 色）+ 读屏色名
private enum CategoryColorOptions {
    static let colors: [(hex: String, label: String)] = [
        ("#dc8d65", "陶土"), ("#80a17e", "苔绿"), ("#8299b7", "雾蓝"), ("#b09c7e", "沙棕"),
        ("#be92a8", "藕粉"), ("#c4a16d", "杏黄"), ("#c78383", "绯红"), ("#9691bc", "藤紫"),
        ("#89aab0", "青瓷"), ("#c58d9a", "玫粉"), ("#9ba199", "石灰绿"), ("#739886", "松绿"),
        ("#a08ec2", "紫藤"), ("#b8b16d", "芥黄"),
    ]
}

@MainActor
@Observable
final class CategoryFormModel {
    var name = ""
    var icon = "shapes"
    var color = "#80a17e"
    var isSaving = false
    var isDeleting = false
    var formError = ""
    /// 触感反馈计数（选中 / 成功 / 失败）
    var selectionTick = 0
    var successTick = 0
    var errorTick = 0

    let editing: Category?
    /// 新建时的类型（编辑时跟随原分类）
    let type: EntryType

    init(editing: Category?, type: EntryType) {
        self.editing = editing
        if let editing {
            self.type = editing.type
            name = editing.name
            icon = editing.icon
            color = editing.color
        } else {
            self.type = type
        }
    }

    /// 保存成功 → true（调用方据此关闭弹层并刷新）
    @MainActor func save(_ app: AppModel) async -> Bool {
        guard !isSaving else { return false }
        formError = ""
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            formError = "请输入分类名称"
            errorTick += 1
            return false
        }
        isSaving = true
        defer { isSaving = false }
        do {
            if let editing {
                try await app.services.entries.updateCategory(id: editing.id, name: trimmed,
                                                              icon: icon, color: color)
                app.toast.success("分类已更新")
            } else {
                try await app.services.entries.createCategory(type: type, name: trimmed,
                                                              icon: icon, color: color)
                app.toast.success("分类已添加")
            }
            await app.session.loadCategories(force: true)
            app.dataChanged(domains: .categories)
            successTick += 1
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
            formError = APIError.message(error)
            errorTick += 1
            return false
        }
    }

    /// 删除自定义分类（仅编辑态暴露）；CATEGORY_IN_USE → 专用提示。成功 → true（调用方据此关闭弹层）
    @MainActor func remove(_ app: AppModel) async -> Bool {
        guard let editing, !isDeleting else { return false }
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await app.services.entries.deleteCategory(id: editing.id)
            await app.session.loadCategories(force: true)
            app.dataChanged(domains: .categories)
            app.toast.success("已删除")
            successTick += 1
            return true
        } catch {
            if (error as? APIError)?.isCancelled == true { return false }
            errorTick += 1
            if (error as? APIError)?.code == "CATEGORY_IN_USE" {
                app.toast.show("该分类已被账目使用，无法删除", style: .warning)
            } else {
                app.toast.error(APIError.message(error))
            }
            return false
        }
    }
}

@MainActor
struct CategoryFormSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: CategoryFormModel
    /// 删除确认弹层（仅编辑态）
    @State private var showDeleteConfirm = false

    init(editing: Category?, type: EntryType) {
        _model = State(initialValue: CategoryFormModel(editing: editing, type: type))
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 60 : 48), spacing: 8)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    nameField
                    if model.editing == nil {
                        Text("类型：" + (model.type == .expense ? "支出" : "收入"))
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                    }
                    iconField
                    colorField
                    if !model.formError.isEmpty {
                        Text(model.formError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.editing != nil {
                        deleteRow
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.pageBackground)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(model.editing != nil ? "编辑分类" : "添加分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    closeButton
                }
            }
            .safeAreaInset(edge: .bottom) {
                SheetActionBar(
                    cancelTitle: "取消",
                    saveTitle: model.isSaving ? "保存中…" : "保存",
                    isSaving: model.isSaving,
                    isSaveDisabled: trimmedName.isEmpty,
                    onCancel: { dismiss() },
                    onSave: {
                        KeyboardHelper.dismiss()
                        Task {
                            if await model.save(app) {
                                dismiss()
                            }
                        }
                    }
                )
            }
            .confirmationDialog("删除自定义分类？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    Task {
                        if await model.remove(app) {
                            dismiss()
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                if let editing = model.editing {
                    Text("「" + editing.name + "」将被移除。已被账目使用的分类无法删除。")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(model.isSaving)
        .sensoryFeedback(.selection, trigger: model.selectionTick)
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                // 命中区放 label 内部：点空白处也能触发
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isSaving)
        .accessibilityLabel("关闭")
    }

    /// 编辑态底部的「删除分类」入口：之前删除只能靠 chip 长按菜单，太隐蔽
    private var deleteRow: some View {
        Button(role: .destructive) {
            showDeleteConfirm = true
        } label: {
            Label("删除分类", systemImage: "trash")
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.danger)
        .disabled(model.isDeleting || model.isSaving)
        .padding(.top, 6)
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("名称")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            TextField("如：宠物、咖啡", text: Binding(
                get: { model.name },
                set: { model.name = String($0.prefix(24)) }
            ))
            .font(.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
        }
    }

    private var iconField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("图标")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(CategoryIconOptions.icons, id: \.key) { option in
                    iconButton(option)
                }
            }
        }
    }

    private func iconButton(_ option: (key: String, label: String)) -> some View {
        let selected = model.icon == option.key
        return Button {
            model.icon = option.key
            model.selectionTick += 1
        } label: {
            Image(systemName: CategorySymbols.symbol(for: option.key))
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(selected ? Theme.primary : Theme.textSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(selected ? Theme.primarySoft : Theme.subtleBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .strokeBorder(selected ? Theme.primary : Theme.borderLight,
                                      lineWidth: selected ? 1.5 : 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("图标：" + option.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var colorField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("颜色")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(CategoryColorOptions.colors, id: \.hex) { option in
                    colorButton(option)
                }
            }
        }
    }

    private func colorButton(_ option: (hex: String, label: String)) -> some View {
        let selected = model.color == option.hex
        return Button {
            model.color = option.hex
            model.selectionTick += 1
        } label: {
            Circle()
                .fill(Theme.categoryColor(option.hex))
                .frame(width: 28, height: 28)
                .overlay(
                    Circle()
                        .strokeBorder(Theme.primary, lineWidth: 2)
                        .opacity(selected ? 1 : 0)
                )
                .padding(3)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("颜色：" + option.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var trimmedName: String {
        model.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
