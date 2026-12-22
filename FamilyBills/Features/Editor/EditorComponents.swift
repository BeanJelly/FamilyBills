import SwiftUI

// 任务 B2 · 记账编辑器的内部拼装组件（均 internal，仅 Features/Editor 目录使用）。
// 对应 Web 端 EntryEditor.vue 模板里的 type-switch / category-grid / quick-templates / quick-tags / details-toggle / amount-field。

/// 支出 / 收入 / 转账 三段切换；切换走 model.changeType（编辑态的禁切规则在模型里兜底，点无效段会弹回）
@MainActor struct TypeSwitchView: View {
    let model: EntryEditorModel

    private var selection: Binding<EditorFormType> {
        Binding(
            get: { model.type },
            set: { model.changeType($0) }
        )
    }

    var body: some View {
        Picker("收支类型", selection: selection) {
            Text("支出").tag(EditorFormType.expense)
            Text("收入").tag(EditorFormType.income)
            Text("转账").tag(EditorFormType.transfer)
        }
        .pickerStyle(.segmented)
    }
}

/// 大号金额输入框：打开即聚焦（仅全新记账），模板回填 / 连续记账复位后重新聚焦（focusTick）
@MainActor struct AmountInputView: View {
    @Environment(AppModel.self) private var app
    let model: EntryEditorModel
    @FocusState private var amountFocused: Bool

    private var title: String {
        if model.isTransfer { return "转账金额" }
        return model.type == .expense ? "支出金额" : "收入金额"
    }

    /// 只在全新记账（且没有待识别截图）时自动弹键盘：
    /// 编辑 / 复制 / 带截图识别时抢焦点会顶起键盘挡住用户要看的内容
    private var shouldAutoFocus: Bool {
        model.mode == .newEntry && app.editor.pendingScreenshot == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("¥")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                TextField("0.00", text: Binding(
                    get: { model.amount },
                    set: { model.amount = String($0.prefix(32)) }
                ))
                .font(.largeTitle.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.textHeading)
                .keyboardType(.decimalPad)
                .focused($amountFocused)
                .autocorrectionDisabled()
                // decimalPad 没有 +/-：算式记账（"28.5+12"）靠这两个键。
                // 仅金额聚焦时出现（键盘工具条是窗口级的，编辑备注时不该看到）；
                // 「完成」由 EntryEditorSheet 的键盘工具条统一提供
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        if amountFocused {
                            // 与输入框绑定同样截到 32 字：连点加号不再把金额撑爆长度上限
                            Button("+") { model.amount = String((model.amount + "+").prefix(32)) }
                            Button("−") { model.amount = String((model.amount + "-").prefix(32)) }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
        }
        // 整块装进实底卡片：与分类 / 详情卡呼应，编辑器卡面层次统一
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .onAppear {
            if shouldAutoFocus {
                amountFocused = true
            }
        }
        .onChange(of: model.focusTick) { _, _ in
            if shouldAutoFocus {
                amountFocused = true
            }
        }
    }
}

/// 分类九宫格：5 列自适应（大字号 3 列），选中描边；点击触发 selection 触觉
@MainActor struct CategoryGridView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: EntryEditorModel

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 3 : 5
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
    }

    var body: some View {
        let categories = model.categoryList
        // 整块装进实底卡片：与下方详情卡呼应，表单层次更清晰
        VStack(alignment: .leading, spacing: 8) {
            Text("选择分类")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            if model.categoryLoading && categories.isEmpty {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(0..<8, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: Theme.chipRadius)
                            .fill(Theme.subtleBackground)
                            .frame(height: 66)
                            .redacted(reason: .placeholder)
                    }
                }
            } else if categories.isEmpty {
                Button {
                    Task { await model.loadCategories(app, force: true) }
                } label: {
                    Label("重新加载分类", systemImage: "arrow.uturn.backward")
                        .font(.footnote)
                        .foregroundStyle(Theme.primary)
                }
                .buttonStyle(.plain)
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(categories) { category in
                        Button {
                            model.categoryID = category.id
                            model.selectionTick += 1
                        } label: {
                            cell(category)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private func cell(_ category: Category) -> some View {
        let selected = model.categoryID == category.id
        return VStack(spacing: 6) {
            CategoryIconView(name: category.icon, color: category.color, size: 22)
            Text(category.name)
                .font(.caption2)
                .foregroundStyle(Theme.text)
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
                .strokeBorder(selected ? Theme.primary : Color.clear,
                              lineWidth: selected ? 1.5 : 0)
        )
    }
}

/// 「最近」组合胶囊行：置顶显示 pin.fill +「管理」入口
@MainActor struct TemplateChipsRow: View {
    @Environment(AppModel.self) private var app
    let model: EntryEditorModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.templates) { template in
                    Button {
                        model.applyTemplate(template)
                    } label: {
                        HStack(spacing: 4) {
                            if template.pinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                            }
                            Text("¥" + template.amount).privacyRedacted()
                                .monospacedDigit()
                            Text(chipTitle(template))
                                .lineLimit(1)
                        }
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            Capsule().fill(template.pinned ? Theme.primarySoft : Theme.subtleBackground)
                        )
                        .foregroundStyle(template.pinned ? Theme.primary : Theme.text)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    model.showTemplateManager = true
                } label: {
                    Label("管理", systemImage: "slider.horizontal.3")
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().strokeBorder(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func chipTitle(_ template: RecentTemplate) -> String {
        let category = app.session.category(id: template.categoryID)
        var text = category?.name ?? ""
        if !template.note.isEmpty {
            text += "·" + template.note
        }
        return text
    }
}

/// 高频备注胶囊（仅支出）：点选追加进备注
@MainActor struct QuickTagRow: View {
    let model: EntryEditorModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.quickTags, id: \.self) { tag in
                    Button {
                        model.applyQuickTag(tag)
                    } label: {
                        Text(tag)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(Theme.subtleBackground))
                            .foregroundStyle(Theme.textSecondary)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// 「详情 · 归属 / 账户 / 时间」展开开关；收起时显示非默认项摘要胶囊
@MainActor struct DetailsDisclosure: View {
    let model: EntryEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.snappy) {
                    model.detailsOpen.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.footnote)
                        .rotationEffect(.degrees(model.detailsOpen ? 180 : 0))
                    Text(model.detailsOpen ? "收起详情" : "详情 · 归属 / 账户 / 时间")
                        .font(.footnote)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            if !model.detailsOpen {
                let chips = model.detailSummaryChips
                if !chips.isEmpty {
                    // 收起时摘要胶囊放第二行横向滚动：不再和标题挤同一行
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(chips, id: \.self) { chip in
                                StatusChip(chip)
                            }
                        }
                    }
                }
            }
        }
    }
}
