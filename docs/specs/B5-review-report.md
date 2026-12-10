# 任务 B5 · 月度复盘 / 年度报告（分享长图）/ 家庭净资产 / 账户流水

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\views\{ReviewView,ReportView,NetWorthView,AccountFlowView}.vue`、
`lib\reportCard.ts`（年报分享长图的内容与版式）、`lib\format.ts`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文——**§5 图表配方 (b)** 用于净资产走势）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.5**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Router`、`SheetCoordinator`、`AppModel`）
5. `docs/01b-CONTRACT-CORE.md` §1.1–§1.2、§3.3、§3.6、§4.2（`StatisticsService`、`AccountService`、`OfflineCache`）
6. `docs/01a-CONTRACT-MODELS.md` §3、§5、§13（`EntriesPage`、`TransferPage`、`NetWorth`、`ReviewData`、`HealthReport`、`ReportData`）
7. 上面列出的 Web 源
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

四个只读的统计类页面：月度复盘、年度报告（含分享长图）、家庭净资产、账户流水。

## 你负责的文件（只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Review/ReviewView.swift` | `ReviewView(initialMonth: String?)` + `ReviewModel` |
| `FamilyBills/Features/Report/ReportView.swift` | `ReportView(year: Int)` + `ReportModel` |
| `FamilyBills/Features/Report/ReportCardView.swift` | `ReportCardView`（分享长图的 SwiftUI 版式） |
| `FamilyBills/Features/Report/ReportCardRenderer.swift` | `ReportCardRenderer`（`ImageRenderer` → PNG 文件） |
| `FamilyBills/Features/NetWorth/NetWorthView.swift` | `NetWorthView` + `NetWorthModel` |
| `FamilyBills/Features/NetWorth/AccountFlowView.swift` | `AccountFlowView(accountID: Int)` + `AccountFlowModel` + `FlowRow` |

## ReviewView（`ReviewView.vue`）

* `.navigationTitle("月度复盘")`；导航栏 principal：`MonthPicker(month:, allowFuture: false)`。
* `task(id: model.month)`：`statistics.review(year:monthNumber, month:, regenerate: false)`；首次拿到数据后 `statistics.healthCheck()` 一次。
* 内容（`ScrollView` + `LazyVStack`，`PanelCard`）：
  1. `SummaryCards(totals: data.statistics.totals, expenseLabel: "家庭支出")`（`expenseLabel` = `Beneficiary.label("HOME", members:) + "支出"`）+ `BudgetBar`。
  2. **月报摘要**（`sparkles` 图标；右上按钮「生成摘要 / 重新生成 / 生成中…」→ `review(regenerate: true)`；失败（`summary == nil`）toast `summaryError`）：
     有摘要显示正文；`summaryError` 显示「…（其余复盘内容不受影响）」；都没有显示「点「生成摘要」，AI 会根据本月数据写一段家常复盘。」。
     标题下的小字：`summaryMeta`（生成于 yyyy-MM-dd HH:mm（设备本地时区）· 已缓存 · 账目有更新，点「重新生成」刷新）。
  3. **分类异动**（最多 8 条）：图标 + 名称（「异常」chip）+「上月 ¥x → 本月 ¥y」+ 右侧「新增」或 ±pct%。
  4. **储蓄目标**：名称、`¥已存 / ¥目标 · 目标 日期`、pct、进度条。
  5. **对账闭环**：状态文案（`NONE`「当月还没有对账单」/ `OPEN`「对账单确认中」/ `CLOSED`「该月已对清」）+「去账单页处理」→
     `app.router.showLedgerStatement(month: model.month)`。
  6. **财务体检**：三张卡（应急金覆盖 / 信用卡使用 / 最近储蓄率）+ 色点（good = `Theme.income`、warn = `Theme.warning`、bad = `Theme.danger`、unknown = `Theme.textFaint`）+
     说明行「应急金 ≥3 个月支出为健康；信用卡欠款 ≤1 个月支出为健康；储蓄率 ≥20% 为健康。规则固定可核对，不做主观评分。」
* 加载 / 错误 / 离线：骨架、`AsyncStateView(kind: .error, title: "复盘没加载出来", …)`。

## ReportView（`ReportView.vue` + `reportCard.ts`）

* `.navigationTitle("年度报告")`；`task(id: year)`：并发 `report(year:)` 与 `report(year: year - 1)`（后者失败忽略）。
* 版式：
  1. Hero：「我们的 {year}」+「截至 N 月」（当年）/「全年记录」。
  2. 工具栏「分享年度账单」→ `ReportCardRenderer.render(report:year:)` → PNG → 本地 Sheet（文件名 + `ShareLink(item: url)`）；失败 toast「当前设备无法生成图片」。
  3. 三张数字卡：全年支出 / 全年收入 / 收支结余（负数 `−¥`，`Theme.danger`），数字用 `AnimatedMoneyText`。
  4. 「较 {year-1} 年：」chip 行（支出 ±x% / 收入 ±x% / 结余 ±¥）——仅去年有数据时。
  5. **月度节奏**：12 根柱（纯 SwiftUI：`HStack(alignment: .bottom)`，高度 = expense / max；峰值为 `Theme.primaryDark` 且标注「全年最高」；柱下月份；有数据的月份上方金额）。
  6. **钱花在哪里**：TOP5 行（序号 / 分类图标 / 名称 / 金额 + 笔数 / 分类色进度条）。
  7. **月度对账**（`features.statement.read` 且该年有对账单时）：12 格网格（已对清 = `Theme.primarySoft` + 对勾；待确认 x/y；无 = 「—」），点击 `app.sheets.present(.statement(id:))`。
  8. **两个人的贡献**：头像（按序号 tone）+ 昵称 + 支出 / 收入 / 笔数。
  9. **这一年的一些数字**：记账天数 / 总笔数 / 日均支出 / 最大一笔（备注或「支出」+ 日期）。
  10. 页脚「小家账本 · {year} 年度记录」。
* `year` 合法范围 `2000…2100`，否则用当前年。

## ReportCardView / ReportCardRenderer

* `ReportCardView(report: ReportData, year: Int)`：固定宽 375pt 的竖版长图（Web 端 750 逻辑宽的一半，出图 2x 即 750px）：
  品牌头「小 家 账 本」+「{year} 年度账单」+「两个人的家庭账本 · 记下这一年」；三大数字卡；月度节奏（12 柱）；TOP5；
  两个人的贡献（两位成员头像 + 支出 + 笔数）；「这一年的一些数字」；页脚。全部 `privacyRedacted()` 不需要（分享图不打码，同 Web）。
* `ReportCardRenderer.render(report:year:) -> URL?`：`@MainActor`；`ImageRenderer(content: ReportCardView(...).frame(width: 375))`，
  `scale = 2`；`renderer.uiImage?.pngData()` → 写入临时目录 `小家账本_{year}年度账单.png` → 返回 `URL`（失败返回 `nil`）。

## NetWorthView（`NetWorthView.vue`）

* `.navigationTitle("家庭净资产")`；`task`：`accounts.netWorth()`；离线降级（缓存键 `networth:<familyId>`，校验 `accounts`、`history` 为数组）。
* 版式：
  1. Hero 卡：「家庭净资产」+ 大字 `¥…`（负数 `Theme.danger` +「（负）」）+ 资产（`Theme.income`）/ 信用卡负债（`Theme.danger`，`−¥`）。
  2. **近 12 个月走势**：`Chart` 三条线（净资产 = 主色 + 面积；资产 = 收入色虚线；负债 = 危险色虚线；x = 点序号；图例 `.top`）+ `DisclosureGroup`「查看完整月度数据」
     （月份 / 资产 / 负债 / 净资产）+ 口径说明「历史曲线按当前有效账目回放：删除或修改历史账目、账户「对账」校准，都会按新口径刷新历史。」
  3. **账户构成**：每行图标 + 名称（信用卡标签）+ 余额（欠款 `欠款 ¥…` 危险色；信用卡正余额标注「（有溢存）」）；
     空态「还没有资金账户。在「我的 → 资金账户」添加后，这里会展示资产与负债全貌。」+ 说明「家庭共同账户与个人账户一起算——成员间转账只在家庭内部移动钱，不影响净资产。」
* 三条线：分别画三次 `AreaMark`（仅净资产）/ `LineMark`；图例用 `foregroundStyle(by: .value("系列", "净资产"))` +
  `.chartForegroundStyleScale(["净资产": Theme.primary, "资产": Theme.income, "负债": Theme.danger])` + `.chartLegend(position: .top)`。

## AccountFlowView（`AccountFlowView.vue`，`init(accountID: Int)`）

* 标题「流水 · {账户名}」；头部卡：图标、名称（信用卡 / 已归档标签）、「当前欠款 / 当前余额 ¥…」、紧凑月份切换（‹ 月份 Menu ›，不可翻到未来月）；
  四格 本月支出 / 本月收入 / 本月转入 / 本月转出。
* 数据：`accounts.list()` 找账户（找不到 → 「账户不存在或已被删除」）；并发 `entries.list(EntryListQuery(start:end:accountId:size: 100))` 与
  `accounts.transfers(start:end:accountID:accountId, size: 100)`。
* `FlowRow`（`key / date / time / label / sub / icon / amount / positive / isTransfer`）合并后按日期倒序、同日按时刻倒序；按日分组（`LedgerDate.dayLabel`）。
  转账：转出 = `amount + fee`（负）、转入 = `amount`（正）；标签「转至 {inAccountName}」/「来自 {outAccountName}」。
* 超出 100 条提示「本月流水较多，仅展示最近 100 条收支与 100 条转账；完整列表可用账单页的账户筛选查看。」；空态「这个月该账户没有流水 / 收入、支出和转账都会出现在这里。」

## 自检

1. `python -I tools/check_swift.py --only Features/Review`、`Features/Report`、`Features/NetWorth`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`ReviewView`、`ReportView`、`NetWorthView`、`AccountFlowView` 为 0。
3. 逐条核对 `03 §3.5`；文案逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
