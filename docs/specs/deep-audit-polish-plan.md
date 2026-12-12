# 全应用深度审计与性能 / UI / 交互整改方案

> **审计范围**：全仓库 157 个 Swift 文件（`App/`、`Core/`、`DesignSystem/`、`Features/` 全部 27 个子模块）及云端 Xcode 27 真实编译日志（含全部 `#DeprecatedDeclaration` / `#NoUsage` / Swift 6 并发告警）。
> **实施策略**：按目录拆分为 **4 条 100% 文件互斥的并行工作线**，交由 `claude`（`--model glm-5.3-flashx`）在各自隔离的 `--worktree new-child` 中编码与补充单测，全部通过机器自检后汇总合入主工作区。

---

## 一、P0 · 阻断性缺陷、数据竞态与崩溃风险

| # | 模块 / 文件 | 问题与根因 | 整改方案 | 归属线 |
| --- | --- | --- | --- | --- |
| 1 | `App/PrivacyShield.swift:36-43`<br>`App/RootView.swift:24-40,128-136` | 冷启动 `AppModel.init()` 置 `isLocked = true` 时 `foregroundScene()` 为 `nil`，`PrivacyShield.update` 提前退出；后续进入前台 `shieldMode` 仍为 `.lock` 不再触发 `onChange`，而 `RootView` 兜底覆盖层只有纯色背景无解锁界面，导致**永久卡死在空白锁屏** | `RootView` 在 `scenePhase` 变化时同步调用 `PrivacyShield.shared.update(shieldMode, app: app)`；兜底覆盖层改渲染 `AppLockView()` | Line A |
| 2 | `DesignSystem/Components/Pickers.swift:173-202`<br>`Core/Utilities/LedgerDate.swift:148-150` | `TimeField` 使用 `LedgerDate.clockTime`，其内部 `Date.FormatStyle` 受系统 12 小时制影响会输出 `"2:30 PM"` / `"下午2:30"`，导致 `toDate` 解析失败把时间归零为 `02:00` 并损坏 `occurredTime` | `LedgerDate.clockTime(_:)` 改为基于 `Calendar.current` 固定输出 24 小时制 `"HH:mm"`；`TimeField` 的 `DatePicker` 传入 `title` 保留无障碍标签 | Line A |
| 3 | `Features/Subscriptions/SubscriptionsView.swift:52-53,78-96` | `recurringDues` 强要求 `startDate` 与 `endDate` 非空，导致所有未设起止日期的长期订阅/固定支出从财务日历消失；`frequencyInterval` 也未优先使用 `rule.lastGeneratedOn` | `nil` `startDate`/`endDate` 视为无界（`"0000-01-01"` / `"9999-12-31"`）；对齐 `RecurringMath` 使用 `rule.lastGeneratedOn ?? rule.startDate ?? today` | Line D |
| 4 | `Features/Weights/WeightSettingsView.swift:141-193,271-315`<br>`Core/Services/HealthWeightService.swift:54-65,140-151` | ① `deleteRecord` 未置 `isSaving = true` 且 `record`/`deleteRecord` 未校验 `request == generation`，与 `importFromHealth` 存在并发写回覆盖竞态；② 删除/记录今日体重后 `healthSuggestion` 未刷新；③ `requestAuthorization` 拒权时不抛错，导致写入被拒后开关仍显示开启并在每次记体重时报错；④ `planImport` 未过滤未来日期样本 | 补全 `request == generation` 与 `isSaving`/`isHealthSyncing` 互斥锁；`applyResponse` 联动刷新 `healthSuggestion`；授权后校验 `canWriteBodyMass()` 给出明确提示；`planImport` 过滤 `recordedOn <= LedgerDate.today()`；`refreshHealthSuggestion` 排除 `isFromSelf` | Line A / D |
| 5 | `Features/Ledger/LedgerFilterSheet.swift:51-56`<br>`Features/Ledger/ReceivableEditorSheet.swift:204`<br>`App/RootView.swift:31-54` | 嵌套 `.sheet`（筛选、应收/报销编辑等）盖在 `AppSheetView` 之上，`ToastOverlay` 仅挂在根视图与根级 Sheet 上，导致纯靠 `app.toast` 报错的表单校验与接口错误**被遮在弹层后面完全不可见** | `LedgerFilterSheet` 与 `ReceivableEditorSheet` 均补全内联 `formError` 横幅（并在本地表单自行捕获/展示校验错误） | Line B |
| 6 | `Features/Editor/ImageSources.swift:70-81` | 相机拍照后若 `originalImage` 为空或 `jpegDataInBackground` 返回 `nil`，既不调用 `onImage` 也不调用 `onCancel`，导致全屏相机封面**永久卡死关不掉** | `else` 分支统一回调 `onCancel()`，并防止编码期间重复点击 | Line B |
| 7 | `Features/Chat/ChatStore.swift:440`<br>`Features/Chat/ChatSheet.swift:275-277,537` | `loadInitial` 在拉取分页前就 `viewRevision += 1`，导致面板已初始化时点「回未读」触发 `position(proxy)` 滚在旧数据上，新数据合并后不再滚动 | 把 `viewRevision += 1` 移至 `merge(page.items)` 与 `firstUnread` 更新完成之后 | Line B |
| 8 | `Features/Tags/TagsSettingsView.swift:17-27,44-71` | 加载失败重试时 `load()` 未把 `isLoading` 置回 `true`，先清空 `loadError` 导致瞬闪「还没有在用的标签」空态；`rename`/`remove` 成功修改账目备注后未调用 `app.dataChanged()` | `load()` 置 `isLoading = true` + `generation` 保护；`rename`/`remove` 成功后调用 `app.dataChanged()` | Line D |
| 9 | `Features/Import/ImportView.swift:186-198,265-275,361-367` | 拉取账户列表前就把 `step` 切到 `.preview`，界面闪现 `"0 条 / ¥0"`；`run()` 跳过 `type == nil` 行但未计入进度导致进度条卡住；`.fileImporter` 吞掉 `.failure` | 等 `accounts.options()` 与 `rebuildDerived` 完成后再切 `.preview`；跳过空类型行计入 `done`/失败；`.failure` 弹错误提示 | Line D |
| 10 | `Features/Accounts/AccountsSettingsView.swift:119-149,178-190` | 无缓存且网络失败时只弹 Toast 不写 `loadError`，页面误显示「还没有资金账户」空态且无重试按钮；`deleteOrRestore` 缺防连点保护 | 增设 `loadError` 并渲染 `AsyncStateView(kind: .error)` 重试态；`deleteOrRestore` 增加忙碌防重入标识 | Line D |
| 11 | `Features/Auth/JoinView.swift:30-46`<br>`Features/Statements/StatementSheet.swift:196-208` | `JoinView` 以 Sheet 弹出时忙碌态可被下拉或点关闭；`StatementSheet` 左上角 `xmark` 按钮未在 `model.busy` 时禁用 | 补全 `.interactiveDismissDisabled(...)` 与关闭按钮 `.disabled(...)` | Line D |
| 12 | `Features/Auth/LoginView.swift:387-398`<br>`Features/Auth/AuthFlowView.swift:42-51` | 切换服务器地址后未刷新 `app.features`（60s 缓存期内不显示新服务器开放的注册入口）；`AuthFlowView` 返回后未清 `pendingJoinToken` 导致再次点同一邀请链接无反应 | `updateServerURL` 使 `features` 失效并重新拉取；消费深链推入 `.join` 后立即清空 `pendingJoinToken` | Line A / D |
| 13 | `Features/Settings/SettingsHomeView.swift:49-85` | `SettingsHomeModel.load` 的非结构化 `Task` 无 `generation` 校验，revision 连续变化时旧响应会倒灌覆盖新计数；单接口失败时将旧计数与新计数混存进 `offlineCache` | 引入 `generation` 校验，且仅在两笔接口均成功时写 `offlineCache` | Line D |

---

## 二、P1 · 高优先级性能瓶颈、隐私泄露、交互与并发告警

### A. 基础设施与 Swift 6 / iOS 26 编译告警（Line A）
1. **冷启动通知深链丢弃（`AppModel.swift:115-120`）**：`bootstrap()` 在 `!isLocked` 分支漏调 `consumePendingNotificationIfReady()`。
2. **`PrivacyShield` 配色与未登录遮罩（`PrivacyShield.swift:45-50`、`RootView.swift:128-136`）**：顶层 `UIWindow` 未继承 `app.settings.colorScheme`，且未登录状态切后台也会触发 `.cover` 遮住 Passkey 系统弹窗。需同步应用 `colorScheme`/`overrideUserInterfaceStyle`，并限定 `app.session.phase == .signedIn`。
3. **`AuthenticatedImage` 跨账号内存泄露（`AuthenticatedImage.swift:20-54,101-102`、`AppModel.swift`）**：120MB `ImageCache` 未按账号/服务器隔离，登出/401/换服后未清空；聊天附件重复拼接 `?user=X&user=X`。需暴露 `clearCache()` 并在登出/401/换服/换家庭时清空，去掉重复 `user` 查询参数。
4. **登出竞态与无效刷新（`AppModel.swift:133-139,163-198,260-272`）**：`signOut()` 期间 `auth/logout` 若返回 401 会触发 `handleUnauthorized()` 弹「登录已过期」并暂存草稿；未登录状态下从后台回前台超过 30 秒会调 `session.refresh()` 把登录页顶成 `ConnectionGateView`；冷启动未完成前 401 会跳过 `sheets.dismissAll()`。
5. **`SheetCoordinator`（`SheetCoordinator.swift:191-221`）**：`present(_:)` 重复打开同一 Sheet 会入队二次弹出；`replace(with:)` 在 `current == nil` 时把目标卡死在 `queue`。
6. **`OfflineQueue` & `OfflineCache` & `ConnectivityMonitor` & `SessionStore` & `QuickEntryStore`**：
   - `OfflineQueue.replay()` line 119 未把已有 `failures.count` 计入上限判断，可截断旧失败记录。
   - `OfflineCache.swift:49,63,109`：消除 Xcode 27 `SendableClosureCaptures` 警告（`evictedURLs` 改 `let`）；`clearAll()` 去掉阻塞 `@MainActor` 的 `ioQueue.sync`，改用异步串行清理 + 代数隔离。
   - `APIClient.swift:27-55`：使用 `os.OSAllocatedUnfairLock` 消除 `UploadProgressDelegate.lastReportedAt` Swift 6 并发可变属性告警。
   - `ConnectivityMonitor` 仅在 `isOnline` 实际变化时赋值；`SessionStore.clear()`/`setSession()` 取消在途任务；`QuickEntryStore` 空 `scope` 短路保护。
7. **`Notifications.swift`（`App/Notifications.swift:465-670`、`RootView.swift:68-122`）**：角标刷新/清空不要依赖冷启动尚未就绪的 `isAuthorized` 缓存；预算预警去重键加入 `familyId` 并在登出清空；冷启动水合未读数不触发前台聊天横幅；去除重复 `syncDailyReminders` 并串行化 `syncNotifications`。
8. **DesignSystem 无障碍与 iOS 26 弃用警告**：
   - `AsyncStateView` / `ErrorBanner` 的 `.accessibilityElement(children: .combine)` 吞掉内部按钮导致 VoiceOver 无法点击重试。
   - `MonthPicker` 补充 `.accessibilityValue(labelText)`、扩展步进按钮至 44×44pt、修正 `allowFuture` 年份范围。
   - `BudgetBar` 里的 `ProgressBar` 在 `privacyOn` 时对 VoiceOver 隐藏；`ToastOverlay` 播报无障碍通知。
   - `TaggedNoteText` 用 `AttributedString` 替换已弃用的 `Text + Text` `+` 拼接。

### B. 账单 / 记账 / 聊天（Line B）
1. **Chat 性能与滚动关键修复**：
   - `ChatMessageRow` & `ChatAttachmentsView` 去掉每行 `@Environment(AppModel.self)`，改为从 `ChatMessageListView` 下传 `onCopy` 与 `userId` 标量。
   - `ChatSheet` 键盘弹出缩小 `containerSize.height` 时不能把 `followingLatest` 误翻成 `false`（记录视口高度变化，曾贴底则自动滚底）。
   - `timeRevealOffset` 抽离为独立的 `@Observable` 控制器或仅由时间叶子视图读取，防止左滑手势每帧重算整张列表的 `receiptAnchors` 与 `nextSeqMap`；修正向左回滑时 `guard leftward > 0` 卡住偏移的问题。
   - `ChatImageThumbnail` 在 `init` 同步命中 `ChatThumbnailCache`（消除滚动入屏 1 帧菊花闪烁）、`.full` 回退用 `CGImageSourceCreateThumbnailAtIndex` 降采样避免 48MB 原图撑爆缓存、加上 `.clipped()` 与 `.contentShape(RoundedRectangle(...))`。
   - `ChatPreviewSheet` 的 `imageArea` 补充 `.clipped()` 防止放大后渗透到底栏下方、双指缩放与单指拖动互斥、`downloadForShare` 重试前清空 `chatDownloadError`。
   - `ChatStore.runSyncLoop` 不再在每次 30s 轮询成功时无条件抹掉本地校验/上传错误（分离同步错误与本地提示）。
2. **Editor 隐私、Sheet 与键盘修复**：
   - `EntryEditorSheet` 导航栏 `"已保存 ¥..."` 闪条加 `.privacyRedacted()`；`duplicatePrompt` 系统弹窗在 `privacyOn` 时隐藏金额。
   - 合并 `EntryEditorSheet` 上 3 个并列 `.sheet(isPresented:)` 为单一 `.sheet(item:)`；保存后需跳应收/报销编辑器时不触发 `focusTick += 1`；`savedFlash` 延时清空加代数令牌保护。
   - 离线入队补全 `savedOnce`/`successTick`/`focusTick` 反馈；`AmountInputView` 仅在无待识别截图的新建模式下自动聚焦键盘。
3. **Ledger 拥挤、双请求与隐私修复**：
   - `LedgerView` 375pt 导航栏拥挤优化（`filterButton` 挪到 `.topBarLeading` 释放 `.principal` 中间胶囊宽度）；将 `searchDraft` 与 `listContent` 隔离，消除搜索打字逐字重绘全列表及 `Array(group.items.enumerated())` 每帧分配。
   - `LedgerFilterSheet` 改为本地 `@State` 缓冲草稿（取消不污染 `LedgerModel`），`"清除条件"` 移至 `.topBarTrailing`，补全 `.decimalPad` 键盘「完成」栏（含 `ReceivableEditorSheet` / `RecoveryEditorSheet`）。
   - 修复 `onAppear` 与 `queryKey` 引起的双请求、从 `#tag` 跳转未重置冲突筛选、分页加载失败无重试按钮。
   - `TransferManagerSheet` 删除确认弹窗与 `EntryHistoryView` 历史变更值补全隐私打码；`AttachmentPreviewSheet` 增加放大拖拽平移与顶部间距；`LedgerModel.closeExportedFile` 清理临时导出文件；`EntryDetailSheet` 操作按钮补充 `.contentShape(Rectangle())`；`RecognizedItemsSheet` 对齐关闭按钮到 `.topBarLeading` 并处理空金额。

### C. 统计 / 年报 / 复盘 / 净资产（Line C）
1. **`StatisticsModel` 年模式与缓存修复**：
   - `.year` 模式下按 `1900...LedgerDate.currentYear()` 判断 `canShift`，并在 `shift` / `setYear` 时将 `period` 钳制 `<= LedgerDate.currentMonth()`，解决切年被锁死或切回月模式出现未来月的问题。
   - 仅在请求成功时写入 `trendsLoadedKey` / `extrasLoadedKey` / `visualsLoadedKey`；切出 `.year` 模式时清零年缓存键；`onAppear` 补调 `loadCustomDelta(app)`；清理 `StatisticsModel` / `ReportView` 4 处未使用变量编译器告警。
2. **VoiceOver 与 AI 摘要隐私泄露**：
   - `ReviewView` 的 AI 复盘正文 `Text(summary)` 加 `.privacyRedacted()`。
   - `HeatmapView`、`ReportView`、`StructureChartView` 的 `.accessibilityLabel` 在 `app.settings.privacyOn` 开启时隐藏金额。
   - 精细化 `StatisticsView`、`ReportView`、`BeneficiaryDetailSheet`、`AccountFlowView` 上过度包裹整行的 `.privacyRedacted()`，改为仅遮金额/占比数字，保留分类名与按钮可读可点。
3. **状态竞态与错误态**：
   - `ReviewModel.load` 用 `if request == generation` 保护 `isLoading = false`；`loadHealthIfNeeded` 开头清空 `healthError`；补 `hasAttemptedLoad`、健康检查重试按钮及 `app.revision` 监听。
   - `AccountFlowModel` 增加 `loadedMonth` 与下拉刷新时重载 `account` 余额，补充未加载前的骨架占位。
   - `ReportModel` 补 `hasAttemptedLoad`、`.refreshable` 同步刷新 `prepareStatements(app)`、使用唯一复合 `ForEach` ID、空成员列表防空卡、`ReportCardView` 兼容 >2 位成员、`ReportCardRenderer` 显式传入浅色配色环境。
4. **负净支出展示与 `FundFlowView` 排版**：
   - `CategoryTrendSheet` 与 `NetWorthHistoryTable` 支持负净支出（退款大于支出）的 `−¥` 格式化与 Y 轴下界自适配，补齐 `NetWorthView` 空走势占位。
   - `FundFlowView` 修复 375pt 下中间列标签左翻碰撞、节点最小高度溢出画布与细丝带难点击问题，并将 `.accessibilityElement(children: .ignore)` 从外层挪到 `Canvas` 自身使选中读数可访问。

### D. 次级与设置页面 + 全量 iOS 26 告警清零（Line D）
1. **清除全部 iOS 26 `Text + Text` 弃用 `+` 告警**（`SystemSettingsView`、`BudgetSettingsView`、`BudgetYearlyCard`、`HelpView`、`ReceivablesView`、`RecurringSettingsView`、`TagsSettingsView`）与 `AuthFlowView.swift:44` 未使用 `try?` 告警。
2. **隐私与安全补全**：`WeightSettingsView` 趋势区间文本 `Text(rangeText)` 补 `.privacyRedacted()`；`GoalSettingsView` / `TrashView` 删除确认弹窗按 `privacyOn` 脱敏；`ReconcileSheet` 仅遮金额不遮说明；`SecuritySettingsView` 64MB 备份写临时文件移至后台、弹层关闭删除临时文件、回前台刷新生物识别可用状态。
3. **表单校验与阻塞修复**：`DemoViews` 两个 Tab 根视图补 `.contentMargins(.bottom, 96, for: .scrollContent)`；`ReceivableDetailSheet` / `StatementSheet` 并发拉取 `features` 与详情；`GoalFormSheet` 允许点保存触发内联校验并放开逾期目标日期下限；`RecurringFormSheet` 校验 `categoryID != 0`；`RegisterView` / `JoinView` 补本地字段校验与特征加载占位；`FamilySettingsView` 特征加载失败允许重试；`CategorySettingsView` 显式暴露刷新错误；`BudgetYearlyCard` 处理 `"0"` 口径；`TrashView` / `RecurringSettingsView` / `TokenManagerView` 修复非空列表刷新失败吞错与忙碌锁；`NotificationSettingsView` 拒权回滚防重复排期。

---

## 三、P2 · 44pt 触控热区、375pt 窄屏、性能微调与触感反馈

- **44×44pt 热区补齐**：覆盖 `StatisticsView`（`BeneficiaryTrackView`、`yearNavigator`）、`TrendChartView` / `CategoryTrendSheet` / `HeatmapView` 重置胶囊、`BeneficiaryDetailSheet` 排序按钮、`ChatAttachmentsView` 草稿移除按钮与下载按钮、`ChatMessageRow` 重试按钮、`ChatPreviewSheet` 工具栏、`EditorComponents` 快捷标签、`LedgerView` 筛清与排序按钮、`LedgerExtras`、`AttachmentGrid`、`EntryHistoryView`、`ReceivableEditorSheet`、`WeightSettingsView` 成员胶囊/重置/健康建议胶囊、`BudgetSettingsView`、`SystemSettingsView`、`DemoExitPill`、`AppLockView`、`GoalSettingsView`、`RecurringSettingsView`、`RecurringFormSheet`、`MonthPicker`。
- **375pt 与大字号自适应**：`StatisticsView`（`metaCard`、`compareTable`、`StatSegmentControl`）、`CategoryTrendSheet.summaryCard`、`ReportView.deltasRow` & `statementsPanel`、`ReviewView` 操作按钮、`NetWorthHistoryTable`、`BeneficiaryDetailSheet`、`BudgetSettingsView.addRow`、`StatementSheet`、`RecurringSettingsView`、`AccountsSettingsView`、`ReceivablesView`、`OnboardingCard`。
- **渲染缓存与微调**：`HeatmapView` 统计摘要/半年度切分入 `StatisticsModel` 缓存；`StructureChartView` 缓存分月计算；`WeightRecordCard.todayDate` 避免每次按键解析；`ReceivablesView` 行格式化预计算；补充缺失的 `errorTick` / `.sensoryFeedback`。

---

## 四、并行派发计划（4 条互斥线，模型 `claude / glm-5.3-flashx`）

| 工作线 | 负责目录 / 文件（100% 互斥） | 核心范围 |
| --- | --- | --- |
| **Line A · `audit-app-core-ds`** | `FamilyBills/App/**`、`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBillsTests/{LedgerDateTests,OfflineQueueTests,NotificationTests,WeightHealthSyncTests}.swift` | 冷启动锁屏与通知、12h 制 `TimeField`、跨账号图片缓存、登出/离线队列/缓存竞态、Swift 6/iOS 26 告警、`HealthWeightService` 未来日期过滤、DesignSystem 无障碍与 `TaggedNoteText` |
| **Line B · `audit-ledger-editor-chat`** | `FamilyBills/Features/{Ledger,Editor,Chat}/**`、`FamilyBillsTests/ChatWindowTests.swift` | 嵌套弹窗错误提示、相机失败防卡死、`ChatStore` 刷新/防抹错、聊天键盘贴底/侧滑隔离/缩略图首帧与降采样、`Editor` 隐私与 Sheet 合并、`Ledger` 工具栏/搜索/筛选草稿/双加载与 44pt |
| **Line C · `audit-stats-report-networth`** | `FamilyBills/Features/{Statistics,Report,Review,NetWorth}/**` | 年份边界与失败缓存、`Review` 隐私与竞态、`AccountFlow`/`Report` 刷新与唯一 ID、负净支出展示、`FundFlowView` 375pt 排版、热力图/结构图缓存与 44pt |
| **Line D · `audit-secondary-settings`** | `FamilyBills/Features/{Accounts,Admin,Auth,Budget,Categories,Demo,Family,Goals,Help,Import,Notifications,Receivables,Recurring,Security,Settings,Subscriptions,Tags,Trash,Weights}/**` | `Subscriptions` 无起止日期、`Weights` 并发锁/HealthKit 权限提示、`Tags`/`Import`/`Accounts`/`Join`/`Statement`/`Settings`/`Demo`/`Security` 阻塞缺陷、全量 `Text + Text` 弃用告警、44pt/375pt/触感 |

### 统一验收标准
1. 严格遵守 `docs/04-WORKER-RULES.md`（不运行 `git`、不生成 `.xcodeproj`、不引入第三方依赖、遵守 Swift 6 与 iOS 27 SDK 红线）。
2. 每个子代理在各自 worktree 运行并确保全部 0 ERROR / 0 问题：
   - `python -I tools/check_swift.py --strict`
   - `python -I tools/check_usage.py`
   - `python -I tools/check_types.py`
   - `python -I tools/selftest_checkers.py`
