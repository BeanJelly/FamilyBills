# 任务 B8 · 待收回（报销 / 代垫）+ 月度对账单 Sheet + 订阅与财务日历

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\views\{ReceivablesView,SubscriptionsView}.vue`、
`components\StatementDrawer.vue`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.8**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Route`、`AppSheet`、`SheetCoordinator`、`ReceivableEditorContext`）
5. `docs/01b-CONTRACT-CORE.md` §1.1–§1.5、§3.2、§3.4、§3.5、§3.10、§4.1（`SettlementService`、`StatementService`、`RecurringMath`、`FeaturesStore`）
6. `docs/01a-CONTRACT-MODELS.md` §6、§7、§9、§10（`ReceivableView`、`ReceivableListItem`、`StatementDetail`、`Recurring`、`GoalBrief`）
7. 上面列出的 Web 源
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`；`FamilyBills/Features/Ledger/ReceivableEditorSheet.swift`
   （B3 实现：`ReceivableEditorSheet(context: ReceivableEditorContext, onSaved: (() -> Void)? = nil)`——先 `Grep` 确认真实签名再调用，不要自己实现）

## 目标

待收回列表页、月度对账单根级 Sheet、订阅与财务日历页。

## 你负责的文件（只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Receivables/ReceivablesView.swift` | `ReceivablesView` + `ReceivablesModel` |
| `FamilyBills/Features/Receivables/ReceivableDetailSheet.swift` | `ReceivableDetailSheet`（本地 Sheet：事项详情与操作）+ `ReceivableDetailModel` |
| `FamilyBills/Features/Receivables/ReceivableHistorySheet.swift` | `ReceivableHistorySheet`（事项历史，本地 Sheet） |
| `FamilyBills/Features/Statements/StatementSheet.swift` | `StatementSheet(statementID: Int)`（根级 Sheet）+ `StatementSheetModel` |
| `FamilyBills/Features/Subscriptions/SubscriptionsView.swift` | `SubscriptionsView` + `SubscriptionsModel` + `FinanceCalendar`（文件内私有视图） |

## 待收回 `ReceivablesView`（`ReceivablesView.vue`）

* `.navigationTitle("待收回")`（`.navigationSubtitle` 不用）；trailing：类型 `Picker(.menu)`（全部类型 / 报销 / 代垫）、进度 `Picker(.menu)`
  （未收齐（进行中）默认 / 未收回 / 部分收回 / 已收齐 / 已取消 / 全部）、「只看逾期」`Toggle` 样式按钮（`overdueOnly`）。
* 汇总（`PanelCard` 三格）：待收回 / 已逾期（> 0 危险色）/ 事项数。
* 列表：`counterparty`（逾期 chip）、来源「{分类} ¥x · {日期} · 付款 {付款人}」、「约定 ¥x · 已收 ¥y · 待收 ¥z」、进度 chip、约定日期。
* 游标分页（`settlement.receivables(kind:progress:overdue:cursor:size:)`，20）；「加载更多事项」；筛选变化清空列表。
* 空态「当前没有待收回的事项 / 在账单的支出详情 · 结算区可以标记待报销或代垫。」（非默认筛选：「该筛选下没有事项」）。
* 点击行 → `ReceivableDetailSheet(item:)`（本地 Sheet）：
  * `settlement.receivable(id:)` 取详情；Hero：待收金额（逾期危险色、已取消删除线）+「{counterparty} · {进度文案} · 预计 {日期}」；
    字段：约定金额 / 已收到账 / 原消费 / 原付款人 / 发生日期 / 备注；到账记录列表。
  * 操作（`features.settlement.createReimbursement` 且 `active`）：「登记到账」(SETTLED 禁用) /「调整约定」→ 本地嵌套 Sheet
    `ReceivableEditorSheet(context:)`，`onSaved` → 刷新详情与列表；「取消事项」（确认）/「恢复事项」；「历史」→ `ReceivableHistorySheet`；
    底部 `EntryHistoryView`（B3 实现，`init(entryID:active:)`——`Grep` 确认后使用；不存在则省略并在汇报说明）。
  * 成功后 `app.dataChanged()`；进度文案：`receivableProgressLabel`（已取消 / 已收齐 / 部分收回 / 未收回）。
* `ReceivableHistorySheet`：`settlement.receivableHistory(id:beforeID:size:)`；动作 标记 / 更新 / 取消 / 恢复；「加载更早事项历史」。

## 月度对账单 `StatementSheet`（`StatementDrawer.vue`；根级 Sheet，关闭 → `app.sheets.dismiss()`）

* `task(id: statementID)`：`statements.detail(id:)`；加载 / 错误（重试）状态。
* 版式（`ScrollView`，`.presentationDetents([.large])`）：
  1. 标题「{N} 月对账单」；`reopenedDiff` 提示条（「重新对账后的快照：比上一版多 / 少 n 笔、净支出增加 / 减少 ¥x。」）。
  2. 摘要：「净支出（消费口径）」+ 大字 `Money.signed` +「第 v 版快照」；收入 / 结余 / 笔数；资金流参考行。
  3. 「钱花在哪里」分类条（名称 + 占比条 + 金额）；「两个人的收支」；「还挂着的待收回」（未清事项、合计、逾期）；删改提示。
  4. 「等大家确认 / 已对清」：每位成员（已确认 = `Theme.primary` 圆 + 对勾；未确认 = 虚线圆）+「确认于 … / 还没确认」。
  5. 操作（`app.features.current?.statement.confirm == true`）：未对清 =「有疑问」「确认无误」；已对清 =「重新对账」；
     「有疑问」展开说明输入框（≤ 200）+「把疑问发给对方」（空说明 toast「写一句疑问说明，对方才知道哪里对不上」）。
  6. 「操作记录」：动作（确认 / 重新对账 / 疑问）· 操作人 · 时间。
* 动作后用返回的详情刷新；toast 文案照 Web（「已对清，这个月的账闭环了」「已确认，等对方确认」「已重新打开，快照按最新账目更新」「疑问已发给对方」）。

## 订阅与日历 `SubscriptionsView`（`SubscriptionsView.vue`）

* `.navigationTitle("订阅与日历")`；并发加载：`entries.subscriptionsOverview()`、`recurring.list()`、`accounts.list()`、
  `savings.list()` → 映射为 `[GoalBrief]`（后三者失败按空数组）。
* **固定成本总览**（三格）：每月固定支出（+「年合计 ¥x」）/ 周期收入（月化等价）/ 生效规则（条周期账单）。
* **即将扣款**：`daysUntil >= 0` 的前 8 条：分类首字图标 + 「分类 · 备注」+「{nextDue} · {频率}」+ 金额 + 倒计时（今天 / 明天 / N 天后；≤ 3 天危险色）；
  空态「还没有生效的周期账单。去「周期账单」添加房租/订阅等固定支出。」
* **财务日历**（`FinanceCalendar`）：月份切换（‹ yyyy-MM ›，不可到未来月）；周一起始的 7 列网格（周标题一…日）；
  每格日期 + 最多 4 个色点（周期扣款 = 分类色或主色；账单日 / 还款日 = 危险色；储蓄目标日 = 收入色；今天高亮描边）；图例；
  本月事件列表（「{d} 日 事件」）。事件来源：生效中周期规则的 `RecurringMath.plan(rule)?.upcoming`（落在当月的）、
  未归档信用卡的账单日 / 还款日（`min(day, 当月天数)`）、目标日落在当月的储蓄目标。
* 频率文案：每月 / 每周 / 每年 / 每 N 天。

## 自检

1. `python -I tools/check_swift.py --only Features/Receivables`、`Features/Statements`、`Features/Subscriptions`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`ReceivablesView`、`StatementSheet`、`SubscriptionsView` 为 0。
3. 逐条核对 `03 §3.8`；文案逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
