import SwiftUI

// 任务 B6 · 月度 / 逐月预算（移植 Web 端 BudgetManager.vue）：
// 默认层 / 单月覆盖层切换（有未保存修改需确认）、总预算 + 分类预算、分配反馈、
// 上月结转提示、清空全部；保存后 invalidateBudget() 并重拉；未保存离开需确认。

@MainActor
@Observable
final class BudgetModel {
    /// "" = 默认预算；"YYYY-MM" = 单月覆盖层
    var scope = ""
    /// 动态取当前月（跨月 / 跨年驻留页面时不再拿着启动时的旧月份）
    var currentMonth: String { LedgerDate.currentMonth() }
    var total = ""
    var categoryBudgets: [CategoryBudgetInput] = []
    private(set) var carryIn: Decimal = 0
    /// 服务端返回的「本月可用」（预算 + 结转；单月未设预算时按默认预算算）：
    /// carryBanner 在草稿不是合法正数时的兜底口径，不再把空白 total 误当 0
    private(set) var serverAvailable: Decimal = 0
    private(set) var isLoading = false
    private(set) var loadError = ""
    var isSaving = false
    var formError = ""
    var addingCategory = false
    var newCategoryID: Int?
    var newCategoryAmount = ""
    var successTick = 0
    var errorTick = 0

    @ObservationIgnored private var baseline = ""
    @ObservationIgnored private var gate = GenerationGate()
    /// 保存成功后记录的 budget revision：save 已刷新会话预算，onChange 重触发时比对跳过重复重载
    @ObservationIgnored var loadedBudgetRevision = -1

    /// 范围合法性："" = 默认预算；否则必须是 1900-01 … 9999-12 的年月。
    /// 纯函数（nonisolated static），供视图层 requestScope 与单元测试直接调用
    nonisolated static func isValidScope(_ scope: String) -> Bool {
        scope.isEmpty
            || (LedgerDate.isValidMonth(scope)
                && scope >= MonthPickerMath.lowerBound
                && scope <= MonthPickerMath.upperBoundAll)
    }

    /// 未保存修改（baseline 与 encodeEdits 比较；编码含「添加分类预算」草稿行）
    var isDirty: Bool {
        !baseline.isEmpty && encodeEdits() != baseline
    }

    private func encodeEdits() -> String {
        let trimmedTotal = total.trimmingCharacters(in: .whitespaces)
        let rows = categoryBudgets
            .map { String($0.categoryId) + "=" + $0.amount.trimmingCharacters(in: .whitespaces) }
            .joined(separator: ",")
        var draftRow = ""
        if addingCategory, newCategoryID != nil
            || !newCategoryAmount.trimmingCharacters(in: .whitespaces).isEmpty {
            draftRow = String(newCategoryID ?? 0) + "=" + newCategoryAmount.trimmingCharacters(in: .whitespaces)
        }
        return trimmedTotal + "|" + rows + "|" + draftRow
    }

    // MARK: - 加载

    @MainActor func load(_ app: AppModel) async {
        let request = gate.next()
        isLoading = true
        loadError = ""
        defer {
            if gate.isCurrent(request) {
                isLoading = false
            }
        }
        do {
            let data = try await app.services.budgets.overview(month: scope.isEmpty ? nil : scope)
            guard gate.isCurrent(request) else { return }
            if let value = data.total, value != 0 {
                total = Money.plain(value)
            } else {
                total = ""
            }
            carryIn = scope.isEmpty ? 0 : max(data.carryIn ?? 0, 0)
            serverAvailable = data.available ?? 0
            categoryBudgets = (data.categories ?? []).map {
                CategoryBudgetInput(categoryId: $0.categoryId, amount: Money.plain($0.amount))
            }
            // 重载 = 服务端数据为准：添加中的半截「新分类行」草稿一并清掉，
            // 否则残留的草稿会被 encodeEdits 计入 baseline，未保存误报消失
            addingCategory = false
            newCategoryID = nil
            newCategoryAmount = ""
            formError = ""
            baseline = encodeEdits()
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            loadError = APIError.message(error)
            errorTick += 1
        }
    }

    /// 切换范围（默认 / 某月）；未保存修改的确认在视图层
    @MainActor func switchScope(_ next: String, app: AppModel) async {
        guard next != scope, !isSaving else { return }
        scope = next
        carryIn = 0
        serverAvailable = 0
        await load(app)
    }

    /// ‹ › 逐月移动：基准 = 当前范围（默认层则当月），用 LedgerDate.shiftMonth
    func shiftedScope(_ offset: Int) -> String {
        LedgerDate.shiftMonth(scope.isEmpty ? currentMonth : scope, offset)
    }

    // MARK: - 分类预算

    var clearable: Bool {
        !categoryBudgets.isEmpty || !total.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 添加草稿行 → 正式行；已有同分类则覆盖金额。校验失败写 formError 并返回 false
    @discardableResult
    @MainActor func addCategoryBudget() -> Bool {
        let trimmedAmount = newCategoryAmount.trimmingCharacters(in: .whitespaces)
        guard let id = newCategoryID, Money.isValidAmount(trimmedAmount) else {
            formError = "请选择分类并填写大于 0、最多两位小数的预算"
            errorTick += 1
            return false
        }
        // 草稿行存修剪后的金额：带空格的草稿直接进列表会让行内输入框显示成 " 12.5 "
        if let index = categoryBudgets.firstIndex(where: { $0.categoryId == id }) {
            categoryBudgets[index].amount = trimmedAmount
        } else {
            categoryBudgets.append(CategoryBudgetInput(categoryId: id, amount: trimmedAmount))
        }
        newCategoryID = nil
        newCategoryAmount = ""
        addingCategory = false
        formError = ""
        return true
    }

    func removeCategoryBudget(_ categoryID: Int) {
        categoryBudgets.removeAll { $0.categoryId == categoryID }
    }

    /// 一键清空（本地清除、保存后生效——与脏守卫语义一致）
    func clearAll() {
        total = ""
        categoryBudgets = []
        addingCategory = false
        newCategoryID = nil
        newCategoryAmount = ""
        formError = ""
    }

    // MARK: - 分配反馈

    private var allocated: Decimal {
        categoryBudgets.reduce(0) { $0 + (Money.parse($1.amount) ?? 0) }
    }

    /// nil = 无总预算也无分类预算（不显示）；over = 超出总预算
    var allocation: (text: String, over: Bool)? {
        let totalValue = Money.parse(total) ?? 0
        if categoryBudgets.isEmpty && totalValue == 0 { return nil }
        let allocatedText = "分类已分配 ¥" + moneyLabel(allocated)
        if totalValue == 0 {
            return (allocatedText + "（未设总预算）", false)
        }
        let diff = totalValue - allocated
        if diff < 0 {
            return (allocatedText + "，超出总预算 ¥" + moneyLabel(-diff), true)
        }
        if diff == 0 {
            return (allocatedText + "，恰好等于总预算", false)
        }
        return (allocatedText + " · 剩 ¥" + moneyLabel(diff) + " 未分配", false)
    }

    /// 整数千分位、非整数两位小数（统一走 Money.compactFormatted）
    private func moneyLabel(_ value: Decimal) -> String {
        Money.compactFormatted(value)
    }

    // MARK: - 保存

    @MainActor func save(_ app: AppModel) async {
        guard !isSaving else { return }
        formError = ""
        let hasDraft = addingCategory && (newCategoryID != nil
            || !newCategoryAmount.trimmingCharacters(in: .whitespaces).isEmpty)
        if hasDraft, !addCategoryBudget() { return }
        let totalText = total.trimmingCharacters(in: .whitespaces)
        if !totalText.isEmpty && !Money.isValidAmount(totalText) {
            formError = "总预算须为大于 0 的金额，最多两位小数"
            errorTick += 1
            return
        }
        if let invalid = categoryBudgets.first(where: { !Money.isValidAmount($0.amount) }) {
            formError = categoryName(app, invalid.categoryId) + "预算须为大于 0 的金额，最多两位小数"
            errorTick += 1
            return
        }
        isSaving = true
        defer { isSaving = false }
        let request = BudgetSaveRequest(
            total: totalText.isEmpty ? nil : totalText,
            categories: categoryBudgets.map {
                CategoryBudgetInput(categoryId: $0.categoryId,
                                    amount: $0.amount.trimmingCharacters(in: .whitespaces))
            }
        )
        do {
            try await app.services.budgets.save(month: scope.isEmpty ? nil : scope, request)
            app.session.invalidateBudget()
            await app.session.loadBudget(force: true)
            // 广播 .budget 领域变更：驱动统计页预算占比条刷新并联动预算预警检查
            app.dataChanged(domains: .budget)
            // dataChanged 刚 bump 过 revision：记录它，onChange 的重触发直接跳过（不再重复拉列表）
            loadedBudgetRevision = app.revisions.budget
            baseline = encodeEdits()
            successTick += 1
            app.toast.success(scope.isEmpty ? "默认预算已保存" : scope + " 预算已保存")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            formError = APIError.message(error)
            errorTick += 1
        }
    }

    // MARK: - 分类展示

    @MainActor func categoryName(_ app: AppModel, _ categoryID: Int) -> String {
        app.session.category(id: categoryID)?.name ?? "#" + String(categoryID)
    }

    @MainActor func categoryColor(_ app: AppModel, _ categoryID: Int) -> String? {
        app.session.category(id: categoryID)?.color
    }
}

@MainActor
struct BudgetSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model = BudgetModel()
    @State private var yearlyModel = BudgetYearlyModel()
    @State private var pendingScope: String?
    @State private var showScopeConfirm = false
    @State private var showLeaveConfirm = false
    @State private var showClearConfirm = false
    @State private var showMonthPopover = false

    var body: some View {
        @Bindable var model = model
        // isDirty 编码比较一帧只算一次（导航栏 / 工具栏共用）
        let dirty = model.isDirty
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                // 还没拉到数据时不渲染年度预算卡（BudgetYearlyCard 内部只在有数据时出视图），
                // 避免 LazyVStack 里出现空占位
                if yearlyModel.data != nil {
                    BudgetYearlyCard(model: yearlyModel)
                }
                monthlyCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
        .background(Theme.pageBackground)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle(Route.budget.title)
        .navigationBarTitleDisplayMode(.inline)
        // 保存中也挡住返回：半截保存被返回键打断会产生「保存了又不一致」的困惑
        .navigationBarBackButtonHidden(dirty || model.isSaving)
        .toolbar {
            if dirty && !model.isSaving {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showLeaveConfirm = true
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                }
            }
        }
        .task {
            await model.load(app)
            if app.session.categories.isEmpty {
                await app.session.loadCategories()
            }
        }
        // 年度预算卡的加载挂在始终存在的 ScrollView 上（挂在卡片自己身上，
        // data == nil 时不挂载、永远不触发）；save 已带着最新 data 返回，
        // 这轮因 dataChanged 的重触发用 loadedRevisionKey 跳过
        .task(id: String(app.revisions.budget) + ":" + String(app.revisions.entries)) {
            let key = String(app.revisions.budget) + ":" + String(app.revisions.entries)
            guard yearlyModel.loadedRevisionKey != key, !yearlyModel.isBusy else { return }
            await yearlyModel.load(app)
        }
        .onChange(of: app.revisions.budget) { _, _ in
            // save 已带着最新数据返回（loadedBudgetRevision 已同步）：跳过这轮重复重载
            guard !model.isDirty, !model.isSaving,
                  model.loadedBudgetRevision != app.revisions.budget else { return }
            Task { await model.load(app) }
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .confirmationDialog("切换预算月份？", isPresented: $showScopeConfirm, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) {
                if let next = pendingScope {
                    pendingScope = nil
                    Task { await model.switchScope(next, app: app) }
                }
            }
            Button("继续编辑", role: .cancel) {
                pendingScope = nil
            }
        } message: {
            Text("当前修改还没有保存。")
        }
        .confirmationDialog("离开预算设置？", isPresented: $showLeaveConfirm, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) {
                dismiss()
            }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("当前修改还没有保存。")
        }
        .confirmationDialog("清空所有预算？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                model.clearAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("总预算与 " + String(model.categoryBudgets.count) + " 个分类预算将全部清除，保存后生效。")
        }
    }

    // MARK: - 月度预算卡

    private var monthlyCard: some View {
        // 本帧一次建 [id: Category] 索引：每行渲染零线性扫描
        let categoriesByID = Dictionary(app.session.categories.map { ($0.id, $0) },
                                        uniquingKeysWith: { first, _ in first })
        return PanelCard(title: "月度预算",
                  caption: model.scope.isEmpty ? "默认预算 · 持续生效" : model.scope + " · 单月预算",
                  content: {
            VStack(alignment: .leading, spacing: 14) {
                scopeSwitcher
                Text(scopeHint)
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.scope.isEmpty && model.carryIn > 0 {
                    carryBanner
                }
                if !model.loadError.isEmpty {
                    ErrorBanner(message: model.loadError,
                                actionTitle: "重新加载",
                                action: { Task { await model.load(app) } })
                } else if model.isLoading {
                    SkeletonListView(rows: 4)
                } else {
                    form(categoriesByID)
                }
            }
        })
    }

    private var scopeHint: String {
        if model.scope.isEmpty {
            return "默认预算：没有单独设置的月份都沿用这一份。"
        }
        return model.scope + " 预算：只在该月生效，保存后未填的值会回落到默认预算。"
    }

    // MARK: - 范围切换

    @ViewBuilder
    private var scopeSwitcher: some View {
        // 无障碍大字号：一行放不下「默认预算 + 月份步进」，改纵向两行不再互相挤压
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                scopeChip("默认预算", active: model.scope.isEmpty) {
                    requestScope("")
                }
                monthSwitcher
            }
        } else {
            HStack(spacing: 10) {
                scopeChip("默认预算", active: model.scope.isEmpty) {
                    requestScope("")
                }
                Spacer(minLength: 8)
                monthSwitcher
            }
        }
    }

    /// 右侧月度切换：默认预算层显示「按月设置」入口；按月层显示紧凑 ‹ [yyyy-MM ▾] › 步进，
    /// 点中间胶囊弹出年月浮层（仍走 requestScope，未保存修改的确认拦截完整保留）
    @ViewBuilder
    private var monthSwitcher: some View {
        if model.scope.isEmpty {
            scopeChip("按月设置", active: false) {
                requestScope(model.currentMonth)
            }
        } else {
            HStack(spacing: 4) {
                Button {
                    requestScope(model.shiftedScope(-1))
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(monthPrevDisabled ? Theme.textFaint : Theme.text)
                        // 命中区加宽到 44：30pt 宽的箭头在手机上容易点空
                        .frame(minWidth: 44, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(monthPrevDisabled)
                .accessibilityLabel("上一个月")

                Button {
                    showMonthPopover = true
                } label: {
                    HStack(spacing: 2) {
                        Text(model.scope)
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(Theme.text)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 4)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
                .accessibilityLabel("选择预算月份")
                .accessibilityValue(model.scope)
                .popover(isPresented: $showMonthPopover, arrowEdge: .top) {
                    MonthPickerPopover(selectedMonth: model.scope, allowFuture: true) { picked in
                        showMonthPopover = false
                        requestScope(picked)
                    }
                    .presentationCompactAdaptation(.popover)
                }

                Button {
                    requestScope(model.shiftedScope(1))
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(monthNextDisabled ? Theme.textFaint : Theme.text)
                        .frame(minWidth: 44, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(monthNextDisabled)
                .accessibilityLabel("下一个月")
            }
        }
    }

    private var monthPrevDisabled: Bool {
        model.isSaving || model.isLoading || model.scope.isEmpty
            || model.scope <= MonthPickerMath.lowerBound
    }

    private var monthNextDisabled: Bool {
        model.isSaving || model.isLoading || model.scope.isEmpty
            || model.scope >= MonthPickerMath.upperBoundAll
    }

    private func scopeChip(_ text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.footnote.weight(active ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(active ? Theme.primarySoft : Theme.subtleBackground))
                .overlay(
                    Capsule().strokeBorder(active ? Theme.primary : Theme.border, lineWidth: 1)
                )
                .foregroundStyle(active ? Theme.primary : Theme.textSecondary)
                // 命中区拉到 44pt 高，视觉胶囊保持紧凑
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isSaving || model.isLoading)
    }

    private func requestScope(_ next: String) {
        guard next != model.scope, !model.isSaving else { return }
        // ""（默认预算）也是合法范围：之前用 `next >= "1900-01"` 校验会把空串拦下，
        // 导致永远无法切回默认预算（P0）
        guard BudgetModel.isValidScope(next) else { return }
        if model.isDirty {
            pendingScope = next
            showScopeConfirm = true
            return
        }
        Task { await model.switchScope(next, app: app) }
    }

    // MARK: - 上月结转

    private var carryBanner: some View {
        // iOS 26 起弃用 Text + Text 拼接：整句合成单条 Text 插值；
        // 内层显式 .font 的段落不受外层 .font(.footnote) 影响。
        // 插值段落先拆 let 局部变量再合成：单行字面量（含插值）不能跨行，
        // 也不给编译器留长表达式类型推断的坑
        // 草稿只在接受的正数金额时参与计算（负数 / 科学计数法不当金额展示）；
        // 否则回落服务端返回的「本月可用」——单月未设预算时服务端按默认预算算，
        // 不再把空白草稿误当 0
        let totalText = model.total.trimmingCharacters(in: .whitespaces)
        let draftTotal = Money.isValidAmount(totalText) ? (Money.parse(totalText) ?? 0) : nil
        let available = draftTotal.map { model.carryIn + $0 } ?? model.serverAvailable
        let carryLabel = Text("上月结转 ").foregroundColor(Theme.textSecondary)
        let carryAmount = Text("+¥" + Money.format(model.carryIn))
            .font(.footnote.weight(.semibold))
            .foregroundColor(Theme.primary)
        let availableLabel = Text("，本月可用 ").foregroundColor(Theme.textSecondary)
        // available 可能服务端算出负数（已超支）：signed 让负号落在 ¥ 前
        let availableAmount = Text(Money.signed(available))
            .font(.footnote.weight(.semibold))
            .foregroundColor(Theme.primary)
        let note = Text("（预算 + 结转，超支不产生负结转）").foregroundColor(Theme.textSecondary)
        return Text("\(carryLabel)\(carryAmount)\(availableLabel)\(availableAmount)\(note)")
            .privacyRedacted()
            .font(.footnote)
            .monospacedDigit()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.subtleBackground)
            )
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 表单

    private func form(_ categoriesByID: [Int: Category]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            totalField
            if let allocation = model.allocation {
                Text(allocation.text)
                    .privacyRedacted()
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(allocation.over ? Theme.danger : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            categorySection(categoriesByID)
            if !model.formError.isEmpty {
                Text(model.formError)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("不填表示不设预算，页面不显示进度条。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if model.clearable {
                    Button {
                        showClearConfirm = true
                    } label: {
                        Text("清空全部")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.danger)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(model.isSaving)
                }
            }
            saveButton
        }
    }

    private var totalField: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            Text("每月总预算（选填）")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("¥")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                TextField("如 5000", text: $model.total)
                    .monospacedDigit()
                    .keyboardType(.decimalPad)
                Text("元/月")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius)
                    .fill(Theme.insetBackground)
            )
        }
    }

    private func categorySection(_ categoriesByID: [Int: Category]) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("分类预算")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text("每个分类的月度上限")
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                }
                Spacer(minLength: 8)
                if !model.addingCategory {
                    Button {
                        model.addingCategory = true
                    } label: {
                        Label("添加", systemImage: "plus")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.primary)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .disabled(model.isSaving)
                }
            }
            // 行按 categoryId 定位（安全 Binding）：删除非末行或「清空全部」触发行重排时，
            // 旧下标 Binding 会让 ForEach 的动画 / 焦点回收摸到越界下标（Index out of range 崩溃）
            ForEach(model.categoryBudgets, id: \.categoryId) { budget in
                if model.categoryBudgets.first?.categoryId != budget.categoryId {
                    Rectangle()
                        .fill(Theme.borderLight)
                        .frame(height: 1)
                }
                budgetRow(safeBudgetBinding(budget.categoryId), categoriesByID)
            }
            if model.addingCategory {
                addRow
            } else if model.categoryBudgets.isEmpty {
                Text("还没有分类预算。给餐饮、居住这类大头设个上限，超了会在预算条提醒。")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var newCategorySentinel: Binding<Int> {
        Binding(
            get: { model.newCategoryID ?? 0 },
            set: { model.newCategoryID = $0 == 0 ? nil : $0 }
        )
    }

    private var addRow: some View {
        @Bindable var model = model
        // 两行布局：375pt 下一行塞不下 选择分类 + 金额 + 两个按钮
        return VStack(alignment: .leading, spacing: 10) {
            Picker("选择分类", selection: newCategorySentinel) {
                Text("选择分类").tag(0)
                ForEach(app.session.categories(of: .expense)) { category in
                    Text(category.name).tag(category.id)
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                TextField("0", text: $model.newCategoryAmount)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .keyboardType(.decimalPad)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.chipRadius)
                            .fill(Theme.insetBackground)
                    )
                    .frame(maxWidth: 120)
                    .accessibilityLabel("新分类预算金额")
                Spacer(minLength: 0)
                Button {
                    model.addCategoryBudget()
                } label: {
                    Label("确定", systemImage: "checkmark")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .disabled(model.isSaving)
                Button {
                    model.addingCategory = false
                    model.newCategoryID = nil
                    model.newCategoryAmount = ""
                    model.formError = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textMuted)
                .accessibilityLabel("取消添加分类预算")
            }
        }
    }

    /// 分类预算行的 categoryId 定位 Binding：get 找不到行时给占位值、set 找不到行时忽略。
    /// 行删除 / 清空全部后 SwiftUI 在重排动画与焦点回收期间仍可能读到旧行 Binding，越界下标会直接崩溃
    private func safeBudgetBinding(_ categoryID: Int) -> Binding<CategoryBudgetInput> {
        Binding(
            get: {
                model.categoryBudgets.first { $0.categoryId == categoryID }
                    ?? CategoryBudgetInput(categoryId: categoryID, amount: "")
            },
            set: { newValue in
                if let index = model.categoryBudgets.firstIndex(where: { $0.categoryId == categoryID }) {
                    model.categoryBudgets[index] = newValue
                }
            }
        )
    }

    /// 行内金额走 categoryId 定位的安全 Binding；分类名 / 颜色走一次性建好的索引
    private func budgetRow(_ row: Binding<CategoryBudgetInput>, _ categoriesByID: [Int: Category]) -> some View {
        let value = row.wrappedValue
        let name = categoryName(value.categoryId, categoriesByID)
        return HStack(spacing: 10) {
            Circle()
                .fill(Theme.categoryColor(categoriesByID[value.categoryId]?.color))
                .frame(width: 10, height: 10)
            Text(name)
                .font(.subheadline)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            TextField("0", text: row.amount)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .keyboardType(.decimalPad)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(Theme.insetBackground)
                )
                .frame(maxWidth: 120)
                .accessibilityLabel(name + "预算")
            Button {
                model.removeCategoryBudget(value.categoryId)
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textMuted)
            .accessibilityLabel("删除" + name + "预算")
            .disabled(model.isSaving)
        }
    }

    private func categoryName(_ categoryID: Int, _ categoriesByID: [Int: Category]) -> String {
        categoriesByID[categoryID]?.name ?? "#" + String(categoryID)
    }

    private var saveButton: some View {
        AsyncActionButton(
            title: model.isSaving
                ? "保存中…"
                : (model.scope.isEmpty ? "保存默认预算" : "保存 " + model.scope + " 预算"),
            style: .primary,
            busy: model.isSaving,
            disabled: model.isLoading
        ) {
            KeyboardHelper.dismiss()
            Task { await model.save(app) }
        }
    }
}
