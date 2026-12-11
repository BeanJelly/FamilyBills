# 全应用 UI 布局、交互与视觉细节整改方案（`/oil-ui`）

> **方法论**：遵循 `oil-ui`（存量项目 UI 润色路径）+ `docs/02-DESIGN-SYSTEM.md`（iOS 26 Liquid Glass）+ `docs/04-WORKER-RULES.md`。
> **能力边界说明**：当前为 Windows 开发环境，无本地 Xcode/iOS 模拟器截屏能力；本方案基于全仓库 26 个功能模块 + 共享组件的源码级布局与视觉层级审计，**未验证实际视觉与模拟器交互**，交付后将通过 GitHub Actions（`xcode-27`）编译打包并在真机验收。

---

## 一、`/oil-ui` 六行定调（全应用统一北极星）

1. **用户与任务**：夫妻/家庭成员在 iPhone 竖屏（375–430pt，支持深浅色与 Dynamic Type）上高频完成「快速记一笔、翻账对账、看统计/年报、记体重、管预算/周期/目标/待收回、家庭聊天」。
2. **主角与主动作**：每页首屏只留一个视觉主角（如汇总卡大金额、记账金额输入、当月收支趋势）与一个主动作（主色 `.glassProminent` / 导航栏主 CTA）；其余辅助按钮、状态标签与提示统一退后一层。
3. **基线与偏离**：严格沿用 iOS 26 原生 Liquid Glass 控制层 + 实底内容层（`Theme.panel`）基线；偏离仅限「小家账本」双人共管属性（翡翠主色、青蓝收入、金/玫成员色、一键隐私打码、中文金额等宽与零截断排布）。
4. **方向**：**沉稳温润的翡翠记账本——留白分段、零冗余框线、零键盘死角、数字清晰可扫视。**
5. **字体、色彩、主视觉**：全程使用语义字体 + `.monospacedDigit()` 金额/日期/百分比（彻底清零写死字号）；`Theme.textFaint` 仅留装饰线与圆点，所有可读文字升至 `Theme.textMuted` 及以上；所有卡片统一 `Theme.cardRadius (16)`，消除「白卡套描边小卡」与末行孤立分隔线。
6. **动效与状态**：核心写操作/切换/删除统一 `.sensoryFeedback` 触觉反馈；带输入框的滚动页全部接入 `.scrollDismissesKeyboard(.interactively)`；底部 `safeAreaInset` 按钮栏全部配 `Theme.pageBackground` 实底 + 顶部细线；空/加载/错误态全面统一为 `SkeletonListView`、`AsyncStateView` 与 `ErrorBanner`。

---

## 二、全量排查清单（按严重度分级）

### P0 · 阻断性缺陷、布局崩溃、隐私泄露与无效图标

| # | 文件与位置 | 可见/交互问题 | 具体整改方案 | 归属线 |
| --- | --- | --- | --- | --- |
| 1 | `Features/Budget/BudgetYearlyCard.swift:89-123` | `.task { await model.load(app) }` 写在 `if let data = model.data` 内部，初始为 `nil` 导致**年预算卡永远不加载、永久不可见** | 外层包 `Group`，把 `.task` 与 `.sensoryFeedback` 移到 `Group` 上 | UI-4 |
| 2 | `Features/Auth/RegisterView.swift` & `JoinView.swift` | 密码与确认密码使用普通 `TextField` **明文输入**且缺 `.textContentType(.newPassword)` | 改为 `SecureField` + 44×44pt 显隐切换按钮（对齐 `LoginView`）+ `.textContentType(.newPassword)` | UI-4 |
| 3 | `StatisticsView.swift:164,169`、`EntryEditorSheet.swift:308`、`ChatMessageRow.swift:120`、`EditorComponents.swift:21` | 4 个**非法 SF Symbol 名称渲染为空白图标**（`landmark`、`file.text.magnifyingglass`、`hand.coins`、`checkmark.double`）；转账图标不统一 | 替换为合法符号：`building.columns`、`doc.text.magnifyingglass`、`banknote`、`checkmark.circle`、`arrow.left.arrow.right` | UI-2 / UI-3 |
| 4 | `Features/Report/ReportView.swift:329-334,356` | 年度报告「收入同比」方向反了：**收入增长显示危险红，收入下降显示正向青蓝** | 改用 `.positive` / `.negative` / `.neutral` 语义枚举，收入增长映向 `Theme.income`、下降映向 `Theme.danger` | UI-3 |
| 5 | `Features/Ledger/EntryDetailSheet.swift:418-488` | `noteCell` 在 `LazyVGrid` 中写 `.gridCellColumns` 被 SwiftUI 静默忽略，**备注与 `#标签` 被压扁在左半栏 50% 宽度** | 将 `noteCell` 移出 `LazyVGrid` 放到外层 `VStack` 下方（加一条 `Theme.borderLight` 分隔线） | UI-2 |
| 6 | `Features/Statistics/CategoryTrendSheet.swift:23-35,153-177` | 弹层无 `ScrollView`（展开 12 个月明细直接裁切出屏），且进度条写死 `120pt` 宽度 | 包一层 `NavigationStack { ScrollView { ... } }` + `Theme.pageBackground`，进度条换用 `ProgressBar` | UI-3 |
| 7 | `Features/Categories/CategoryFormSheet.swift` & `Features/Goals/GoalFormSheet.swift` | 弹层无 `ScrollView` / `NavigationStack`，弹出键盘或大字号下保存按钮被顶出屏幕点不到 | 改用 `NavigationStack` + `ScrollView` + `.scrollDismissesKeyboard(.interactively)` + 实底 `safeAreaInset(edge: .bottom)` 操作栏 | UI-4 |
| 8 | `Features/Import/ImportView.swift:379-424` | 桌面端 5 列固定宽度表格在 375pt iPhone 上仅剩 **9–29pt** 给分类列，全行严重挤压截断 | 重构为 2 行移动端卡片布局（第 1 行：分类映射 + 右对齐等宽金额；第 2 行：日期 · 收支 · 账户映射） | UI-4 |
| 9 | `Features/Recurring/RecurringFormSheet.swift:253-336` | `Form` 行内 `HStack` + `Text` + 未隐藏标签的 `Picker` 产生**重复标签**（`频率 频率 每月 ⌄`） | 给 `HStack` 内所有 `Picker` 加 `.labelsHidden()` 或改用裸 `Picker("频率", ...)` | UI-4 |
| 10 | 18+ 含 `.decimalPad`/输入页（`EntryEditorSheet`、`ChatSheet`、`LedgerView`、`LedgerFilterSheet`、`BudgetSettingsView`、`WeightSettingsView`、`SystemSettingsView`、`GoalSettingsView`、`AccountFormSheet`、`ReconcileSheet`、`RecurringFormSheet`、`ReceivableEditorSheet`、`RecoveryEditorSheet`、`SecuritySettingsView`、`SettingsHomeView`、`TagsSettingsView`、`StatementSheet`、`Auth/*`） | 数字键盘无「完成」键，且滚动容器未设 `.scrollDismissesKeyboard(.interactively)`，用户无法下滑收起键盘操作下方按钮 | 全部补充 `.scrollDismissesKeyboard(.interactively)`；`EntryEditorSheet` 另增键盘顶部「完成」工具栏 | UI-2 / UI-4 |
| 11 | **16 处隐私模式漏打码** + **5 处过度打码（误遮标题/按钮/进度条）** | 漏打码：`StatisticsView` 热力图标题总额、`ReportView` 结余变动、`ReviewView` 目标/健康提示、`LedgerExtras` 待同步金额、`TransferManagerSheet` 汇总、`ChatMessageRow` 系统卡片、`SettingsHomeView` 预算值、`AccountsSettingsView` 期初、`AccountFormSheet` 对账调整、`BudgetSettingsView` 已分配、`WeightSettingsView` 历史数值、`SubscriptionsView` 日历金额、`ReceivableDetailSheet` 原消费、`StatementSheet` 重开/待收回说明、`ImportView` 净额、`DemoViews` 成员收支。<br>过度打码：`CreditBillCard:85`、`SubscriptionsView:290`、`ReceivablesView:436`、`RecurringSettingsView:458`、`RepaymentPlanSheet:76,102` | 补齐全部 16 处 `.privacyRedacted()`（+ `.monospacedDigit()`）；移除 5 处容器级过度打码，仅保留在金额 `Text` 上 | UI-2 / UI-3 / UI-4 |
| 12 | `Features/Ledger/SettlementSection.swift:144-218` | `receivableBlock` 底色与内部次级按钮同为 `Theme.subtleBackground` 且无描边，**按钮完全融入背景看不见** | 次级按钮在嵌底场景改用 `Theme.panel` + `0.75pt Theme.border` 描边；详情页 `SettlementSection` 与 `EntryHistoryView` 统一包 `.cardSurface()` | UI-2 |

---

### P1 · 视觉层级、留白与框线克制、底部避让、窄屏安全

| # | 范围 | 问题 | 具体整改方案 | 归属线 |
| --- | --- | --- | --- | --- |
| 13 | 6 个 Sheet 底部操作栏（`LedgerFilterSheet`、`BatchCategorySheet`、`FamilySettingsView.renameSheet`、`AccountFormSheet`、`ReconcileSheet`、`RecurringFormSheet`）+ `ChatSheet.composer` | 缺少 `Theme.pageBackground` 实底与顶部细线，滚动内容直接穿透按钮；3 个主按钮缺 `.tint(Theme.primary)` 变成系统蓝；`ChatSheet` 底栏未 `.ignoresSafeArea(edges: .bottom)` 出现接缝 | 统一补全 `Theme.pageBackground.ignoresSafeArea(edges: .bottom)` + 顶部 `1pt Theme.borderLight` + `minHeight: 44` + `.tint(Theme.primary)` / `.foregroundStyle(Theme.onPrimary)` | UI-2 / UI-4 |
| 14 | 9 个二级推入页（`Budget`、`Categories`、`Tags`、`Goals`、`Weights`、`Subscriptions`、`Receivables`、`Help`、`Trash`）+ 4 个统计/报表页（`Report`、`Review`、`NetWorth`、`AccountFlow`） | 缺少 `.contentMargins(.bottom, 96, for: .scrollContent)` 或底部内边距，最后一张卡/保存按钮被底部 TabBar 或 Home 指示条压住 | 推入 TabView 内的页面统一补 `.contentMargins(.bottom, 96, for: .scrollContent)`（`Report`/`Review`/`NetWorth`/`AccountFlow` 同步补 `.refreshable`） | UI-3 / UI-4 |
| 15 | `EntryEditorSheet` & `EditorComponents`（记账视觉层级） | `CategoryGridView` 白卡套 15 个描边小卡；核心金额区反而陷在 `insetBackground` 中；选填优惠券独占一张白卡；`DetailsDisclosure` 芯片挤扁标题 | 未选分类改纯 `Theme.subtleBackground` 无描边；金额输入区升格为 `.cardSurface()`；优惠券并入备注卡顶部分隔区；`DetailsDisclosure` 摘要芯片放第二行横向滚动 | UI-2 |
| 16 | `ChatSheet` 输入栏 | 单行 `TextField` 在 375pt 屏上被挤到 ~150pt，长消息极难编辑 | 改为 `TextField(..., axis: .vertical).lineLimit(1...4)` + `HStack(alignment: .bottom)` + 紧凑圆形发送钮，多腾出 ~45pt 输入宽度 | UI-2 |
| 17 | `TaggedNoteText`、`SummaryCards`、`MonthPicker`、`Pickers`、`AsyncStateView`、`ToastOverlay`、`PrimaryActions`（共享组件从源头修） | `TaggedNoteText` 无标签时渲染 ~14pt 空 `ScrollView`；`BudgetBar`/`metaCard`/`filterSummaryRow`/`StatementStrip`/`totalCardView` 圆角混用 `10`/`11` 与 `16`；`MonthPicker` 允许 Menu 选未来月且箭头 `<44pt`；`ToastOverlay` 缺左右 16pt 边距；`Pickers` 行高 `38` → `44` | 统一全宽卡片圆角为 `Theme.cardRadius`；`MonthPicker` 限制未来月、补小下箭头、扩热区并加 `.sensoryFeedback(.selection)`；`ToastOverlay` 补 `.padding(.horizontal, 16)`；`ErrorBanner` 与 `BudgetBar` 按钮扩至 44pt | UI-1 |
| 18 | 窄屏换行与截断（`EntryEditorSheet` 识别按钮组、`StatisticsView.metaCard` & `beneficiarySection`、`BeneficiaryDetailSheet`、`NetWorthView` 4 列表、`TransferManagerSheet` 空账户提示、`DemoViews` 分类行与 12 月柱、`RecurringSettingsView` 进度行、`SubscriptionsView` 日历点阵、`CreditBillCard` 无障碍列数、`WeightSettingsView` 档案三列、`StatementSheet` 固定宽度、`ReceivablesView` 拼接换行） | 单行塞入过多元素导致 375pt 或大字号截断、碰撞或折行错位 | 严格落实「一行放不下就分层」与 `dynamicTypeSize.isAccessibilitySize` 单列退让；`TrendChartView` 修复选中月 `Int()` 截断偏前 1 月的 off-by-one Bug（改为 `.rounded()`） | UI-2 / UI-3 / UI-4 |
| 19 | `Theme.textFaint` 滥用与暗黑主按钮/菊花低对比 | 15+ 处把可读信息（时间、日期、排名、成员、提示）用 `Theme.textFaint`；`TrashView` 硬编码白色菊花在暗黑荧光绿主钮上隐身；多处主钮 `ProgressView` 缺 `.tint(Theme.onPrimary)`；`DemoViews`/`BudgetYearlyCard`/`RecurringSettingsView` 存在写死字号 `.system(size: 9/32)` | 可读文字统一升至 `Theme.textMuted` / `Theme.textSecondary`；暗黑按钮菊花统一 `.tint(Theme.onPrimary)`；清零写死字号改语义字体 / `@ScaledMetric` | UI-1 / UI-2 / UI-3 / UI-4 |

---

### P2 / P3 · 交互细节、触控 44pt、触觉反馈与全应用一致性

- **44×44pt 触控热区补齐**：`TemplateManagerSheet`（把 `.frame` 移进 `Button label:` 内）、`ChatPreviewSheet` / `AttachmentGrid` 全屏图关闭钮加 `.glassEffect(.regular, in: .circle)` 防在暗图上隐身、`LoginView`/`RegisterView`/`BudgetSettingsView`/`Goals`/`Tags`/`Weights`/`Subscriptions`/`RecurringForm`/`TrashView`/`ImportView`/`Admin` 等所有裸文字小按钮补足最小 44pt 热区。
- **触觉反馈补齐（`.sensoryFeedback`）**：为 `BudgetBar`、`MonthPicker`、`EntryDetailSheet`、`ReceivableEditorSheet`、`RecoveryEditorSheet`、`TransferManagerSheet`、`ChatSheet`、`HeatmapView`/`TrendChartView`、`Auth/*`、`Weights`、`Goals`、`Trash`、`Import`、`Statements`、`Settings`/`Security` 开关补全对应触觉反馈。
- **孤立底线 & 卡片一致性**：去掉 `StatisticsView`（月表/对比/成员）、`BeneficiaryDetailSheet`、`WeightSettingsView` 末行/首行孤立分隔线；`Categories` 区分系统分类（无描边）与自定义分类（可编辑态 + 44pt 高）；`BudgetSettingsView` 行内金额输入补 `Theme.insetBackground`；`StatementSheet` 改 `PanelCard` 分组；`NetWorthView` 负净资产统一为前置 `−¥` + `Theme.danger`；`EntryDetailSheet` 去掉重复的「编辑」按钮；`SystemSettingsView` 拆分 `settingsError` / `inviteError`；`TrashDetailSheet` 与 `StatementSheet` 补全 `interactiveDismissDisabled` 与忙碌禁用态；`ImportView` 补解析中 loading 态。
- **空 / 加载 / 错误态统一**：将 `Accounts`、`Recurring`、`Budget`、`Tags`、`Goals`、`Weights`、`Admin`、`TokenManager`、`ReceivableDetail`、`ReceivableHistory`、`Statements`、`AccountFlow`、`TemplateManager` 零散的裸 `ProgressView()` / 裸 `Text` 统一收敛到 `SkeletonListView`、`AsyncStateView` 与 `ErrorBanner`。

---

## 三、阶段 2 并行派发方案（4 条零文件重叠线，`claude/glm-5.3-flash`，控并发 ≤ 2）

| 工作线 | 负责目录 / 文件（100% 互斥） | 核心交付 |
| --- | --- | --- |
| **UI-1 · `ui-shared-components`** | `DesignSystem/Components/{SummaryCards,MonthPicker,Pickers,AsyncStateView,ToastOverlay,PrimaryActions,TaggedNoteText}.swift` | 统一圆角/44pt热区/触觉/`MonthPicker` 未来月拦截/`Toast` 边距/`TaggedNoteText` 空留白 |
| **UI-2 · `ui-ledger-editor-chat`** | `Features/Ledger/*`、`Features/Editor/*`、`Features/Chat/*` | 记账键盘收起+视觉层级、详情页 `noteCell` 跨栏+按钮对比度+去重编辑、聊天多行输入+合法图标+底栏实底、底部操作栏实底 |
| **UI-3 · `ui-stats-report-networth`** | `Features/Statistics/*`、`Features/Report/*`、`Features/Review/*`、`Features/NetWorth/*` | 2 个非法图标、年报收入颜色修正、`CategoryTrendSheet` 滚动+进度条、`TrendChartView` 点击取整、隐私打码、孤立分隔线、负净资产格式、底部留白与下拉刷新 |
| **UI-4 · `ui-secondary-settings`** | `Features/{Auth,Demo,Settings,Family,Security,Help,Admin,Accounts,Budget,Categories,Tags,Goals,Weights,Subscriptions,Recurring,Receivables,Statements,Trash,Import}/*` | `BudgetYearlyCard` 死 `.task` 修复、密码 `SecureField`、表单弹窗可滚动、`ImportView` 移动端 2 行预览、`RecurringFormSheet` 去重 Picker、全量隐私打码修复、底部实底栏/TabBar 避让/键盘收起/44pt/触觉与三态统一 |
