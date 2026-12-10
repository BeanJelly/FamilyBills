# 任务 B4 · 收支统计（月 / 年 / 自定义区间 + 走势 / 排行 / 归属 + 走势抽屉 + 归属明细抽屉 + 年模式洞察）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\views\StatisticsView.vue`（全文 760 行）、
`components\{CategoryTrendDrawer,BeneficiaryDetailDrawer}.vue`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文——**§5 的「图表配方」必须照抄**）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.4**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Router`、`LedgerFilterRequest`、`SheetCoordinator`）
5. `docs/01b-CONTRACT-CORE.md` §1.2、§3.6、§3.10、§4.2（`StatisticsService`、`OfflineCache`）
6. `docs/01a-CONTRACT-MODELS.md` §3、§4、§8（`Statistics`、`ConsumptionView`、`CategoryTrend`、`HeatmapResponse`、`FundFlowResponse`、`YearCompare`、`BudgetYearly`）
7. 上面列出的 Web 源
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

统计 Tab 首页 `StatisticsView()`：按月 / 按年 / 自定义区间，家庭 / 成员维度；趋势图、分类排行、谁付的钱、钱为谁花；
年模式下的年预算、两年对比、记账热力图、资金流向；两个下钻抽屉。ECharts 全部换成 Swift Charts 与 SwiftUI 自绘。

## 你负责的文件（`FamilyBills/Features/Statistics/`，只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `StatisticsView.swift` | `StatisticsView`（页面与各面板） |
| `StatisticsModel.swift` | `StatisticsModel`、`StatisticsMode`、`StatisticsScope`、`BeneficiarySegment`、`TrendViewMode` |
| `TrendChartView.swift` | `TrendChartView`（总量：Swift Charts 配方 (a)；结构：纯 SwiftUI 堆叠柱） |
| `HeatmapView.swift` | `HeatmapView`（全年记账热力图，纯 SwiftUI） |
| `FundFlowView.swift` | `FundFlowView`（资金流向桑基图，`Canvas` 自绘） |
| `CategoryTrendSheet.swift` | `CategoryTrendSheet`（分类走势抽屉：折线配方 (b) + 摘要 + 逐月明细） |
| `BeneficiaryDetailSheet.swift` | `BeneficiaryDetailSheet`（归属支出明细抽屉） |

## 页面结构（原生交互方案）

```text
NavigationStack 根
├ 导航栏 inline
│  principal：按月 → MonthPicker（allowFuture: false）；按年 → ‹ [年份 Menu] ›；自定义 → 「自定义区间」
│  trailing：Menu「…」：刷新统计 / 净资产 / 月度复盘 / 年度报告
└ ScrollView + LazyVStack(spacing: 14, 横向 16)
   ├ 维度卡（.cardSurface）：[按月 | 按年 | 自定义] 分段 + [家庭 | 我 | 对方昵称…] 分段；
   │   自定义模式：开始 / 结束两个 DateField（默认最近 30 天含今天）
   ├ SummaryCards（expenseLabel = 「{维度}支出」）+ 优惠券说明 + 摘要行（环比 / 同比 / 区间对比 / 笔数 / 日均）
   │   + BudgetBar（仅 月 + 家庭 + 当月，onAdjust → router.open(.budget)）+ 消费口径抵扣明细（DisclosureGroup）
   ├ 离线横幅 / 行内错误条
   ├ 趋势面板（月 / 年）：标题「{year} 年收支趋势」+ [总量 | 结构] 分段 + 图表 + 「查看完整月度数据」表格（DisclosureGroup）
   ├ （年模式）年预算进度面板；{year} 对比 {year-1} 面板（表格）；全年记账热力图；资金流向
   ├ 分类排行面板「钱花在哪里」
   └ 成员面板「谁付的钱」+「钱为谁花」占比条与图例
```

## StatisticsModel 状态与计算

* `mode: StatisticsMode`（`.month / .year / .custom`，默认 `.month`）、`period`（yyyy-MM）、`customStart` / `customEnd`、
  `scope: StatisticsScope`（`.family` / `.member(Int)`）、`trendView: TrendViewMode`（`.total / .structure`）、`showAllCategories`。
* 数据：`data: Statistics?`、`loadedKey`、`isLoading`、`error`、`offlineSince`、`trends: [CategoryTrend]`、`compare: YearCompare?`、
  `yearlyBudget: BudgetYearly?`、`heat: HeatmapResponse?`、`flow: FundFlowResponse?`、`lastYearExpense: Decimal?`、
  `previousRangeExpense: Decimal?`、`trendSelection: CategoryTrend?`、`beneficiarySelection: BeneficiarySegment?`、`selectedMonth: Double?`。
* 计算：`trendYear`、`queryKey`（月 `year+month`；年 `year`；自定义 `start+end`；都带 `memberId`）、`memberTabs`、`scopeLabel`、
  `activeRange`（start / end / label）、`rankedCategories`（按消费口径 `net`，缺失回退 `amount`，降序）、`visibleCategories`（TOP5 / 全部）、
  `categoryFigure(_:)`、`categoryPct(_:)`（分母 = `netExpense` 或 `totals.expense`）、`monthDelta`、`yearDelta`、`customDelta`
  （结构：`flat: Bool, pct: Int, up: Bool`；持平显示「持平」）、`dailyAvg`、`beneficiarySegments`（`BeneficiarySegment { key, label, amount: Decimal, pct: Double, tone: BeneficiaryTone }`）、
  `categoryBudgetPct(_:)`、`trendDelta(categoryID:)`（本月 vs 上月净支出差，1 月或无数据 → nil）、`compareVisible`、`compareTotalPct`、`yearPct`、`heatGrid`（周一起始的周列，全年）、`heatLevel(expense:max:)`。
* 方法：`load(_:)`、`loadYoY(_:)`、`loadCustomDelta(_:)`、`loadTrends(_:)`、`loadYearExtras(_:)`、`loadVisuals(_:)`、`shift(_:)`、
  `refresh(_:)`。每个请求用代数（generation）丢弃过期响应。

## 关键行为（对照 `03 §3.4`）

* `queryKey` 变化：`showAllCategories = false`、`beneficiarySelection = nil`、重载；`app.revision` 变化：重载。
* 月 / 年 / 自定义切换与前后翻页（按年翻 12 个月；下界 `1900-01`；不允许翻到未来月）。
* 自定义区间 `start > end` → `error = "开始日期不能晚于结束日期"`。
* 离线降级：统计与走势写 `OfflineCache`（键见 `01b §4.2`），失败且有缓存 → 用缓存 + `offlineSince`；缓存形状校验（`totals`、数组）。
* 趋势面板：无任何收支 → `AsyncStateView(kind: .empty, title: "这段日子还没有收支", message: "记录一笔后，这里会出现全年的收支趋势。", actionTitle: "记一笔", …)`；
  结构视图无走势数据 → 「这一年还没有分类走势数据」。
  * **总量**：`TrendChartView` 用配方 (a)；图下方一行选中月摘要「{m}月 支出 ¥x · 收入 ¥y · 结余 ±¥z」（选中月为空且为月模式时默认选中当前查看月）。
  * **结构**：TOP5 分类 + 「其他」按月堆叠（颜色 = 分类色，其他 = `Theme.textMuted`）；点某月显示该月各分类金额与合计。
* 年模式附加面板（`trendYear` / `scope` 变化时加载）：
  * 年预算：`budgets.yearly(year:)` 有 `total` 才显示；进度条 + 月度迷你柱（纯 SwiftUI）。
  * 两年对比：`statistics.yearCompare(year:memberID:)`；取金额 > 0 的前 10 个分类；表格列：分类 / 去年 / 今年 / 增减（去年为 0 显示「新增」）。
  * 热力图：`statistics.heatmap(year:memberID:)`；形状守卫（`days` 必须是数组，否则视为空）；5 档色阶（`Theme.primary` 与 `Theme.insetBackground` 混合）；
    横向滚动；图例「少 … 多」；点格子显示「{date}：¥{expense}」。
  * 资金流向：`statistics.fundFlow(year:memberID:)`；`Canvas` 画三列节点与 `Path` 贝塞尔色带（收入色 `Theme.income`、账户色 `Theme.primaryDark`、支出色 `Theme.primary`，
    色带 0.3 透明度）；节点标签 `.caption2` 单行；点色带显示「来源 → 目标：¥x」。`links` 为空不显示该面板。
* 分类排行面板：行 = 序号 + `CategoryIconView` + 名称（+ 环比小字「+¥x / −¥x」+ 预算 chip「已用 n%」，≥100% 用危险色）+ 金额 `¥` + 分类色进度条 + 占比。
  点行（有走势数据时）→ `trendSelection = trend` → `CategoryTrendSheet`。「查看全部 N 个分类 / 收起分类」。
* 成员面板：每位成员头像（按序号 tone）+ 昵称 + 收入 + 支出；「钱为谁花」：分段占比条（各段宽度 = pct）+ 图例（点分段 / 图例 → `beneficiarySelection` → `BeneficiaryDetailSheet`）。
* 空态：分类排行「这段日子还没有支出 / 记录一笔后，就能看见钱花在哪里。」；成员「当前范围没有成员收支记录。」。

## CategoryTrendSheet（`init(trend: CategoryTrend, year: Int)`）

头部「{name} · {year} 年走势」（分类色圆点）；三格 全年累计 / 有账月均 / 最高 N 月；折线图（配方 (b)，当前月点加大）；`DisclosureGroup`「逐月明细」：
12 行（月份 + 分类色条 + 金额或「—」）+ 说明「净支出按消费口径：退款、报销已抵扣，与分类预算同口径。」。关闭 → 本地 dismiss。

## BeneficiaryDetailSheet（`init(selection: BeneficiarySegment, start: String, end: String, periodLabel: String, memberID: Int?)`）

头部（色点 + 「{label} · {periodLabel}」）；大号金额 +「占支出 x% · N 笔」；排序切换（按金额 / 按日期 → `EntrySort.amountDesc / .dateDesc`）；
列表（图标、分类、备注或「日常支出」· 日期 · 时刻 · 付款人、`−¥金额`）；分页 20、上限 200、「加载更多（已显示 x / y）」；
底部按钮「在账单页查看与筛选」→ 关闭 + `app.router.requestLedgerFilter(LedgerFilterRequest(type: .expense, beneficiary: selection.key, memberID: memberID, start: start, end: end, sort: sort))`。
查询：`EntryService.list(EntryListQuery(start:end:type: .expense, beneficiary:, memberId:, sort:, page:, size: 20))`。

## 自检

1. `python -I tools/check_swift.py --only Features/Statistics`：`ERROR 0`、`WARN 0`（不得出现 `GeometryReader` 包整页、`Material` 等）。
2. `[MISS]`：`StatisticsView` 为 0。
3. 逐条核对 `03 §3.4`；文案逐字对照 `StatisticsView.vue` 与两个 Drawer。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
