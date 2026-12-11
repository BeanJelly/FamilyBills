import SwiftUI

// 任务 B2 · 常用组合管理（移植 EntryEditor.vue 的 template-manager-popup）：
// 置顶 / 取消置顶 / 删除 / 点条目直接回填表单；空态提示自动沉淀。

@MainActor struct TemplateManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: EntryEditorModel

    private var typeTitle: String {
        model.type == .income ? "收入" : "支出"
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.managedTemplates.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("常用组合（\(typeTitle)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // 置顶 / 取消置顶 / 删除成功后的轻触觉（模型已有 templateRevision 计数）
        .sensoryFeedback(.success, trigger: model.templateRevision)
    }

    private var list: some View {
        List {
            Section {
                ForEach(model.managedTemplates) { template in
                    row(template)
                }
            } footer: {
                Text("置顶的组合常驻最前，不会被新记账挤掉；点条目可直接填入表单。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func row(_ template: RecentTemplate) -> some View {
        HStack(spacing: 12) {
            Button {
                model.applyTemplate(template)
            } label: {
                HStack(spacing: 10) {
                    CategoryIconView(name: categoryIcon(template), color: categoryColor(template), size: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(categoryName(template))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            if template.pinned {
                                StatusChip("已置顶", background: Theme.primarySoft, foreground: Theme.primary)
                            }
                        }
                        Text(template.note.isEmpty ? "无备注" : template.note)
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text("¥" + template.amount).privacyRedacted()
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textHeading)
                }
            }
            .buttonStyle(.plain)
            actions(template)
        }
        .padding(.vertical, 2)
    }

    /// 尾部「置顶 / 取消置顶」「删除」（44pt 命中区收进 label，Image 本身不带命中区）
    private func actions(_ template: RecentTemplate) -> some View {
        HStack(spacing: 4) {
            Button {
                model.togglePinTemplate(key: template.key)
            } label: {
                Image(systemName: template.pinned ? "pin.slash" : "pin")
                    .font(.subheadline)
                    .foregroundStyle(template.pinned ? Theme.primary : Theme.textSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(template.pinned ? "取消置顶" : "置顶组合")
            Button {
                model.removeTemplate(key: template.key)
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除组合")
        }
    }

    private var emptyState: some View {
        AsyncStateView(
            kind: .empty,
            title: "还没有常用组合",
            message: "当前类型还没有保存的常用组合，记一笔后会自动出现在这里。"
        )
    }

    private func categoryOf(_ template: RecentTemplate) -> Category? {
        model.app.session.category(id: template.categoryID)
    }

    private func categoryIcon(_ template: RecentTemplate) -> String {
        categoryOf(template)?.icon ?? "shapes"
    }

    private func categoryColor(_ template: RecentTemplate) -> String? {
        categoryOf(template)?.color
    }

    private func categoryName(_ template: RecentTemplate) -> String {
        categoryOf(template)?.name ?? ""
    }
}
