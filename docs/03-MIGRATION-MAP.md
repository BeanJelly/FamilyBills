# 03 · 迁移映射与业务规则（Web → iOS）

## 1. 页面 / 组件映射

| Web（`frontend/src`） | iOS（`FamilyBills/…`） | 任务 |
| --- | --- | --- |
| `main.ts` + `App.vue` + `AppLayout.vue` | `App/FamilyBillsApp.swift`、`App/RootView.swift`、`App/MainTabView.swift`、`App/FloatingControls.swift` | A6 |
| `router.ts`、`stores/ui.ts` | `App/Router.swift`、`App/SheetCoordinator.swift`、`App/AppModel.swift`（`revision` / `recentEntry` / `resumeTick` / `demo`） | A6 |
| `stores/session.ts` | `Core/Stores/SessionStore.swift` | A5 |
| `stores/chat.ts` | `Features/Chat/ChatStore.swift` | B9 |
| `lib/api.ts` + 各 `lib/*Api.ts` | `Core/Networking/*`、`Core/Services/*` | A2 / A3 |
| `types.ts` + lib 内联类型 | `Core/Models/*` | A1 |
| `lib/format.ts`、`arithmetic.ts`、`recurring.ts`、`hashtags.ts`、`quickTags.ts`、`beneficiary.ts`、`quickEntry.ts`、`importParse.ts`、`imageCompress.ts`、`offlineCache.ts`、`offlineQueue.ts`、`usage.ts` | `Core/Utilities/*`、`Core/Stores/*` | A2 / A5 / A3 |
| `style.css` 令牌、`AppIcon.vue`、`AnimatedMoney.vue`、`SummaryCards.vue`、`BudgetBar.vue`、`AsyncState.vue`、`PageSkeleton.vue` | `DesignSystem/*` | A4 |
| `LoginView.vue`、`RegisterView.vue`、`JoinView.vue` | `Features/Auth/*` | A7 |
| `SettingsView.vue`（我的） | `Features/Settings/SettingsHomeView.swift` | A7 |
| `HelpView.vue`、`DemoLedger.vue`、`DemoStats.vue`、`lib/demoData.ts` | `Features/Help/HelpView.swift`、`Features/Demo/*` | A7 |
| `LedgerView.vue`（列表 / 筛选 / 搜索 / 批量 / 导出 / 对账单入口 / 待同步条 / 引导卡） | `Features/Ledger/*` | B1 |
| `TransferManager.vue` | `Features/Ledger/TransferManagerSheet.swift` | B1 |
| `EntryEditor.vue`、`lib/quickEntry.ts` 的 UI、截图识别 | `Features/Editor/*` | B2 |
| 账单详情弹层（`LedgerView.vue` 内）、`EntryHistory.vue`、`TokenManager`（无）、票据附件、结算折叠区 | `Features/Ledger/EntryDetailSheet.swift` 等 | B3 |
| `RecoveryEditor.vue`、`ReceivableEditor.vue` | `Features/Ledger/RecoveryEditorSheet.swift`、`ReceivableEditorSheet.swift` | B3 |
| `TrashView.vue` | `Features/Trash/TrashView.swift` | B3 |
| `StatisticsView.vue`、`CategoryTrendDrawer.vue`、`BeneficiaryDetailDrawer.vue`、`LazyChart`/`StatChart`（ECharts → Swift Charts） | `Features/Statistics/*` | B4 |
| `ReviewView.vue`、`ReportView.vue`（+ `lib/reportCard.ts` → `ImageRenderer`） | `Features/Review/*`、`Features/Report/*` | B5 |
| `NetWorthView.vue`、`AccountFlowView.vue` | `Features/NetWorth/*` | B5 |
| `AccountManager.vue`、`RecurringManager.vue`、`BudgetManager.vue` + `BudgetYearlyCard.vue` | `Features/Accounts/*`、`Features/Recurring/*`、`Features/Budget/*` | B6 |
| `CategoryManager.vue`、`TagsSettingsView.vue`、`GoalSettingsView.vue`、`WeightManager.vue` | `Features/Categories/*`、`Features/Tags/*`、`Features/Goals/*`、`Features/Weights/*` | B7 |
| `ReceivablesView.vue`、`StatementDrawer.vue`、`SubscriptionsView.vue` | `Features/Receivables/*`、`Features/Statements/*`、`Features/Subscriptions/*` | B8 |
| `ChatPanel.vue`、`ChatLauncher.vue`、`ChatAttachmentList.vue` | `Features/Chat/*` | B9 |
| `SecuritySettingsView.vue`、`TokenManager.vue`、`FamilySettingsView.vue` | `Features/Security/*`、`Features/Family/*` | B10 |
| `SystemSettingsView.vue`、`settings/ImportView.vue` | `Features/Admin/*`、`Features/Import/*` | B11 |

---

## 2. 交互转译表（Web → 原生习惯）

| Web 交互 | iOS 实现 |
| --- | --- |
| Vant 底部弹层（`position="bottom"`）+ 下拉关闭 | `.sheet` + `.presentationDetents([.medium, .large])`，下拉手势由系统提供 |
| `showConfirmDialog` | `.confirmationDialog`（危险操作用 `role: .destructive`） |
| `showToast` / `showSuccessToast` | `app.toast.show(…)`（成功用 `.success`，由 `ToastOverlay` 呈现） |
| `<select>` | 表单内 `Picker(.menu)`；工具栏用 `Menu` |
| `<input type="month">` + ‹ › | `MonthPicker`（液态玻璃胶囊） |
| `<input type="date">` / `type="time"` | `DateField` / `TimeField` |
| 顶部工具栏的一排文字按钮 | 导航栏 `ToolbarItem`（系统玻璃）；低频操作收进 `Menu`「…」 |
| 可展开的筛选面板 | 「筛选」Sheet |
| 搜索框 + 搜索历史胶囊 | `.searchable` + `.searchSuggestions` |
| 无限滚动（IntersectionObserver） | `List` 末尾哨兵行 `onAppear` / `.task` 触发下一页 |
| 右下角悬浮「记一笔」与聊天按钮 | 导航栏右上角的 `AddEntryToolbarButton` / `ChatToolbarButton`（不用悬浮按钮） |
| 底部导航胶囊 | 系统 `TabView`（Liquid Glass TabBar，下滑收起） |
| 方向性页面转场 / 边缘右滑返回 | 系统导航转场与边缘返回手势（自动获得） |
| 打开记账即聚焦金额 | `@FocusState` |
| Ctrl+V 全局粘贴截图 | 「粘贴识别」按钮（`UIPasteboard`）+ `PhotosPicker` + 相机 |
| `navigator.share` / 下载链接 | `ShareLink(item: url)`（存储到「文件」、AirDrop、微信…） |
| `<input type="file">` | `.fileImporter` |
| Vant 图片预览 | 全屏图片预览 Sheet（双指缩放） |
| 隐私模式（CSS 模糊金额） | `.privacyRedacted()`（系统 redacted 占位） |
| 外观三态 | `RootView.preferredColorScheme` |
| Service Worker 应用角标 | 悬浮聊天按钮角标（系统级角标需推送能力，见 §4） |
| 顶栏成员头像堆叠 | 「我的」Tab 用户卡与家庭成员页 |
| ECharts 柱状 / 折线 / 面积图 | Swift Charts；热力图、桑基图用 SwiftUI 自绘（`Canvas`/`Path`） |
| 年报分享长图（Canvas 自绘） | `ImageRenderer` 渲染 SwiftUI 视图 → PNG → `ShareLink` |

---

## 3. 业务规则清单（必须逐条保留；实现后对照自检）

### 3.1 记账编辑器【B2】

- [ ] 金额 `^\d{1,8}(\.\d{1,2})?$` 且 `0 < x ≤ 99,999,999.99`；支持加减算式（`10+5`）先折算再校验。
- [ ] 发生日期必填，`1900-01-01 ≤ 日期 ≤ 今天`；时刻留空取现在，提交前归一为 `HH:mm:ss`。
- [ ] 优惠券仅支出可填，可选，> 0 且最多两位小数；非支出时提交 `null`。
- [ ] 新建默认值：类型支出、付款人 = 当前用户、归属 `HOME`、分类 = 该类型最常用（已删则取首个）、日期今天、时刻现在；`requestId` 新建时生成。
- [ ] 编辑保留原付款人 / 归属 / 账户 / 日期 / 时刻 / `version`，不带 `requestId`。
- [ ] 复制只带 `type / amount / categoryId / note`，其余按新建规则；复制态自动展开详情。
- [ ] 类型切到收入时归属重置 `HOME`；编辑转账时不可切回收支；编辑账目时不可切到转账。
- [ ] `DUPLICATE_SUSPECTED`：确认弹层「这笔好像记过了」，列出最多 2 条相似账目（`日期 · 分类 ¥金额 · 付款人`），「仍要记录」→ `force: true` 重提。
- [ ] `EDIT_CONFLICT`：错误内联展示 +「加载最新版本」→ 确认后重新拉取覆盖表单。
- [ ] 新建遇 `NETWORK_ERROR`：原请求体入离线队列，提示「已暂存，联网后自动同步」；识别图不随队列（提示联网后手动补传）；清除「记完标记」；表单复位到连续记账态。
- [ ] 新建成功（连续记账）：累计分类频次 + 最近组合；`app.dataChanged(saved)`；`budgetNotice` 与 `anomalyNotice` 用「；」拼接 toast；`family.fresh` 时刷新会话；识别图自动作为票据上传（失败仅提示）；表单清金额 / 备注 / 优惠券，保留类型 / 分类 / 付款人；重新生成 `requestId`；取消按钮变「完成」；顶部闪现「已保存 ¥x，继续记下一笔」。
- [ ] 编辑成功：关闭编辑器，`app.dataChanged()`，提示「账目已更新」；识别图上传到该账目。
- [ ] 转账：需 ≥ 2 个未归档账户；转出 / 转入必选且不同；手续费可选（非法则清空并提示）；成功提示「转账已记录 / 转账已更新」；转账不计收支。
- [ ] 详情区：新建默认收起，编辑 / 转账 / 复制展开；收起时以摘要胶囊显示非默认项（日期、账户、归属、记完标记）。
- [ ] 快捷备注按分类名给出；重复点同一标签提示「备注里已经有「x」了」；备注 ≤ 200 字。
- [ ] 模板：「最近」胶囊（置顶优先，默认 8 条，按当前类型过滤、剔除已删分类）；管理面板可置顶 / 取消置顶 / 删除 / 点选回填。
- [ ] 截图识别：压缩（宽 ≤ 1080，JPEG 0.7）→ base64 → `POST /entries/recognize`；无结果提示「这张截图里没有识别出账目」；单笔直接回填并提示；多笔回填第一笔并列出可切换；回填时空值保留表单默认，时间截到分钟，收入归属重置；编辑转账态不回填。
- [ ] 记完标记（仅新建支出）：「待报销 / 代垫」二选一，保存成功后打开标记弹层；保存按钮文案变为「保存并标记…」。

### 3.2 账单页与转账管理【B1】

- [ ] 月份范围 `1900-01 … 9999-12`；翻月时清空自定义区间与「全部日期」。
- [ ] 筛选：类型 / 分类（随类型过滤；类型变化后分类不在列表则清空）/ 成员 / 归属 / 资金账户（未归档，首次展开才加载）/ 标签（首次展开才加载）/ 日期区间 / 金额区间。
- [ ] 日期区间两端齐全且 `start ≤ end` 才生效；清空回到当月；与整月完全一致不算筛选。
- [ ] 搜索：草稿与生效关键词分离；≤ 50 字符；历史最近 8 条（含 `#标签`）去重；无结果时提供「清空关键词」「扩大到全部日期」（`1900-01-01 … 今天`）。
- [ ] 排序默认 `date_desc`；金额排序时不按天分组（平铺并显示日期）。
- [ ] 分页 `size=20`，按 `id` 去重合并；加载满 1000 条后停止并提示缩小范围。
- [ ] 查询条件变化即重载并清空批量选择集。
- [ ] 刷新 = 转账刷新 + 账单重载 + 会话刷新 + 分类强刷 + 预算强刷。
- [ ] 汇总卡用服务端 `totals`；预算条仅在「有总预算 + 无筛选 + 当月」出现，已用 = `max(expense − refundIncome, 0)`；有退款收入时附说明。
- [ ] 离线降级只对「无筛选 + 默认排序 + 首页」生效：失败且有缓存 → 显示缓存 + 「当前为离线数据 · 缓存于 HH:mm，可能不是最新。」+ 重新加载；失败且无缓存 → 错误态。
- [ ] 有筛选且面板收起时显示「已应用筛选条件 · N 项条件」与「清除筛选」。
- [ ] 月度对账单入口：`features.statement.read` 且非示例模式、非「全部日期」、月份 < 当月才出现；已生成显示确认进度（`OPEN` 带红点），未生成提供「生成对账单」。
- [ ] 批量管理：行点击切换选中；「全选本页」「改分类」「删除所选」；结果提示含跳过笔数。
- [ ] 导出三选一（标准 CSV / 含结算列 CSV / Excel 表格）→ 确认（范围 + 条件摘要）→ 下载 → 系统分享。
- [ ] 点击行先以列表数据打开详情，同时 `GET /entries/{id}` 刷新；失败关闭并提示。
- [ ] 删除账目：确认 → `DELETE /entries/{id}?version=` → 提示「账目已删除」→ `app.dataChanged()`。
- [ ] 再记一笔：重新读取最新数据；`businessKind != NORMAL` 时提示「X不支持再记一笔，请在原支出的结算中重新登记」。
- [ ] 转账管理：按账单页当前范围列出；编辑 / 删除（确认后 `DELETE ?version=`）；「已展示 x / y 笔 · 当前范围共转出 ¥z」；账户不足 2 个时提示去设置添加。

### 3.3 账目详情 / 退款 / 待收回编辑 / 回收站【B3】

- [ ] 详情字段：金额、分类、类型、业务性质、支出人 / 收款人、归属（支出）、优惠券、关联支出、账户、发生时间、录入、修改（仅当 `updatedAt != createdAt`）、备注（`#标签` 可点 → 跳账单页搜全部日期）。
- [ ] 票据：每笔最多 5 张；上传成功提示「票据已挂到这笔账目」；删除需确认；非图片提示「该附件为文件，不支持预览」。
- [ ] 结算区仅「支出 + NORMAL」：原始消费 / 退款合计 / 净支出 / 可再退；报销摘要（约定 / 已到账 / 待收、逾期标签）；操作 = 登记退款、关联已有收入、标记代垫、标记待报销、登记到账、查看待收回（按 `features.settlement` 开关显示）。
- [ ] 关联已有收入：候选 `start = 账目发生日, size = 20`；点选后 `linkIncome`，成功提示「已关联为退款」并重载结算。
- [ ] 特殊回款账目详情只读：提示「X记录请在原支出的结算中操作，或撤销后在回收站恢复。」。
- [ ] 退款登记：金额 > 0 两位小数；到账日期在 `[原支出发生日, 今天]`；收款人默认当前用户；账户可选；`DUPLICATE_RECOVERY_SUSPECTED` → 确认后 `force`；`RECOVERY_LIMIT_EXCEEDED` / `VERSION_CONFLICT` → 提示并重拉额度；成功后保留弹层、清空金额与备注、换新 `requestId`。
- [ ] 已登记退款可「撤销」/「解除关联」（历史关联的收入），均需确认。
- [ ] 待收回编辑：`mark` 可切换报销 / 代垫；对象、金额必填；`receipt` 日期在原支出之后；`DUPLICATE_RECOVERY_SUSPECTED` → 确认后 `force`。
- [ ] 回收站：类型 / 收付款人 / 删除人筛选，游标分页；恢复需确认；`DUPLICATE_SUSPECTED` → 确认「已有相似账目」后 `force`；按账目缓存 `{version, requestId, force}`；恢复后按 `currentState` 提示；409（非 `OPERATION_BUSY`）清缓存并重载。
- [ ] 特殊回款的恢复走 `settlement(sourceEntryId)` → `restoreRecovery`，确认文案不同。
- [ ] 彻底删除 / 清空回收站均需确认；清空时被引用的自动跳过。

### 3.4 统计 / 走势 / 归属明细【B4】

- [ ] 模式：按月 / 按年 / 自定义（默认最近 30 天含今天）；维度：家庭 / 各成员（自己显示「我」）。
- [ ] 查询：月 = `year + month`；年 = `year`；自定义 = `start + end`；均追加 `memberId`。
- [ ] 分类排行按消费口径 `net`（缺失回退 `amount`），占比以 `netExpense`（或 `totals.expense`）为分母；默认 TOP5，可展开全部。
- [ ] 环比（月模式，1 月不显示）；同比（独立请求去年同月）；自定义区间对比上一等长区间；日均支出（当期按已过天数折算）；完全持平显示「持平」。
- [ ] 预算条仅「月 + 家庭 + 当月」；消费口径抵扣明细可展开。
- [ ] 年模式附加：年预算进度、两年对比（前 10 个分类、新增标签）、全年记账热力图（周一起始、5 档）、资金流向。
- [ ] 分类走势（全年 12 个月净支出）驱动排行行的环比小字与预算 chip；点分类开走势抽屉（累计 / 有账月均 / 峰值 + 逐月明细）。
- [ ] 钱为谁花：占比条 + 图例；点开明细抽屉（按金额 / 日期排序，分页，上限 200，「在账单页查看与筛选」）。
- [ ] 统计与走势均有离线缓存降级；自定义区间 `start > end` 时提示「开始日期不能晚于结束日期」。

### 3.5 复盘 / 年报 / 净资产 / 账户流水【B5】

- [ ] 复盘：月份 ≤ 当月；AI 摘要只有点「生成 / 重新生成」才请求 `regenerate=true`；失败时后端仍 200（`summary = null`）不能误报成功；分类异动（最多 8 条、异常标签）、储蓄目标进度、对账状态（跳账单页处理）、财务体检三指标。
- [ ] 年报：年份 `2000…2100`；同时请求去年数据做对比（去年无数据不显示）；月度节奏峰值高亮；TOP5 分类；全年 12 个月对账状态网格（点开对账单）；成员贡献；记账天数 / 总笔数 / 日均 / 最大一笔；分享年度账单（渲染 PNG → 系统分享）。
- [ ] 净资产：净资产 = 资产 − 信用卡负债；近 12 个月走势（可展开明细）；账户构成（归档不计入；信用卡欠款 / 溢存）；离线缓存降级。
- [ ] 账户流水：月视图合并收支与转入转出，按时间倒序；转入 `+`、转出 `−`（转出含手续费）；各取前 100 条，超出给截断提示；余额 = 期初 + 收入 − 支出 + 转入 − 转出。

### 3.6 资金账户 / 周期账单 / 预算【B6】

- [ ] 账户：期初余额 `^-?\d{1,8}(\.\d{1,2})?$`；仅信用卡提交账单日（1–28）/ 还款日（1–31）；删除 = 无流水物理删除、有流水转归档；归档账户可恢复；账户合计（净额）。
- [ ] 一键对账：输入当前真实余额 → 预览将调整金额（差额并入期初）→ `reconcile` → 提示「已校准，当前 ¥x」。
- [ ] 信用卡账单卡：本期应还 / 已还 / 账单 / 未出账单 / 当前欠款或余额；还款日文案（已过 / 今天 / 3 天内 / 具体日期）；「还款」= 预填转账（转入 = 该卡，备注「信用卡还款」）。
- [ ] 周期账单：金额 > 0；间隔天数 2–365；截止日期不早于今天；起始 ≤ 截止；仅对应频率提交 `dayOfWeek / monthOfYear / intervalDays`；已完结规则排最后；立即记账 / 跳过本期 / 停用（确认文案按频率如实描述）；还款进度与计划（起始 + 截止齐全才有）。
- [ ] 预算：默认层 / 单月覆盖层切换（有未保存修改需确认）；总预算与分类预算各自校验；分配反馈（剩余 / 超出 / 恰好）；清空全部；保存后 `invalidateBudget()` 并重拉；单月视图展示上月结转。
- [ ] 年度预算：可设置 / 编辑 / 清除；进度 = YTD 净支出。

### 3.7 分类 / 标签 / 储蓄目标 / 体重【B7】

- [ ] 分类：仅自定义分类（`familyId != nil`）可编辑 / 删除；`CATEGORY_IN_USE` 提示「该分类已被账目使用，无法删除」；图标 20 选、色板 14 选；名称 ≤ 24。
- [ ] 标签：来自备注 `#词`；重命名去 `#` 前缀、1–20 字、不含空格与井号；重命名会改写相关账目备注；删除只摘除 `#词`（确认文案含使用笔数）。
- [ ] 储蓄目标：名称必填、金额 > 0；存入（日期 ≤ 今天）与撤销存入（确认）；归档 / 恢复 / 彻底删除（仅归档态可删，不可恢复）；达成 = 累计存入 ≥ 目标；目标日倒计时。
- [ ] 体重：20–500 kg；记录日期 ≤ 今天，同一天覆盖；每人每天一条；身体档案（身高 80–250、年龄 10–100）仅本人可改；趋势双线与明细（仅本人记录可删）。

### 3.8 待收回 / 对账单 / 订阅日历【B8】

- [ ] 待收回：类型（全部 / 报销 / 代垫）+ 进度（未收齐 / 未收回 / 部分收回 / 已收齐 / 已取消 / 全部）+ 只看逾期；汇总（待收回 / 已逾期 / 事项数）；游标分页。
- [ ] 事项详情：约定 / 已收到账 / 原消费 / 原付款人 / 发生日期 / 备注 / 到账记录；登记到账、调整约定、取消事项（确认）、恢复事项、历史。
- [ ] 进度文案：已取消 / 已收齐 / 部分收回 / 未收回。
- [ ] 对账单：快照只读；净支出（消费口径）大字；收入 / 结余 / 笔数；分类 TOP5；成员收支；待收回；删改提示；确认位（全员）；确认无误 / 重新对账 / 有疑问（必须写说明）；操作记录；`reopenDiff` 提示；生成幂等。
- [ ] 订阅与日历：固定成本总览（月化近似）；即将扣款（倒计时排序）；财务日历（周一起始；周期扣款 / 信用卡账单日与还款日 / 储蓄目标日）；不可翻到未来月。

### 3.9 聊天【B9】

- [ ] SSE `chat.ready` / `chat.changed` / `chat.heartbeat`；断线指数退避重连（1s·2ⁿ，上限 30s + 抖动）；服务端每 5 分钟断流属正常。
- [ ] 轮询兜底：SSE 已连且面板未开 5 分钟一次，否则 30 秒；后台不轮询。
- [ ] 首次打开：有未读 → 从 `lastReadSeq` 之后向前翻；否则取最新 50 条。
- [ ] 窗口上限 300 条；`merge` 去重排序；命令的 SYSTEM 回复按 `clientMessageId` 消掉待确认项。
- [ ] 已读游标：只确认「亲眼看到」的消息（`visibleReadCursor` 口径），400ms 防抖上报，失败 2s 重试。
- [ ] 发送：内容归一换行后 `trim`；`≤ 2000` 字、不含 `\0`；附件须全部就绪；待确认 ≤ 30 条；失败可重试，4xx 类不可重试只能「重新编辑」。
- [ ] 附件：每条 ≤ 5 个、单个 20MB、合计 50MB；串行上传；缩略图失败回退原图；图片可全屏预览，其它文件可分享 / 存储。
- [ ] `CHAT_IDENTITY_CHANGED` → 提示并刷新会话。

### 3.10 安全 / 家庭 / 导入 / 系统管理【B10 · B11】

- [ ] 修改密码后**所有会话失效**：成功后清本地会话回登录页并提示「密码已修改，请重新登录」。
- [ ] API Token：仅显示一次；未复制就再次生成需确认；撤销需确认。
- [ ] 全量备份下载（JSON）；从备份恢复需确认（不可撤销、幂等可重复），文件 ≤ 64MB。
- [ ] 家庭：仅创建者可改名、可生成邀请；邀请 24 小时有效、仅一次；成员满员不可再邀请；邀请链接可复制 / 系统分享。
- [ ] 邀请加入：`410` = 邀请不可用且不可重试；已登录用户可「以当前账号加入」（空壳家庭）或新建账号。
- [ ] CSV 导入：编码自动识别；四种格式自动判别；预览前 50 条与分类 / 账户映射；串行提交；`requestId` 由行内容派生（重复导入不重复入账）；`DUPLICATE_SUSPECTED` 计入「跳过疑似重复」。
- [ ] 系统管理：仅管理员；运行时开关 + 家庭人数上限 2–100；邀请码生成即作废旧码；用量总览；每日备份心跳；自动化任务可立即运行；功能使用度表。

---

## 4. Web 独有能力的处理

| Web 能力 | iOS 处理 | 原因 |
| --- | --- | --- |
| Web Push 推送（VAPID） | **不支持**。打开 App 期间靠 SSE + 轮询保证实时；不提供「推送提醒」开关 | 原生推送需要 APNs 与后端改动（设备注册接口），超出本次前端重构范围 |
| PWA / Service Worker / 添加到主屏幕 | 由原生安装（IPA）替代 | — |
| 浏览器 WebAuthn 通行密钥注册 / 登录 | 仅保留通行密钥**列表与删除**；原生注册 / 登录预留为扩展位 | 需 Associated Domains 能力 + 服务器 AASA 文件 + 正式签名，与「无签名打包」不兼容 |
| 长效免登 | 保留（90 天 Cookie 会话 + 自动续期）；另提供可选的 Face ID 应用锁 | 原生等价能力 |
| iOS 快捷指令截图记账 | 不受影响（服务端能力；App 内保留 API Token 管理） | — |
| 键盘快捷键（N、`/`、Esc、Tab 焦点陷阱） | 不实现 | 触屏无需系统化处理；iPad 支持后再加 `.keyboardShortcut` |
| 多标签页同步（`storage` 事件、Web Locks） | 不需要 | 单进程 |
