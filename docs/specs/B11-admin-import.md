# 任务 B11 · 系统管理（管理员）+ 导入账单（CSV）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：`D:\workspace\idea\jizhang\frontend\src\views\settings\{SystemSettingsView,ImportView}.vue`、
`lib\importParse.ts`（解析已由 A5 实现为 `CSVImportParser`，你只做流程与 UI）

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.10**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Route`、`AppModel`）
5. `docs/01b-CONTRACT-CORE.md` §1.9、§3.2、§3.8、§3.10、§4.1（`CSVImportParser`、`EntryService`、`AdminService`、`FeaturesStore`、`SessionStore`）
6. `docs/01a-CONTRACT-MODELS.md` §3、§14（`Entry`、`EntryInput`、`Category`、`AdminSettings`、`UsageOverview`、`AutomationTask`、`FeatureUsageRow`）
7. 上面列出的 Web 源
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

「系统管理」页（仅管理员）与「导入账单」页（微信 / 支付宝 / 随手记·钱迹 / 本站导出 CSV）。

## 你负责的文件（只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Admin/SystemSettingsView.swift` | `SystemSettingsView` + `SystemSettingsModel` |
| `FamilyBills/Features/Import/ImportView.swift` | `ImportView` + `ImportModel` + `ImportProgress` |

## 系统管理 `SystemSettingsView`（`SystemSettingsView.vue`）

* `.navigationTitle("系统管理")`；`task`：`load()`（设置）+ `overview()` + `automationTasks()` + `featureUsage()`（后三者失败不影响其它面板）。
* 错误：`loadError` + 重试；`ADMIN_REQUIRED` → `AsyncStateView(kind: .error, title: "没有管理员权限", message: "系统管理仅对管理员账号开放。")`。
* 面板（`List(.insetGrouped)` 的 `Section`）：
  1. **运行时开关**：开放注册 / 周报推送 / 到期提醒 / 自动化推送总闸（`Toggle` + 各自说明小字）；家庭人数上限（2–100，数字键盘）；
     校验「家庭人数上限须为 2–100 的整数」；「保存设置」→ `admin.updateSettings` → `app.features.invalidate()` → toast「系统设置已保存」。
  2. **注册邀请码**：当前邀请码（等宽、字距）或「未设置——注册不要求邀请码」；「重新生成 / 生成邀请码」→ `generateInviteCode` → `app.features.invalidate()` → toast
     「已生成新邀请码，旧码同时作废」；「清除」→ `clearInviteCode` → toast「邀请码已清除，注册不再需要邀请码」。
  3. **用量总览**（两列 / 四列网格）：家庭 / 用户 / 账目（近 30 天 +N）/ 聊天消息 / 附件存储（B / KB / MB / GB）/ 推送订阅 / 对账单 / 识别额度（N 次/户；窗口已用 N）。
  4. **每日备份**：`backupLastDailyAt`（「最近一次成功：…（断档超 26 小时会推送告警）」或「还没有心跳记录——今日 03:30 首次备份成功后出现。」）；
     恢复演练：解析 `restoreDrillLast`（JSON 字符串 → `RestoreDrill`）→「上次成功（yyyyMMdd，N 条）」/「上次失败：…」/「还没有演练记录（周日 04:35 首跑）」。
  5. **自动化任务**：每行 label +「立即运行 / 运行中…」→ `runAutomationTask` → toast「已触发（结果看服务日志 / 推送）」；空「任务清单加载中或不可用。」
  6. **功能使用度**：表（功能（中文映射，照 `featureUsageLabel`）/ 月份 / 活跃天），最多 14 行；空「暂无数据——使用各功能后逐月积累。」

## 导入账单 `ImportView`（`ImportView.vue`）

* `.navigationTitle("导入账单")`；四步状态机 `step: pick / preview / importing / done`。
* **pick**：说明（把微信 / 支付宝 / 随手记 / 钱迹的导出 CSV 选进来；文件在本机解析）+「选择 CSV 文件」→ `.fileImporter(isPresented:allowedContentTypes: [.commaSeparatedText, .plainText, .data], allowsMultipleSelection: false)`；
  取到 `URL` 后 `startAccessingSecurityScopedResource()` → 读 `Data` → 停止访问 → `CSVImportParser.decodeText` → `CSVImportParser.parse`；
  识别不出 toast「无法识别这份 CSV：请确认是微信/支付宝/随手记/钱迹导出，或本站导出的账单文件」；无记录 toast「文件里没有可导入的记录」；
  说明「中性资金流转（零钱通、余额宝转入等）会自动跳过；分类按名称自动匹配，匹配不到归入「其他」，导入后可再编辑。」
* **preview**：文件行（格式名：小家账本导出 / 微信支付账单 / 支付宝账单 / 随手记 / 钱迹导出 · 文件名 · 共 N 行，可导入 M 条，跳过 K 条，净额 ¥x）；
  前 50 条预览（日期 / 类型 / 金额 / 映射分类 / 账户）；「换个文件」；「导入 N 条」→ 确认「导入 N 条？/ 将按预览的映射写入账本（付款人默认你自己，可导入后再编辑）。重复导入同一文件不会产生重复账目。」
  * 映射：分类（精确 → 包含 → 「其他 / 其它」→ 首个分类）；账户（精确 → 包含 → 不指定）；成员（按昵称精确匹配，否则当前用户）。
  预览阶段加载 `accounts.options()`（失败按空）。
* **importing**：进度「正在导入 x / N · 已跳过疑似重复 k」+ 进度条；串行逐行 `entries.create(EntryInput(type:, amount:, categoryId:, memberId:,
  occurredOn:, occurredTime: row.occurredTime?.prefix(8) → String, note: String(row.note.prefix(200)), accountId:, requestId: CSVImportParser.stableRequestID(row:familySalt:occurrence:),
  force: true))`；`requestId` 的出现序号按「行内容键」计数（照 Web 的 `occurrenceOf`）；`familySalt = String(familyId)`；
  `DUPLICATE_SUSPECTED` → 计入 duplicated；其它失败计入 `failures`（行号 · 备注或金额 · 原因，最多展示 20 条）；页面离开时置 `aborted`。
* **done**：「导入完成：成功 N 条，跳过疑似重复 k 条，失败 j 条」+ 失败明细 + 说明「（多为分类缺失或日期非法，可修正源文件后重新导入——已成功的不会重复）」；
  「再导一份」「去账单看看」（`app.router.goLedger()` + `popToRoot(.settings)`）。成功 > 0 → `app.usage.track(.csvImport)`；`app.session.invalidateBudget()` + `app.dataChanged()`。

## 自检

1. `python -I tools/check_swift.py --only Features/Admin`、`Features/Import`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`SystemSettingsView`、`ImportView` 为 0。
3. 逐条核对 `03 §3.10` 的导入 / 系统管理条目；文案逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
