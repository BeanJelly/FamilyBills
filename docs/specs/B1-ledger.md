# 任务 B1 · 账单页（列表 / 筛选 / 搜索 / 批量 / 导出 / 对账单入口 / 待同步 / 引导卡）+ 转账管理

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\views\LedgerView.vue`（只做列表与工具部分，
详情弹层 / 结算 / 退款由 B3 做）、`components\TransferManager.vue`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文；组件用法与视觉要求）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.2**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Router`、`SheetCoordinator`、`AppModel`、`LedgerFilterRequest`）
5. `docs/01b-CONTRACT-CORE.md` §1.1–1.2、§1.5（周期计算不用）、§3.2–3.3、§3.5、§3.10、§4（全部签名）
6. `docs/01a-CONTRACT-MODELS.md` §3、§7、§8（`Entry`、`EntriesPage`、`StatementRow`…）
7. `LedgerView.vue` 全文 + `TransferManager.vue`
8. **真实源码**（A 阶段已落地，写之前先读）：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

账单 Tab 的首页——全 App 的第一场景（「打开 → 记完 → 离开」要最快最稳），以及从账单页打开的「转账管理」根级 Sheet。

## 你负责的文件（`FamilyBills/Features/Ledger/`，只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `LedgerView.swift` | `LedgerView`（页面） |
| `LedgerModel.swift` | `LedgerModel`（全部状态与逻辑）、`LedgerRange`、`LedgerDayGroup` |
| `LedgerRow.swift` | `LedgerRow`（账目行）与日分组头（`private`） |
| `LedgerFilterSheet.swift` | `LedgerFilterSheet`（筛选 Sheet） |
| `ExportSheet.swift` | `ExportSheet`（导出：格式选择 → 确认 → 下载 → 分享） |
| `LedgerExtras.swift` | `StatementStrip`、`PendingWritesStrip`、`OnboardingCard` |
| `TransferManagerSheet.swift` | `TransferManagerSheet` + `TransferManagerModel` |

## 页面结构（原生交互方案）

```text
NavigationStack 根
├ 导航栏（inline）
│  principal：MonthPicker（month 绑定 model.month，允许翻到未来月）；searchAllDates 时显示「全部日期」胶囊
│  trailing：筛选按钮（line.3.horizontal.decrease + 条件数角标）→ LedgerFilterSheet；
│            Menu「…」：刷新 / 批量管理 / 导出 / 转账 / 隐私模式 Toggle
│  批量管理模式下：leading「完成」；principal「已选 N 笔」+「全选本页」；trailing「改分类」Menu +「删除」
├ .searchable（navigationBarDrawer，prompt「搜索备注或 #标签」）+ .searchSuggestions（最近 8 条）
└ List(.plain)
   ├ OnboardingCard（fresh 家庭且未跳过）
   ├ SummaryCards（当期 totals）+ BudgetBar（条件见规则）+ 退款收入说明
   ├ PendingWritesStrip（离线待同步 / 失败卡）
   ├ 离线横幅 / 行内错误条（保留旧数据）
   ├ 筛选摘要条（已应用筛选条件 · N 项条件 | 清除筛选）
   ├ StatementStrip（已结束月份）
   ├ 明细区头：标题「账单明细」+「N 笔记录」+ 排序 Menu
   ├ 按日分组（默认排序）或平铺（金额排序）的 LedgerRow
   ├ 加载哨兵 / 「日子有迹可循」/ 1000 条上限提示
   └ 更新时间
```

* 批量管理沿用系统的「选择模式」习惯：导航栏切换为操作工具栏，行首出现选择圆圈（点击切换选中）。
* 悬浮「记一笔」按钮由应用壳提供（你不用画）；`List` 记得 `.floatingControlsInset()`。

## LedgerModel 需要的状态（名称可用，语义不可少）

`month`、`type`、`categoryID`、`memberID`、`beneficiary`、`accountID`、`tagID`、`dateStartDraft` / `dateEndDraft` / `appliedRange`
（日期草稿与生效值分离）、`amountMinDraft` / `amountMaxDraft` / `appliedAmountMin` / `appliedAmountMax`、`searchDraft` /
`appliedKeyword` / `searchAllDates`、`sort`（默认 `.dateDesc`）、`result` / `items` / `loadedKey`、`isLoading` / `isLoadingMore` /
`loadError` / `offlineSince` / `lastUpdatedAt`、`isManageMode` / `selectedIDs`、`accountOptions` / `tagOptions`、`searchHistory`、
`statementRows`、`statementEnabled` / `statementConfirmEnabled`、`isExporting` / `exportedFile`、`successTick` / `errorTick`。

计算属性：`range`（全部日期 = `1900-01-01…今天`；否则 `appliedRange ?? 当月`）、`queryKey`、`isFiltered`、`filterCount`、
`periodLabel`、`heroLabel`（「本月支出」/「N 月支出」/「MM.DD – MM.DD 支出」/「筛选结果 · N 笔」）、`hasNext`、`isAmountSort`、
`dayGroups`（按 `occurredOn` 分组 + 服务端 `days` 小计）、`guideVisible`、`statementStripVisible`、`monthStatement`、
`budgetSpent`（= `max(expense − refundIncome, 0)`）。

方法：`load(_:more:)`、`refresh(_:)`、`applyDateDraft()`、`applyAmountDraft()`、`applySearch(_:)`、
`clearSearch()`、`expandToAllDates()`、`resetFilters()`、`toggleManage()`、`toggleSelect(_:)`、`selectAllPage()`、
`batchChangeCategory(_:to:)`、`batchRemove(_:)`、`export(_:format:) async`、`syncNow(_:)`、`dismissQueueFailure(_:)`、
`loadStatements(_:)`、`openOrCreateStatement(_:)`、`applyFilterRequest(_:)`（消费 `app.router.ledgerFilterRequest`）。

## 关键行为（对照 `03 §3.2` 逐条实现）

* **加载**：`EntryService.list(EntryListQuery(start:end:…size:20))`；`generation` 代数丢弃过期响应；按 `id` 去重合并；
  满 1000 条停止加载。成功：写离线缓存 `ledger:<familyId>:<month>`（仅无筛选 + 默认排序 + 首页）；失败：同样条件下读缓存
  （`offlineSince` = 缓存时间），否则 `loadError`。`offlineSince != nil` 时显示横幅 + 「重新加载」；`loadError` 且有旧数据显示
  行内错误条「当前保留上次结果。」
* **刷新**：`app.offlineQueue` 触发的转账刷新 + `load` + `session.refresh()`（吞错）+ `session.loadCategories(force: true)` +
  `session.loadBudget(force: true)`。
* **翻月**：边界 `1900-01…9999-12`；清 `appliedRange` 与 `searchAllDates`。
* **搜索**：`.onSubmit(of: .search)` → `applySearch`（trim、≤ 50 字符否则提示「搜索关键词最多 50 个字符」、写历史）；
  历史存 `KeyValueStore` 键 `jz-search-history:<familyId>`；空结果提示 +「清空关键词」「扩大到全部日期」。
* **跨页筛选请求**：`.onAppear` / `.onChange(of: app.router.ledgerFilterRequest)` → `applyFilterRequest`：写入 `type / beneficiary /
  memberID / keyword / sort / searchAllDates / appliedRange`（`start`–`end` 恰好整月时直接翻到该月）→ `consumeFilterRequest()` → 重载。
  `app.router.ledgerStatementMonth` 非空 → 翻到该月、加载对账单列表、打开或生成（`StatementService.generate(month:)`）→
  `app.sheets.present(.statement(id:))` → `consumeStatementRequest()`。
* **筛选 Sheet**：`Picker(.menu)` 们直接绑定已生效条件；分类随类型过滤；账户选项首次打开时加载（未归档）；标签首次打开时加载；
  日期区间与金额区间是草稿，「完成」时校验并生效（日期 `start ≤ end`；金额两位小数、下限 ≤ 上限，否则 toast）。
  「清除条件」= `resetFilters()`。角标数 = `filterCount`。
* **对账单入口**：`task` 里 `try? await app.features.get()` 取 `statement.read / confirm`；`statementStripVisible` 见规则；
  已生成 → 文案「该月已对清」或「对账单待确认 x/y」（`OPEN` 带红点），点击 `present(.statement(id:))`；未生成 →「该月还没有对账单 / 生成对账单」。
* **批量**：查询条件变化即清空 `selectedIDs`；改分类 = 选目标分类的 Sheet（分类网格）→ 确认 → `batchChangeCategory`；
  删除 = 确认 → `batchDelete`；结果 toast 含跳过笔数；成功后 `app.dataChanged()` 并重载。
* **导出**：`Menu` 三项（标准 CSV / 含结算列 CSV / Excel 表格）→ `confirmationDialog`「导出 …」（范围 + 条件摘要）→
  `EntryService.export(query, format:)` → `exportedFile` → `ExportSheet`（文件名 + `ShareLink(item: url)`「分享 / 存储到「文件」」）。
  导出中可取消（取消 = 不显示）。
* **待同步条**：读 `app.offlineQueue.items / failures / pendingCount / pendingTotal`；「立即同步」→ `app.offlineQueue.replay()`
  （`belongsToCurrent(userId:)` 为 false 时提示「队列由另一账号暂存，请换回该账号后同步」）；成功 → toast + `app.dataChanged()`；
  失败卡「知道了」= `dismissFailure`。展示前 3 条待同步项。
* **引导卡**：`app.session.family?.fresh == true` 且 `!app.settings.onboardingSkipped` 且非示例模式；按钮：改家庭名（`router.open(.family)`）、
  记第一笔（`present(.editor(.newEntry))`）、邀请对方（`.family`）、先看看示例（`app.enterDemo()`）、跳过引导（写 `onboardingSkipped`）。
* **行**：`LedgerRow(entry:isSelected:isManageMode:tone:)`——管理模式显示选择圈；否则 `CategoryIconView(name: entry.categoryIcon, color: entry.categoryColor)`；
  中间：分类名（+ 特殊回款 `StatusChip`）+ 备注（`TaggedNoteText`，无备注显示「日常支出」/「一份收入」）· 时刻（金额排序时显示日期）；
  右侧：金额 `MoneyText(amount, sign:, colorized: true)` + 付款人（首字 `AvatarView`（按成员序号取 tone）+ 昵称）。
  成员 tone：`app.session.memberIndex(id:) == 0` → `.owner`，否则 `.partner`。
* **点击行**：管理模式切换选中；否则 `app.sheets.present(.entryDetail(entry))`。
* **空态**：`AsyncStateView(kind: .empty, title: "这个范围里还没有记录" / "日子，从第一笔开始", …, actionTitle: "清除筛选" / "记下第一笔")`；
  全新账本（无筛选、加载完成、无记录）底部附「第一次用？查看使用帮助」→ `router.open(.help)`。

## TransferManagerSheet（根级 Sheet）

* 关闭按钮 → `app.sheets.dismiss()`；标题「内部转账」；`.presentationDetents([.medium, .large])`。
* `TransferManagerModel`：按传入的 `month / start / end` 用 `AccountService.transfers(start:end:page:size:)` 分页（20）；
  `activeAccountCount`（未归档账户数，`AccountService.options()`）；删除 = 确认 → `deleteTransfer(id:version:)` →
  `app.dataChanged()`；编辑 → `app.sheets.replace(with: .editor(.editTransfer(transfer)))`；「转账」/「记一笔转账」→
  `app.sheets.replace(with: .editor(.newTransfer(nil)))`。
* 文案照 `TransferManager.vue`（空态两种：账户不足 2 个「需要至少两个可用账户，去设置添加账户」→ `router.open(.accounts)`；
  否则「储蓄卡还信用卡、给对方转零花钱，都可以在这里记。」）。
* 行：`ArrowLeftRight` 图标、`转出 → 转入`、日期 · 时刻 · 经手人 · 备注、金额（+「+费 ¥x」）、尾部「编辑 / 删除」按钮。
* 底部：「已展示 x / y 笔 · 当前范围共转出 ¥z」+「查看更多转账」。`.task(id: app.revision)` 重载。

## 自检

1. `python -I tools/check_swift.py --only Features/Ledger`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`LedgerView`、`TransferManagerSheet` 为 0。
3. 逐条核对 `03 §3.2`；所有中文文案到 `LedgerView.vue` / `TransferManager.vue` 里 grep 确认。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
