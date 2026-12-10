# 任务 B6 · 资金账户（含信用卡账单 / 对账）+ 周期账单（含还款计划）+ 预算（月度 / 逐月 / 年度）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\components\{AccountManager,RecurringManager,BudgetManager,BudgetYearlyCard}.vue`、
`lib\recurring.ts`（计算已由 A5 实现为 `RecurringMath`，你只做 UI）

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.6**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Route`、`AppSheet`、`TransferSeed`、`EditorMode`）
5. `docs/01b-CONTRACT-CORE.md` §1.1–§1.2、§1.5（`RecurringMath`）、§3.3、§3.7、§4.1（`SessionStore.invalidateBudget / loadBudget`）
6. `docs/01a-CONTRACT-MODELS.md` §3、§5、§8、§9（`Account`、`CreditBill`、`BudgetOverview`、`BudgetYearly`、`Recurring`）
7. 上面列出的 Web 源
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

「我的 → 记账设置」里的三个管理页：资金账户、周期账单、预算管理。

## 你负责的文件（只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Accounts/AccountsSettingsView.swift` | `AccountsSettingsView` + `AccountsModel` |
| `FamilyBills/Features/Accounts/AccountFormSheet.swift` | `AccountFormSheet(account: Account?)` + `AccountFormModel` |
| `FamilyBills/Features/Accounts/ReconcileSheet.swift` | `ReconcileSheet(account: Account)` + `ReconcileModel` |
| `FamilyBills/Features/Accounts/CreditBillCard.swift` | `CreditBillCard` |
| `FamilyBills/Features/Recurring/RecurringSettingsView.swift` | `RecurringSettingsView` + `RecurringRulesModel` |
| `FamilyBills/Features/Recurring/RecurringFormSheet.swift` | `RecurringFormSheet(rule: Recurring?)` + `RecurringFormModel` |
| `FamilyBills/Features/Recurring/RepaymentPlanSheet.swift` | `RepaymentPlanSheet(rule: Recurring)` |
| `FamilyBills/Features/Budget/BudgetSettingsView.swift` | `BudgetSettingsView` + `BudgetModel` |
| `FamilyBills/Features/Budget/BudgetYearlyCard.swift` | `BudgetYearlyCard` |

## 资金账户 `AccountsSettingsView`（`AccountManager.vue`）

* `.navigationTitle("资金账户")`；trailing「添加」→ `AccountFormSheet(account: nil)`（本地 Sheet）。
* `AccountsModel`：`accounts`、`bills`、`isLoading`、`offlineSince`、`totalBalance`；`load(_:)`（账户列表 → 有信用卡才取 `creditBills()`；
  失败回退缓存 `{accounts, bills}`，键 `accounts:<familyId>`，存为文件内私有 `Codable` 结构体）；写操作成功后重载并 `app.dataChanged()`。
* 账户行：`CategoryIconView(name: account.icon)`、名称（信用卡标签 / 已归档）、
  「账单日 x 日 · 还款日 y 日」或「期初 ¥…」+「对账 {时间}」、余额（信用卡欠款「欠款 ¥…」危险色；归档「归档」；其余「余额」`Money.signed`）。
  * 点击行 → 账户流水 `app.router.open(.accountFlow(accountID: account.id))`。
  * `swipeActions`：leading「流水」；trailing「编辑」「对账」「删除 / 恢复」；另加同样四项的 `contextMenu`。
  * 编辑 → `AccountFormSheet(account: account)`；对账 → `ReconcileSheet(account:)`；删除 / 恢复需确认（文案见 Web）→ `deleteAccount` / `restoreAccount` → toast。
* 底部「账户合计（净额） ¥…」+ 公式说明「= 期初 + 收入 − 支出 + 转入 − 转出（信用卡欠款为负数自动冲抵）」。
* 空态「还没有资金账户。把常用的微信、支付宝、储蓄卡加进来，记账时可以选择，也能记录账户间转账。」；离线横幅「当前为离线数据 · 缓存于 HH:mm，可能不是最新。」+ 重新加载。
* **信用卡账单**（`CreditBillCard`，每张卡）：名称 + 还款日文案（`dueLabel`：已过还款日 n 天 / 今天还款日 / 还有 n 天 / M 月 D 日还款；逾期且有欠款 → 边框 `Theme.danger`）；
  四格 本期应还 / 已还 / 账单 / 未出账单 / 当前欠款或余额；「{periodStart} ~ {statementDate} 账单 · 账单日 x / 还款日 y」+「还款」→
  `app.sheets.present(.editor(.newTransfer(TransferSeed(inAccountID: bill.accountId, note: "信用卡还款"))))`。
* **AccountFormSheet**：账户名称（≤ 20）、类型切换（资产账户 / 信用卡，分段）、信用卡时账单日（1–28）/ 还款日（1–31）`Picker` + 两段说明、
  图标选择（7 个：wallet / message-circle / smartphone / credit-card / banknote / piggy-bank / landmark）、期初余额（提示按类型不同）；
  编辑时若 `lastReconciledAt` 非空显示「上次对账：…（调整 ±¥…）」。校验：名称必填；期初 `Money.isDecimalText` 否则「期初余额最多两位小数」。
  成功 toast「账户已更新 / 账户已添加」。
* **ReconcileSheet**：说明 + 「系统当前记的余额是 ¥x」；输入当前真实余额（允许负数）→ 实时预览「将调整 ±¥…（差额并入期初余额）」→「校准」→
  `reconcile(id:currentBalance:)` → toast「已校准，当前 ¥x」。校验「请输入当前真实余额（最多两位小数）」。

## 周期账单 `RecurringSettingsView`（`RecurringManager.vue`）

* `.navigationTitle("周期账单")`；trailing「添加」；`task(id: app.revision)` 重载 `recurring.list()`（只显示 `active` 的）；已完结的排在最后。
* 行：`CategoryIconView` + 标题（备注或分类名；收入 / 未开始 / 已完结 标签）+ 金额「¥x /月|周|年|N天」；
  第二行 `RecurringMath.frequencyLabel` ·「{付款人} 付款」·「下次 {日期}（明天 / N 天后）」；起止日期与「还剩 n 期（约 …）」；
  还款进度条（点击 → `RepaymentPlanSheet`）+ 「已还 ¥…（a/b 期）· 剩 ¥… · pct%」。
  * `swipeActions` / `contextMenu`：「立即记账」（仅生效中，`usage.track(.recurringAdvance)`）、「跳过本期」（仅生效中，确认）、「编辑」、「停用」（确认文案按频率）。
  * 成功 toast：「已补记本期账目」「本期已跳过」「周期账单已更新 / 已添加」「已停用」。
* **RecurringFormSheet**：类型切换（支出 / 收入）、金额（标题随频率）、分类网格（随类型）、频率 `Picker`、扣款日（按频率：周几 / 月+日 / 间隔天数 2–365 / 每月几日）、
  付款人、起始日期 / 截止日期（可选，可清除；截止不早于今天）、备注；说明文案照 Web；校验与提交字段见 `03 §3.6`。
* **RepaymentPlanSheet**：标题「还款计划 · {备注或分类}」；进度条 + 汇总；剩余期次列表（「第 n 期」「· 下次」、日期、金额）；「已全部结清，共 N 期。」；截断提示。

## 预算管理 `BudgetSettingsView`（`BudgetManager.vue` + `BudgetYearlyCard.vue`）

* `.navigationTitle("预算管理")`；页面 = `BudgetYearlyCard`（顶部）+ 月度预算卡。
* **BudgetYearlyCard**：`budgets.yearly(year: 当前年)` 有数据才显示；「{year} 年度预算 · 全年口径 · 与逐月预算独立生效」；右上「设置 / 编辑」；
  展示：年预算、YTD 净支出（≥100% 用危险色）、百分比、进度条、近月迷你柱；编辑态：输入框（留空清除）+ 保存 / 取消；校验「年度预算须为 0–99,999,999.99 的数字」；
  成功 toast「年度预算已保存 / 已清除」。空态「还没设年度预算——设一个全年总盘子，配合逐月预算双层把控。点右上「设置」。」
* **BudgetModel**（月度预算，照 `BudgetManager.vue` 的全部逻辑）：
  * `scope: String`（空 = 默认预算）、`currentMonth`、`total`、`categoryBudgets: [CategoryBudgetInput]`、`carryIn`、`loading`、`loadError`、`isSaving`、`formError`、
    `addingCategory`、`newCategoryID: Int?`、`newCategoryAmount`、`isDirty`（`baseline` 与 `encodeEdits` 比较）。
  * `load(_:)`：`budgets.overview(month:)` → 填充表单并写 `baseline`。
  * 切换范围（默认 / ‹ 某月 ›）：有未保存修改 → 确认「切换预算月份？/ 当前修改还没有保存。」；`shiftScope` 用 `LedgerDate.shiftMonth`。
  * 提示文案：默认「默认预算：没有单独设置的月份都沿用这一份。」；某月「{scope} 预算：只在该月生效，保存后未填的值会回落到默认预算。」；
    `scope` 非空且 `carryIn > 0`：「上月结转 +¥x，本月可用 ¥y（预算 + 结转，超支不产生负结转）」。
  * 表单：每月总预算（选填）、分配反馈（`allocation`：未设总预算 / 超出 / 恰好 / 剩余）、分类预算行（分类色点 + 名称 + 金额输入 + 删除）、
    「添加」行（`Picker` 选支出分类 + 金额 + 确定）、清空全部（确认）、「不填表示不设预算，页面不显示进度条。」、保存按钮（「保存默认预算」/「保存 {scope} 预算」）。
  * 保存：校验总预算与每个分类预算（`Money.isValidAmount`，文案见 Web）→ `budgets.save(month:scope == "" ? nil : scope, BudgetSaveRequest(total: 空则 nil, categories:))` →
    `app.session.invalidateBudget()` → `await app.session.loadBudget(force: true)` → 更新 `baseline` → toast。
  * 离开页面时若有未保存修改：`.navigationBarBackButtonHidden(model.isDirty)` + 自定义返回按钮 → 确认「离开预算设置？/ 当前修改还没有保存。」→「放弃修改」/「继续编辑」。

## 自检

1. `python -I tools/check_swift.py --only Features/Accounts`、`Features/Recurring`、`Features/Budget`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`AccountsSettingsView`、`RecurringSettingsView`、`BudgetSettingsView` 为 0。
3. 逐条核对 `03 §3.6`；文案逐字对照四个 Vue 文件。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
