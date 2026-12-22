import SwiftUI

// 任务 B6 · 年度预算卡（移植 Web 端 BudgetYearlyCard.vue）：年预算编辑 + YTD 进度
// （消费口径净支出，与月预算同口径）+ 近月实际迷你柱。无数据 / 请求失败 → 不显示本卡。

@MainActor
@Observable
final class BudgetYearlyModel {
    private(set) var data: BudgetYearly?
    var isEditing = false
    var draft = ""
    private(set) var isBusy = false
    var successTick = 0
    var errorTick = 0
    @ObservationIgnored private var gate = GenerationGate()
    /// 保存成功后记录的「budget:entries」revision 键：save 自己已更新 data，
    /// task(id:) 因 dataChanged 重触发时比对跳过，不再重复拉取
    @ObservationIgnored var loadedRevisionKey = ""

    /// 动态取当前年：跨年驻留页面后 load / save 都落到新年份，不再冻结启动时的年份
    var yearValue: Int { LedgerDate.currentYear() }

    /// 请求失败静默（预算页其余部分不受影响）
    @MainActor func load(_ app: AppModel) async {
        let token = gate.next()
        if let loaded = try? await app.services.budgets.yearly(year: yearValue),
           gate.isCurrent(token) {
            data = loaded
        }
    }

    func startEdit() {
        if let total = data?.total, total != 0 {
            draft = Money.plain(total)
        } else {
            draft = ""
        }
        isEditing = true
    }

    func cancelEdit() {
        isEditing = false
        draft = ""
    }

    /// 迷你柱的最大刻度（至少 1，避免除零）
    var maxMonth: Decimal {
        let maxAbs = (data?.months ?? []).map { $0.netExpense.absolute }.max() ?? 0
        return max(maxAbs, 1)
    }

    @MainActor func save(_ app: AppModel) async {
        guard !isBusy else { return }
        let clean = draft.trimmingCharacters(in: .whitespaces)
        // 留空 = 清除；填了必须是大于 0 的合法金额（"0" 无意义，直接拦下）
        if !clean.isEmpty && !Money.isValidAmount(clean) {
            app.toast.show("年度预算须为大于 0、最多两位小数的数字；留空则清除")
            errorTick += 1
            return
        }
        isBusy = true
        defer { isBusy = false }
        gate.invalidate()
        do {
            data = try await app.services.budgets.saveYearly(
                year: yearValue,
                BudgetYearlySaveRequest(total: clean.isEmpty ? nil : clean)
            )
            isEditing = false
            draft = ""
            successTick += 1
            app.dataChanged(domains: .budget)
            // dataChanged 刚 bump 过 revision：记录当前键，task(id:) 的重触发直接跳过
            loadedRevisionKey = String(app.revisions.budget) + ":" + String(app.revisions.entries)
            app.toast.success(clean.isEmpty ? "年度预算已清除" : "年度预算已保存")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            app.toast.error(APIError.message(error))
            errorTick += 1
        }
    }
}

@MainActor
struct BudgetYearlyCard: View {
    @Environment(AppModel.self) private var app
    @State private var model = BudgetYearlyModel()

    var body: some View {
        // .task 挂在最外层：data 为 nil 时也要发起首次加载（挂在内层会永远不触发）
        Group {
            if let data = model.data {
                PanelCard(title: String(model.yearValue) + " 年度预算",
                          caption: "全年口径 · 与逐月预算独立生效",
                          systemImage: "calendar",
                          action: Group {
                              if !model.isEditing {
                                  Button {
                                      model.startEdit()
                                  } label: {
                                      // 与正文「total > 0 才显示进度」同一口径：负数 / 0 都算没设
                                      Text((data.total ?? 0) > 0 ? "编辑" : "设置")
                                          .font(.footnote.weight(.semibold))
                                  }
                                  .buttonStyle(.plain)
                                  .foregroundStyle(Theme.primary)
                                  .frame(minHeight: 44)
                                  .contentShape(Rectangle())
                              }
                          },
                          content: {
                    VStack(alignment: .leading, spacing: 10) {
                        if model.isEditing {
                            editRow
                        } else if let total = data.total, total > 0 {
                            display(total)
                        } else {
                            Text("还没设年度预算——设一个全年总盘子，配合逐月预算双层把控。点右上「设置」。")
                                .font(.caption)
                                .foregroundStyle(Theme.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                })
            }
        }
        .task(id: String(app.revisions.budget) + ":" + String(app.revisions.entries)) {
            // save 已带着最新 data 返回：这轮因 dataChanged 的重触发直接跳过
            if model.loadedRevisionKey == String(app.revisions.budget) + ":" + String(app.revisions.entries) {
                return
            }
            guard !model.isBusy else { return }
            await model.load(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
    }

    // MARK: - 编辑行（留空清除）

    private var editRow: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            TextField("0.00（留空清除）", text: $model.draft)
                .monospacedDigit()
                .keyboardType(.decimalPad)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(Theme.insetBackground)
                )
                .onSubmit {
                    Task { await model.save(app) }
                }
            Button {
                Task { await model.save(app) }
            } label: {
                Text(model.isBusy ? "保存中…" : "保存")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .disabled(model.isBusy)
            Button {
                model.cancelEdit()
            } label: {
                Text("取消")
                    .font(.footnote)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textSecondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    // MARK: - 展示态

    private func display(_ total: Decimal) -> some View {
        let spent = max(model.data?.spentYtd ?? 0, 0)
        // 危险红用精确比较 spent >= total：先把 99.5% 舍入成 100% 再判断，
        // 会把没超支的月份误染红；预警线（80%）同样不经过 Int 舍入
        let over = spent >= total
        let warn = !over && spent * 10 >= total * 8
        let pct = Self.displayPercent(spent: spent, total: total)
        let ratioText = pct.map { "（" + String($0) + "%）" } ?? ""
        // 插值段落先拆 let 局部变量再合成：单行字面量（含插值）不能跨行，
        // 也不给编译器留长表达式类型推断的坑
        let budgetLabel = Text("年预算 ").foregroundColor(Theme.textSecondary)
        let budgetAmount = Text("¥" + Money.format(total)).foregroundColor(Theme.textHeading)
        let spentLabel = Text(" · 年初至今净支出 ").foregroundColor(Theme.textSecondary)
        // 净支出可能为负（退款大于消费）：带符号格式，别渲染成 "¥-123.45"
        let spentAmount = Text(Money.signed(model.data?.spentYtd ?? 0))
            .foregroundColor(over ? Theme.danger : Theme.textHeading)
        let ratioLabel = Text(ratioText)
            .foregroundColor(over ? Theme.danger : (warn ? Theme.warning : Theme.textSecondary))
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(budgetLabel)\(budgetAmount)\(spentLabel)\(spentAmount)\(ratioLabel)")
                .font(.footnote)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            ProgressBar(progress: Double(min(pct ?? 0, 100)) / 100,
                        tint: over ? Theme.danger : (warn ? Theme.warning : Theme.primary),
                        height: 8)
            if let months = model.data?.months, !months.isEmpty {
                miniBars(months)
            }
        }
        .privacyRedacted()
    }

    /// 进度百分数（0–100）：达成（spent >= total）才显示 100，未达成封顶 99——
    /// 99.5% 舍入成 100% 会与红绿判断矛盾；total ≤ 0 或 Double 溢出 / NaN / 无穷 → nil 不显示
    nonisolated private static func displayPercent(spent: Decimal, total: Decimal) -> Int? {
        guard total > 0 else { return nil }
        let ratio = spent.doubleValue / total.doubleValue * 100
        guard ratio.isFinite else { return nil }
        if spent >= total { return 100 }
        let rounded = Swift.min(Swift.max(ratio, 0), 100).rounded()
        return Swift.min(Int(rounded), 99)
    }

    /// 近月实际迷你柱：高度按 |netExpense| / 峰值，底标月份数字；峰值一帧只算一次。
    /// 负净支出（退款多于消费）用收入绿区分，不再和普通支出柱同色难辨
    private func miniBars(_ months: [BudgetYearlyMonth]) -> some View {
        let peak = model.maxMonth.doubleValue
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(months) { month in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(month.netExpense < 0 ? Theme.income.opacity(0.45) : Theme.primary.opacity(0.45))
                        .frame(height: barHeight(month.netExpense, peak: peak))
                    Text(String(LedgerDate.monthNumber(of: month.month)))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textMuted)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(miniBarsSummary(months))
    }

    /// 迷你柱的读屏摘要：只说结构（月数 / 净收入月数），不带具体金额（金额走隐私遮罩口径）
    private func miniBarsSummary(_ months: [BudgetYearlyMonth]) -> String {
        var text = "近 " + String(months.count) + " 个月净支出迷你柱状图"
        let netIncomeMonths = months.filter { $0.netExpense < 0 }.count
        if netIncomeMonths > 0 {
            text += "，其中 " + String(netIncomeMonths) + " 个月收入大于支出（绿色柱）"
        }
        return text
    }

    private func barHeight(_ netExpense: Decimal, peak: Double) -> CGFloat {
        let ratio = netExpense.absolute.doubleValue / peak
        return max(2, min(CGFloat(ratio) * 30, 30))
    }
}
