# 全仓库滑动与渲染性能整改方案（FamilyBills iOS）

> 本文汇总全仓库 26 个功能模块 + `DesignSystem` + `Core/Utilities` + `App` 壳的代码级性能审计结果，并拆分为 **4 条文件完全互斥的并行整改线**，通过 Orca Orchestration 派发 `claude`（`--model glm-5.3-flash`）子代理并行编码与自检，最终合入主工作区并触发云端编译验证。

---

## 一、全应用性能瓶颈总览（按真实掉帧影响排序）

### P0 · 致命瓶颈（直接造成 60/120Hz 掉帧或主线程卡死）

| # | 模块 / 文件 | 根因 | 整改措施 | 归属线 |
| --- | --- | --- | --- | --- |
| 1 | `DesignSystem/Glass.swift` & `SummaryCards.swift` | `.cardSurface()` 与 `SummaryCards` 把 `.shadow(radius: 10~12)` 挂在容器外层，导致全 App 每张卡片在滑动/数字动画时触发 Core Animation 离屏渲染 | 将 `.shadow(...)` 挪至 `.background(...)` 内的纯色/渐变 `RoundedRectangle` 自身（走 `shadowPath`，零离屏渲染） | W1 |
| 2 | `DesignSystem/AmbientBackground.swift` | 3 个 300~380pt 径向渐变在最底层永久 `repeatForever` 跑 90s 动画，但被所有页面实底完全遮挡，每帧白白吃掉 GPU 合成带宽 | 移除无感知的永久漂移动画，改为静态柔和氛围层 | W1 |
| 3 | `Core/Utilities/Hashtags.swift` & `TaggedNoteText.swift` | 每条带备注的账目滚动渲染时现场编译 `NSRegularExpression`（`onTapTag != nil` 时编译 2 次），无 `#` 也编译；且空标签仍挂载横向 `ScrollView` | 无 `#`/`＃` 快速短路返回单节点 `Text`；完全移除 `NSRegularExpression`，改为纯 Swift `String.Index` 线性扫描；单次扫描派生去重标签，空标签不挂 `ScrollView` | W1 |
| 4 | `Core/Utilities/LedgerDate.swift` & `Theme.swift` | `dayLabel` 每次调用新建 3 个 `Calendar`；`Theme.categoryColor` 每次双重规范化 hex 并堆分配 `UIColor` | 缓存 `static let shanghaiCalendar` / `utcCalendar` / `timestampStyle`；`dayLabel` 用 UTF-8 解析 + Sakamoto 整数星期公式零 `Calendar` 分配；`Theme.categoryColor` 单遍 UTF-8 解析直接返回 `Color(.sRGB, ...)` | W1 |
| 5 | `Features/Ledger/{LedgerModel,LedgerView,LedgerRow}.swift` | `dayGroups` 计算属性每次刷新重算（最多 1000 条）；`.searchable` 直绑 `model.searchDraft` 每次按键全页重绘；`LedgerDaySection` 把一整天多条账目+每行 `.contextMenu` 塞进单个 `List` 行，跨天必掉帧 | `dayGroups` 改为存储缓存并预存 `dayLabel`；按日拆分为真正的 `List` `Section` + 单笔账目独立行（按首/中/尾位置保持卡片圆角外观）；`.searchable` 绑定本地 `@State` 草稿；单行传 `isSelected: Bool` 与 `ownerMemberID` | W2 |
| 6 | `Features/Chat/{ChatSheet,ChatStore,ChatAttachmentsView}.swift` | 输入框草稿/上传进度与 300 条消息列表在同一 `body` 中，每打一个字重绘全列表并分配数百个 `Calendar`；`ChatImageThumbnail` 在主线程同步 `UIImage(data:)` 且**零缓存** | 拆出 `ChatMessageListView` 与 `ChatComposerView`；在 `ChatStore` 预计算 `showsDayDivider`/`dayLabel`/`timeLabel`；`ChatImageThumbnail` 改为 `await ImageCompression.decodeInBackground(data)` + `NSCache` 缓存 | W2 |
| 7 | `Features/Editor/{EntryEditorSheet,EntryEditorModel,EditorComponents}.swift` | 每打一个字读 2 次 `UserDefaults` + 2 次 `JSONDecoder` + 2 次模板排序；`signature()` 拼 14 元素字符串数组触发整页含分类网格重绘 | 缓存 `templates` 与 `dateRange`；`signature()` 改用值类型 `Equatable` 快照并隔离 `isDirty` 观察 | W2 |
| 8 | `Features/Statistics/{StatisticsModel,StatisticsView,HeatmapView}.swift` | `heatGrid` 计算属性每次渲染执行 2 遍（单次分配 **~2,330 个 `Calendar`**！）；`panels` 用非懒加载 `VStack` 裹住 7 个重型面板吞掉外层 `LazyVStack`；`HeatmapView` 建 ~1,100 个视图 + 365 个手势 + 365 次被丢弃的 `Money.format` | 缓存 `heatGrid` / `heatMax`（预存 `level: Int`）；`panels` 改 `@ViewBuilder` 还原真懒加载；`HeatmapView` 改为单层 `Canvas` + `SpatialTapGesture` | W3 |
| 9 | `Features/NetWorth/AccountFlowView.swift` & `Features/Report/ReportCardRenderer.swift` | `AccountFlowView` 把最多 200 条流水裹进单个非懒加载 `VStack` + `.cardSurface()`；`ReportCardRenderer` 在主线程同步 `pngData()` + 磁盘写入 | `AccountFlowView` 拆平进外层 `LazyVStack` 并预存 `dayLabel`；`ReportCardRenderer` 将 PNG 编码与写盘移入 `nonisolated static func ...InBackground` | W3 |
| 10 | `Features/Weights/WeightSettingsView.swift` & `Features/Subscriptions/SubscriptionsView.swift` & `Features/Import/ImportView.swift` | `WeightSettingsView` 每次按键做 **8 次全量排序** + 非懒加载历史列表；`SubscriptionsView` 单次渲染调用 2 次 `calendarEvents()` 分配 **~8,000 个 `Calendar`**；`ImportView` 导入进度每加 1 条重算全量 O(N²) 过滤与 `Decimal` 解析 | `WeightsModel` 缓存摘要/图表/历史并抽离子视图隔离表单，历史行懒加载；`SubscriptionsModel` 缓存当月事件（只算目标月份）；`ImportModel` 缓存汇总/预览并抽离 `ImportProgressSection` | W4 |

---

### P1 / P2 · 广泛提速项（按工作线一并整改）

- **W1 (`perf-core-ds`)**：
  - `Theme.dynamicColor` 闭包外预创建浅/深 `UIColor`
  - `MoneyText` 合并 `HStack` + 4 个 `Text` 为单个 `Text`
  - `ProgressBar` 默认关闭 `.animation(.snappy)`（增加 `animated: Bool = false`，仅实时进度条按需开启）
  - `AuthenticatedImage` 缓存命中同步渲染（消除滚入闪 1 帧菊花）+ 避免渲染期字典排序 + 进行中下载去重
  - `Money` `pow10` 静态表、UTF-8 千分位预分配、ASCII 校验替正则；`RecurringMath` 复用 `LedgerDate.shanghaiCalendar`
  - `AppSheet.id` 去掉 `String(describing:)` 反射；`RootView` 避免双份 `ToastOverlay`；`AppModel` 避免启动双重 `didSignIn()`
- **W2 (`perf-ledger-chat`)**：
  - `LedgerModel.export` 与 `ChatAttachmentsView.download` 临时文件写盘移至后台函数
  - `ChatStore.acknowledge(cursor:)` 防抖延迟 `visibleReadCursor` 计算；上传进度节流（≥3% 增量）；`through` / `followingLatest` 补 `@ObservationIgnored`
  - `RecognitionController` 将 Base64 编码移入非隔离后台函数
- **W3 (`perf-stats-reports`)**：
  - `StatisticsModel` 缓存 `rankedCategories` / `structureSeries` / `compareVisible` / 消费金额字典；独立请求用 `Task { }.value` 并发加载
  - `StatisticsView.rankingRow` 合并重复查询；`StatSegmentControl` 阴影移入背景形状且仅选中态渲染
  - `FundFlowView` 一次 O(L) 预计算节点汇总并缓存布局与丝带 `Path`
  - `TrendChartView` / `CategoryTrendSheet` 消除循环内重复 `maxTotal` / `peakValue` / `Calendar`
  - `ReviewView` 预计算 `summaryMeta` 去掉每次渲染新建 2 个 `DateFormatter`
  - `ReportView` 缓存月柱与年对账单网格；`NetWorthView` 抽离历史明细折叠子视图并缓存 `trendPoints`
- **W4 (`perf-secondary-pages`)**：
  - `RecurringSettingsView` 预计算行快照；`RepaymentPlanSheet` 在 `init` 预计算并改用 `LazyVStack`、去掉 201 次嵌套 `.privacyRedacted()`
  - `BudgetSettingsView` 改 `ForEach($model.categoryBudgets)` 消除 O(B²) 绑定，字典索引分类消除 4× 线性扫描；`BudgetYearlyCard` 提前算 `maxMonthDouble`
  - `GoalSettingsView`、`TagsSettingsView`、`StatementSheet` 抽离内联输入子视图隔离按键状态并改用 `LazyVStack`
  - `ReceivablesView` / `ReceivableHistorySheet` / `TrashView` 去掉 4× 嵌套 `.privacyRedacted()`、预格式化时间戳、分页改用 `seenIDs` O(pageSize) 增量追加
  - `AccountsSettingsView`、`SettingsHomeView`、`DemoData`/`DemoViews`、`SystemSettingsView` 缓存派生汇总与并发加载

---

## 二、并行执行与验收策略

1. **4 个独立 Orca 子代理**（`--agent claude --model glm-5.3-flash --worktree new-child`）并行编码，各自严格只编辑自己归属的文件集合，**零文件重叠、零破坏性 API 变更**。
2. 每个子代理完成编码与新增/补充单元测试后，在各自 worktree 运行：
   - `python -I tools/check_swift.py --strict`
   - `python -I tools/check_usage.py`
   - `python -I tools/check_types.py`
   确保全部 **0 ERROR / 0 问题**，在各自 worktree 分支做一次本地 commit（不 push）并通过 `worker_done` 汇报。
3. 协调者汇总合并 4 条分支到当前工作区，做一次全仓库静态自检与 diff 复核，随后推送 `origin/main` 触发 GitHub Actions (`xcode-27`) 真机 IPA 编译与单元测试编译验收。
