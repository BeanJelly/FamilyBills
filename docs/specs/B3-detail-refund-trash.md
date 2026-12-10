# 任务 B3 · 账目详情 / 变更历史 / 结算区 / 退款登记 / 待收回编辑 / 回收站

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：
`D:\workspace\idea\jizhang\frontend\src\views\LedgerView.vue`（**只做详情弹层部分**：`details()`、票据附件、结算折叠区、删除 / 再记一笔、
`ReceivableEditor` 的调用；列表与工具栏由 B1 做）、`components\{EntryHistory,RecoveryEditor,ReceivableEditor}.vue`、`views\TrashView.vue`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.3**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §3–§4（`AppSheet`、`SheetCoordinator`、`ReceivableEditorContext`、`LedgerFilterRequest`）
5. `docs/01b-CONTRACT-CORE.md` §1.8（`Beneficiary`）、§3.2、§3.4、§4（签名）
6. `docs/01a-CONTRACT-MODELS.md` §3、§6、§7（`Entry`、`HistoryItem`、`SettlementView`、`RefundSummary`、`ReceivableView`、`RestoreResult`）
7. 上面列出的 Web 源
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

四个根级 Sheet / 页面：账目详情、退款登记、待收回编辑（三种模式）、回收站。它们是「数据可信」的最后一道 UI 防线——
确认弹层、乐观锁版本号、幂等 `requestId`、特殊回款的分流都必须原样保留。

## 你负责的文件（只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Ledger/EntryDetailSheet.swift` | `EntryDetailSheet`（根级 Sheet）+ `EntryDetailModel` |
| `FamilyBills/Features/Ledger/EntryHistoryView.swift` | `EntryHistoryView`（变更历史，可折叠） |
| `FamilyBills/Features/Ledger/SettlementSection.swift` | `SettlementSection`（结算折叠区：摘要 + 四格 + 操作 + 候选收入列表） |
| `FamilyBills/Features/Ledger/AttachmentGrid.swift` | `AttachmentGrid`（票据缩略图网格：上传 / 删除 / 预览）+ `AttachmentPreviewSheet` |
| `FamilyBills/Features/Ledger/RecoveryEditorSheet.swift` | `RecoveryEditorSheet`（根级 Sheet：登记退款 + 已登记退款列表）+ `RecoveryEditorModel` |
| `FamilyBills/Features/Ledger/ReceivableEditorSheet.swift` | `ReceivableEditorSheet`（根级或嵌套 Sheet：mark / receipt / edit）+ `ReceivableEditorModel` |
| `FamilyBills/Features/Trash/TrashView.swift` | `TrashView`（`Route.trash` 目的地）+ `TrashModel` |

## EntryDetailSheet（`init(entry: Entry)`）

* `EntryDetailModel`：`entry`（打开后立即 `EntryService.entry(id:)` 刷新；失败 → toast + `app.sheets.dismiss()`）、`isLoadingDetail`、
  `settlement: SettlementView?`、`settlementOpen`、`candidates: [Entry]`、`candidatesLoaded`、`attachments: [EntryAttachment]`、
  `attachmentsBusy`、`receivingEditor: ReceivableEditorContext?`（本地嵌套 Sheet）、`busy`、`deleting`、`confirmDelete` 等。
* `task` 里：`try? await app.features.get()` 取 `settlement.createReimbursement / createAdvance / statement.read`；
  `loadAttachments`；`loadSettlement`（仅支出 + NORMAL）。
* 版面（`ScrollView`，`.presentationDetents([.medium, .large])`，关闭按钮 → `app.sheets.dismiss()`）：
  1. **Hero**：大号 `CategoryIconView`、`MoneyText(amount, sign:, showsCurrency: true, colorized: true)`（大字）、
     「分类 · 支出/收入 · 业务性质」。
  2. **字段**（两列网格 → 大字号单列）：支出人 / 收款人、归属（支出）、优惠券、关联支出（`#id`）、账户、发生时间（`occurredOn timeText`）、
     录入（`createdByNickname · timestamp`）、修改（仅 `updatedAt != createdAt`）、备注（`TaggedNoteText`，点 `#标签` →
     `app.sheets.dismissAll(); app.router.requestLedgerFilter(LedgerFilterRequest(keyword: "#tag", allDates: true))`）。
  3. **票据** `AttachmentGrid`：标题「票据凭证（n/5）」+「添加票据」（`PhotoPickerButton` 可自己用 `PhotosPicker` 实现，
     或引用 B2 的同名类型前先 `Grep` 确认存在；不存在就自己写一个私有包装）；每笔最多 5 张；上传成功 toast「票据已挂到这笔账目」；
     删除确认「删除这张票据？」；缩略图用 `AuthenticatedImage(attachmentID:thumb:)`；点图片全屏预览（`AttachmentPreviewSheet`，
   `AuthenticatedImage(attachmentID:, thumb: false)`，支持双指缩放）。
  4. **结算区** `SettlementSection`（支出 + NORMAL）。
  5. **变更历史** `EntryHistoryView(entryID:active:)`。
  6. **操作**：特殊回款只读提示「X记录请在原支出的结算中操作，或撤销后在回收站恢复。」；否则「删除」/「再记一笔」/「编辑」。
* 操作流：
  * 删除：确认「删除这笔账目？」→ `EntryService.delete(id:version:)` → `app.sheets.dismiss(); app.dataChanged(); toast「账目已删除」`；
    失败 toast 并重载账单（`app.dataChanged()` 触发）。
  * 再记一笔：`entry(id:)` 取最新；`businessKind != .normal` → toast「X不支持再记一笔，请在原支出的结算中重新登记」；
    否则 `app.sheets.replace(with: .editor(.copyEntry(EntrySeed(type:, amount: Money.plain(amount), categoryID:, note: noteText))))`。
  * 编辑：`app.sheets.replace(with: .editor(.editEntry(entry)))`。
  * 登记退款：`app.sheets.replace(with: .recovery(entry))`。
  * 查看待收回：`app.sheets.dismissAll(); app.router.open(.receivables)`。

## SettlementSection

* 折叠头：「结算」+ 摘要「退款 ¥x · 净支出 ¥y」+ 展开箭头；展开后加载 `EntryService.settlement(entryID:)`（失败 toast 并收起）。
* 四格：原始消费 / 退款合计 / 净支出 / 可再退（`¥`，`max(availableRefund, 0)`）。
* 报销块（`settlement.receivable` 非空）：「报销 · {counterparty}」（`overdue` 加「已逾期」chip）；三格 约定报销 / 已收到账 / 待收回；
  「登记到账」（`outstandingAmount > 0`）→ 本地嵌套 Sheet `ReceivableEditorSheet(context: .init(mode: .receipt, source: nil, receivable: <由 brief 适配>))`；
  「查看待收回」→ `app.sheets.dismissAll(); app.router.open(.receivables)`。
* 操作：「登记退款」（`availableRefund > 0`）、「关联已有收入」（→ `EntryService.linkCandidates(start: entry.occurredOn, size: 20)` →
  候选列表「点选一笔历史收入，关联为本支出的退款：」→ `linkIncome(...)` 成功 toast「已关联为退款」+ `app.dataChanged()` + 重载结算；
  无候选「没有找到可关联的历史收入。」）、「标记代垫」/「标记待报销」（无 `receivable` 且对应开关开启；`source` 用结算视图的 `sourceVersion`）。
* 保存后（`onSaved` 回调）：重载结算 + `app.dataChanged()`。

## EntryHistoryView（`init(entryID: Int, active: Bool)`）

折叠按钮「查看变更历史 / 收起变更历史」；展开时 `EntryService.history(entryID:beforeID:)`；动作名 新增 / 修改 / 删除 / 恢复；
每条「动作 · 昵称 · 时间」+ `labelsSource == "CURRENT_FALLBACK"` 时提示「早期记录未保存当时名称，此处使用当前名称。」+
逐条「label：before → after」；「加载更多历史」；空「暂无历史记录。」。`entryID` 或 `active` 变化时清空并收起。

## RecoveryEditorSheet（`init(source: Entry)`，根级 Sheet）

* 头部「登记退款」+「原支出：{分类} ¥{金额} · {日期}」；三格 已退 / 净支出 / 可再退（`settlement ?? source.amount`）。
* 表单：退款金额（占位「本次最多可退 ¥x」/「正在获取额度…」）、到账日期（`source.occurredOn…今天`）、收款人（`MemberPicker`，默认本人）、
  到账账户（可选，未归档；未选时提示「未指定账户时，资金账户余额不变。」）、备注（≤ 200）、「保存退款」。
* 逻辑照 `RecoveryEditor.vue`：金额 > 0 两位小数；`requestId` 每次成功后换新；`DUPLICATE_RECOVERY_SUSPECTED` → 确认「疑似重复退款」→ `force`；
  `RECOVERY_LIMIT_EXCEEDED` / `VERSION_CONFLICT` → toast + 重拉结算；成功 toast「已登记退款 ¥x」+ `app.dataChanged()` + 清空金额备注。
* 已登记退款（n 笔）列表：金额、日期 · 收款人 · 账户 · 备注（`recoveryOrigin == .linkedIncome` 加「· 历史关联」）；
  「撤销」（确认「撤销这笔退款？」→ `cancelRecovery`）/「解除关联」（确认 → `unlinkRecovery`）；成功后重拉结算。
* 提交 / 操作中禁止关闭（`interactiveDismissDisabled`）；关闭按钮 → `app.sheets.dismiss()`。

## ReceivableEditorSheet（`init(context: ReceivableEditorContext)`）

* 模式决定标题：mark「标记代垫 / 标记待报销」、receipt「登记代垫收回 / 登记报销到账」、edit「调整代垫约定 / 调整报销约定」
  （`kind` 来自 `context.mode` 或 `receivable.kind == "ADVANCE"`）。
* 头部副文案：mark「原支出：…」；其余「{counterparty} · 约定 ¥x」（receipt 加「 · 待收 ¥y」）。
* mark：类型切换（报销 / 代垫）、「代垫对象 / 报销对象」（占位「向谁垫付，例如：朋友小王」/「例如：公司 / 单位名称」）、
  「代垫金额 / 约定报销金额」（edit 的占位含已收与可调范围）、预计到账日（可选）、备注（可选）、说明文案、
  「标记代垫 / 标记待报销」→ `EntryService`… 用 `SettlementService.markReceivable(MarkReceivableRequest(…))`。
* receipt：到账金额（占位「本次最多可登记 ¥x」）、到账日期（`receivable.source.occurredOn…今天`）、收款人（默认本人）、到账账户（可选）、备注。
* edit：对象、金额必填。
* 校验与 `DUPLICATE_RECOVERY_SUSPECTED` 处理照 `ReceivableEditor.vue`；成功 → toast + 回调 `onSaved?()` + 关闭
  （根级呈现：`app.sheets.dismiss()`；嵌套呈现：由父视图传入的 `onSaved` 后自行关闭——提供一个可选参数 `var onSaved: (() -> Void)? = nil`，
  关闭方式：若 `app.sheets.current` 是 `.receivableEditor` 且与 `context` 相等则 `app.sheets.dismiss()`，否则用 `@Environment(\.dismiss)`）。

## TrashView（`Route.trash`）

* `.navigationTitle("回收站")`；副标题「误删的账目可随时恢复。」；筛选（类型 / 收付款人 / 删除人，`Picker(.menu)`）；
  「共 N 笔已删除的账目」+「清空回收站」；列表行（图标、分类 + 特殊回款 chip、日期 时刻 · 备注或「无备注」、
  「{付款人} · {删除人}删除于 {时间}」、金额）；「查看更多」游标分页（`EntryService.trash(TrashQuery(…))`，20 条）。
* 点击行 → `EntryService.trashEntry(id:)` → 本地 Sheet 详情（Hero、字段、`EntryHistoryView`、「彻底删除」「恢复这笔账」）。
* 恢复（照 `TrashView.vue` 的 `restore`）：确认文案区分普通 / 特殊回款；特殊回款 = `settlement(entryID: sourceEntryId)` →
  `restoreRecovery(recoveryID:recoveryVersion:sourceVersion:)`；普通 = `restoreEntry(id:version:requestId:force:)`，
  `DUPLICATE_SUSPECTED` → 确认「已有相似账目」→ 同一 `requestId` + `force: true` 重试（按账目缓存 `{version, requestId, force}`）；
  成功后按 `currentState` 提示并 `app.dataChanged()`；409（非 `OPERATION_BUSY`）清缓存、关详情、重载。
* 彻底删除（确认「彻底删除？不可恢复」）→ `purgeEntry`；清空（确认「清空回收站？」）→ `emptyTrash`；成功 toast 含跳过笔数。
* 空态「回收站是空的 / 删除的账目会在这里等你恢复。」；错误态可重载。

## 自检

1. `python -I tools/check_swift.py --only Features/Ledger`、`--only Features/Trash`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`EntryDetailSheet`、`RecoveryEditorSheet`、`ReceivableEditorSheet`、`TrashView` 为 0。
3. 逐条核对 `03 §3.3`；文案逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
