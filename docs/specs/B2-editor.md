# 任务 B2 · 记账编辑器（支出 / 收入 / 转账 + 模板 + 截图识别 + 离线入队 + 连续记账）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\components\EntryEditor.vue`（全文 737 行）、
`lib\quickEntry.ts`（数据层已由 A5 实现，你只做 UI）、`lib\{arithmetic,quickTags,imageCompress}.ts`、`stores\ui.ts`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.1**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §3–§4（`EditorMode`、`AppSheet`、`SheetCoordinator`、`EditorState`、`AppModel`）
5. `docs/01b-CONTRACT-CORE.md` §1.1、§1.4、§1.6–§1.7、§1.10、§3.2–§3.3、§4.3–§4.4（`OfflineQueue`、`QuickEntryStore`、`UsageTracker`）
6. `docs/01a-CONTRACT-MODELS.md` §3、§5（`Entry`、`EntryInput`、`TransferInput`、`RecognizedItem`、`AccountOption`）
7. `EntryEditor.vue` 全文
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`；`FamilyBills/Features/Ledger/ReceivableEditorSheet.swift`
   （由 B3 实现，签名 `ReceivableEditorSheet(context: ReceivableEditorContext)`——你只按名引用，不要创建）

## 目标

根级 Sheet `EntryEditorSheet(mode: EditorMode)`——「随手记是第一场景」：打开即聚焦金额，金额 → 分类 → 付款人 → 保存。

## 你负责的文件（`FamilyBills/Features/Editor/`，只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `EntryEditorSheet.swift` | `EntryEditorSheet`（Sheet 外壳、导航栏、底部保存栏、确认弹层、嵌套 Sheet） |
| `EntryEditorModel.swift` | `EntryEditorModel`（全部表单状态与保存逻辑）、`EditorFormType`、`MarkAfterSave` |
| `EditorComponents.swift` | `TypeSwitchView`、`CategoryGridView`、`TemplateChipsRow`、`QuickTagRow`、`DetailsDisclosure`、`AmountInputView`（均为 `internal`，仅本目录使用） |
| `TemplateManagerSheet.swift` | `TemplateManagerSheet`（常用组合管理） |
| `RecognitionController.swift` | `RecognitionController`（压缩 → base64 → 识别 → 回填） |
| `ImageSources.swift` | `PhotoPickerButton`、`CameraPicker`（`UIImagePickerController` 包装）、`PasteboardReader` |
| `RecognizedItemsSheet.swift` | `RecognizedItemsSheet`（多笔识别结果选择） |

## 表单与模式

```swift
enum EditorFormType: Hashable, Sendable { case expense, income, transfer }
enum MarkAfterSave: String, Hashable, Sendable { case reimbursement = "REIMBURSEMENT", advance = "ADVANCE" }
```

* `EntryEditorModel.init(mode: EditorMode, app: AppModel)` 完成初始填充（规则见 `03 §3.1`）并设置
  `app.editor.ownerUserID = app.session.user?.id`。编辑 / 复制 / 转账态自动展开详情；新建收起。
* 状态：`type`、`amount`、`categoryID`、`memberID`、`beneficiary`（默认 `"HOME"`）、`accountID: Int?`、`outAccountID` / `inAccountID`（0 = 未选）、
  `feeAmount`、`occurredOn`（今天）、`occurredTime`（`LedgerDate.nowTime()`，HH:mm）、`note`、`discountAmount`、`version`、`force: Bool?`、
  `requestId`（新建 / 复制 / 新建转账时生成；`UUID().uuidString.lowercased()`；保存后重新生成）、
  `accounts: [AccountOption]`、`detailsOpen`、`categoryLoading`、`isSaving`、`formError`、`isConflict`、`savedOnce`、`savedFlash: String?`、
  `markAfterSave: MarkAfterSave?`、`recognizedItems: [RecognizedItem]?`、`isRecognizing`、`templateRevision`、
  `successTick` / `errorTick` / `selectionTick`；`private(set) var recognizedImage: Data?`、`private var originalSignature: String`。
* 计算属性：`isTransfer`、`isEditing`、`title`（「记下这一笔」/「编辑这一笔」/「再记一笔」/「记一笔转账」/「编辑转账」）、`isDirty`
  （`signature() != originalSignature`）、`categoryList`（`app.session.categories(of:)`）、`selectableAccounts`（未归档 + 当前编辑中的账户）、
  `activeAccountCount`、`quickTags`、`templates`（仅新建：`app.quickEntry.recentTemplates()` 过滤当前类型 + 分类仍存在）、
  `managedTemplates`、`detailSummaryChips`、`detailsVisible`、`saveButtonTitle`、`fieldHint`（底部说明文案）。
* 方法：`changeType(_:)`、`loadCategories(_:)`、`loadAccounts(_:)`、`save(_:)`、`requestClose()`（脏则弹确认）、`confirmDiscard()`、
  `reloadLatest(_:)`、`applyTemplate(_:)`、`togglePinTemplate(_:)`、`removeTemplate(_:)`、`applyQuickTag(_:)`、
  `recognize(image: Data, app:)`、`applyRecognized(_:)`、`normalizeFee()`。

## 保存流程（严格照 `EntryEditor.vue` 的 `save` / `submit` / `saveTransfer`）

1. 先用 `ArithmeticEvaluator.evaluate(amount)` 折算算式；再校验金额、优惠券（仅支出）、日期（`1900-01-01…今天`）；时刻归一为 `HH:mm:ss`。
2. 转账：校验账户（新建需 ≥ 2 个未归档账户、转出 / 转入必选且不同）→ `TransferInput` → `createTransfer` / `updateTransfer`
   → 关闭 Sheet、`app.dataChanged()`、toast「转账已记录 / 转账已更新」、`usage.track(.transferCreate)`（新建）。
   新建遇 `APIError.isNetworkError` → `app.offlineQueue.enqueue(QueuedWrite(kind: .transfer, …, path: "/transfers", body: <提交的原始 Data>, …))`
   → 关闭 Sheet、toast「已暂存，联网后自动同步」、`usage.track(.offlineEnqueue)`。
3. 收支：构造 `EntryInput`（`discountAmount` 仅支出且填了才带，否则 `nil`；编辑带 `version` 不带 `requestId`）→
   **先 `app.api.encode(input)` 得到 `bodyData`，再用同样的 `bodyData` 发请求**（`app.api.request(.post / .put, …, body: bodyData)` 解码为 `Entry`）。
4. `DUPLICATE_SUSPECTED`：`error.existing`（最多 2 条：`日期 · 分类 ¥金额 · 付款人`）→ `confirmationDialog`
   「这笔好像记过了」/「…确认是两笔独立的消费吗？」→「仍要记录」→ `force = true` 重新提交；「再看看」取消。
5. `EDIT_CONFLICT`：`formError` + `isConflict = true` →「加载最新版本」→ 确认「加载最新账目？/ 加载最新转账？」→ 重新拉取并填充。
6. 新建遇网络错误 → 入队（`kind: .entry`，同上），提示「已暂存，联网后自动同步」；若有识别图 → 提示
   「已暂存；票据图无法随离线队列同步，请联网后手动补传」并清空识别图；清 `markAfterSave`；表单复位到连续记账态。
7. 编辑成功 → 关闭 Sheet、`app.dataChanged()`、toast「账目已更新」；识别图上传到该账目。
8. 新建成功（连续记账）：
   * `app.quickEntry.bumpCategory` + `pushRecent`；`usage.track(.entryCreate)`；
   * 识别图 → `uploadAttachment(entryID:fileData:fileName: "票据.jpg", mimeType: "image/jpeg")`（成功 toast「识别图已自动附到这笔账目」，
     失败「票据自动附上失败，可在账单详情手动补传」）；
   * `app.dataChanged(saved)`；`[saved.anomalyNotice, saved.budgetNotice].compactMap { $0 }` 用「；」拼接 toast；
     `app.session.family?.fresh == true` → `Task { try? await app.session.refresh() }`；
   * `markAfterSave` 非空 → 以本地 Sheet 呈现 `ReceivableEditorSheet(context: ReceivableEditorContext(mode: .mark(kind:), source: …, receivable: nil))`；
   * `savedOnce = true`、`savedFlash = "已保存 ¥…"`（1.8 秒后清空）；清金额 / 备注 / 优惠券；保留类型 / 分类 / 付款人；日期时刻回到现在；
     重新生成 `requestId`；`originalSignature` 更新（`isDirty` 复位为 false）；重新聚焦金额。

## Sheet 外壳（`EntryEditorSheet`）

* `@State private var model: EntryEditorModel`；`init(mode: EditorMode)` 里不能访问环境——用
  `@Environment(AppModel.self) private var app` + `@State private var mode: EditorMode` + `@State private var model: EntryEditorModel?`，
  `task` 首次出现时创建 model（已创建则跳过）；`model == nil` 时显示 `ProgressView()`。
* `.presentationDetents([.large])`、`.presentationDragIndicator(.visible)`、
  `.interactiveDismissDisabled(model.isDirty || model.isSaving)`。
* 同步到共享状态：`.onChange(of: model.isDirty, initial: true) { _, v in app.editor.isDirty = v }`，`isSaving` 同理。
* 打开时若 `app.editor.pendingScreenshot != nil` 且非转账形态 → 取走并立即 `recognize(image:)`。
* 导航栏：标题（`model.title`）+「已保存 ¥x，继续记下一笔」闪现文案；trailing「关闭」（保存中禁用）→ `model.requestClose()`；
  leading「取消 / 完成」（`savedOnce` 时为「完成」）。
* 底部保存栏（`safeAreaInset(edge: .bottom)`）：`Button(model.saveButtonTitle)`（`.buttonStyle(.glassProminent)`）；保存中显示 `ProgressView` 并禁用；
  非转账且没有任何可选分类时禁用（同 Web 端）。
* 内容（`ScrollView` + `VStack`，间距 14，横向 16）：
  1. `TypeSwitchView`：支出 / 收入 / 转账 三段（图标 `arrow.up.right` / `arrow.down.left` / `arrow.left.right`），`.pickerStyle(.segmented)`；
     编辑转账时禁止切回收支，编辑账目时禁止切到转账；切换触发 `.sensoryFeedback(.selection, trigger: model.type)`。
  2. 识别行（非编辑转账）：`PhotoPickerButton`「识别截图」、`CameraPicker`「拍照」、`PasteboardReader`「粘贴识别」；
     识别中显示「AI 识别中…约 5~15 秒」。
  3. `TemplateChipsRow`（仅新建且有模板）：胶囊（置顶显示 `pin.fill`）+「管理」→ `TemplateManagerSheet`。
  4. `AmountInputView`：标题（支出金额 / 收入金额 / 转账金额）+ `¥` + 大号输入框（`@FocusState` 自动聚焦，`decimalPad`）。
  5. `CategoryGridView`（非转账）：当前类型的分类，5 列自适应（大字号 3 列），选中描边；点击触发 selection 触觉。
  6. 转账行：转出账户 / 转入账户（`AccountPicker`，`includeArchivedIDs` 含编辑中的账户）、手续费（选填）、经手人（`MemberPicker`）。
  7. 收支行：支出人 / 收款人（`MemberPicker`）。
  8. `DetailsDisclosure`（非转账且非编辑）：标题「详情 · 归属 / 账户 / 时间」，收起时显示摘要 chips。
  9. 详情（`detailsVisible`）：资金账户（有账户时）、归属（支出：`Beneficiary.options` 分段胶囊）、记完标记（新建支出：「待报销 / 代垫」）、
     发生日期（`DateField`，范围 `1900-01-01…今天`）、发生时刻（`TimeField`）。
  10. 优惠券（支出，选填）、备注（多行 `TextField(axis: .vertical)`，≤ 200 字，计数「n / 200」；`QuickTagRow` 仅支出）。
  11. 底部说明 `model.fieldHint`；错误框（`formError`，冲突时附「加载最新版本」）。
* 确认弹层（`confirmationDialog`）：离开记账（脏）「当前填写的内容还没有保存。」→「放弃填写」/「继续填写」；
  疑似重复；加载最新版本；离开前保存中不允许关闭。

## 截图识别（`RecognitionController`）

* `recognize(image: Data, app:, model:)`：`ImageCompression.compress`（nil 回退原图）→ `ImageCompression.base64` →
  `EntryService.recognize(imageBase64:)` → `items` 为空 → toast「这张截图里没有识别出账目」；
  1 笔 → `applyRecognized` + toast「已识别填入，请核对后保存」（编辑态：「已回填表单，保存后票据会自动附上」）；
  多笔 → 回填第一笔并以本地 Sheet 展示 `RecognizedItemsSheet`（点条目回填）；成功 `usage.track(.entryRecognize)`；
  保存 `model.recognizedImage = 压缩后的图`。失败 toast。
* `applyRecognized`：空值保留表单默认；`type == .income` → 切收入并把归属重置 `HOME`；时刻截到分钟；优惠券 `nil` → 空串。

## 模板管理（`TemplateManagerSheet`）

标题「常用组合（支出 / 收入）」；说明「置顶的组合常驻最前，不会被新记账挤掉；点条目可直接填入表单。」；每行：分类图标、分类名（置顶标签「已置顶」）、
备注（无 →「无备注」）、金额；尾部「置顶 / 取消置顶」「删除」；空态「当前类型还没有保存的常用组合，记一笔后会自动出现在这里。」

## 自检

1. `python -I tools/check_swift.py --only Features/Editor`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`EntryEditorSheet` 为 0。
3. 逐条核对 `03 §3.1`；文案与 `EntryEditor.vue` 逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
