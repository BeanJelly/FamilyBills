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

    /// 年度预算允许 0（留空才清除），格式与上限规则同 Money（≤ 99,999,999.99）
    private func isValidDraft(_ text: String) -> Bool {
        !text.hasPrefix("-") && Money.isDecimalText(text)
    }

    /// YTD 进度百分比（total 未设 / ≤ 0 → nil）
    var pct: Int? {
        guard let total = data?.total, total > 0 else { return nil }
        let spent = data?.spentYtd ?? 0
        return Int((spent.doubleValue / total.doubleValue * 100).rounded())
    }

    /// 迷你柱的最大刻度（至少 1，避免除零）
    var maxMonth: Decimal {
        let maxAbs = (data?.months ?? []).map { $0.netExpense.absolute }.max() ?? 0
        return max(maxAbs, 1)
    }

    @MainActor func save(_ app: AppModel) async {
        guard !isBusy else { return }
        let clean = draft.trimmingCharacters(in: .whitespaces)
        if !clean.isEmpty && !isValidDraft(clean) {
            app.toast.show("年度预算须为 0–99,999,999.99 的数字")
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
                                      Text(data.total != nil && data.total != 0 ? "编辑" : "设置")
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
        let pct = model.pct
        let over = (pct ?? 0) >= 100
        let ratioText = pct.map { "（" + String($0) + "%）" } ?? ""
        // 插值段落先拆 let 局部变量再合成：单行字面量（含插值）不能跨行，
        // 也不给编译器留长表达式类型推断的坑
        let budgetLabel = Text("年预算 ").foregroundColor(Theme.textSecondary)
        let budgetAmount = Text("¥" + Money.format(total)).foregroundColor(Theme.textHeading)
        let spentLabel = Text(" · 年初至今净支出 ").foregroundColor(Theme.textSecondary)
        let spentAmount = Text("¥" + Money.format(model.data?.spentYtd ?? 0))
            .foregroundColor(over ? Theme.danger : Theme.textHeading)
        let ratioLabel = Text(ratioText).foregroundColor(Theme.textSecondary)
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(budgetLabel)\(budgetAmount)\(spentLabel)\(spentAmount)\(ratioLabel)")
                .font(.footnote)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            ProgressBar(progress: Double(min(pct ?? 0, 100)) / 100,
                        tint: over ? Theme.danger : Theme.primary,
                        height: 8)
            if let months = model.data?.months, !months.isEmpty {
                miniBars(months)
            }
        }
        .privacyRedacted()
    }

    /// 近月实际迷你柱：高度按 |netExpense| / 峰值，底标月份数字；峰值一帧只算一次
    private func miniBars(_ months: [BudgetYearlyMonth]) -> some View {
        let peak = model.maxMonth.doubleValue
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(months) { month in
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.primary.opacity(0.45))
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
        .accessibilityHidden(true)
    }

    private func barHeight(_ netExpense: Decimal, peak: Double) -> CGFloat {
        let ratio = netExpense.absolute.doubleValue / peak
        return max(2, min(CGFloat(ratio) * 30, 30))
    }
}
