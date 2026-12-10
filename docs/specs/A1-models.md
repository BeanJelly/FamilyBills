# 任务 A1 · 数据模型（DTO）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考）：`D:\workspace\idea\jizhang\frontend\src`

## 必读（按顺序，读完再动手）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/01a-CONTRACT-MODELS.md`（全文——这就是要落地的代码）
3. `docs/01-ARCHITECTURE.md` §1–§4（技术基线、Swift 6 规则、后端约定）

## 目标

把 `docs/01a-CONTRACT-MODELS.md` 的 **14 个代码块原样落成 14 个 Swift 文件**（`FamilyBills/Core/Models/`）：
`BaseEnums.swift`、`AuthModels.swift`、`EntryModels.swift`、`StatisticsModels.swift`、`AccountModels.swift`、
`SettlementModels.swift`、`StatementModels.swift`、`BudgetModels.swift`、`RecurringModels.swift`、
`SavingsModels.swift`、`WeightModels.swift`、`ChatModels.swift`、`InsightModels.swift`、`AdminModels.swift`。

全项目其它 20 多个任务都按这份契约并行开发——**类型名、属性名、类型、可选性一个字符都不能改**。

## 你负责的文件（只能创建这些）

`FamilyBills/Core/Models/` 下上述 14 个文件。不要创建其它文件。

## 具体要求

1. 每个文件顶部 `import Foundation`，其后一行注释 `// 任务 A1 · 对应契约 docs/01a-CONTRACT-MODELS.md §<编号>`。
2. 代码块里的注释、空行、`extension`、`MARK` 原样保留；代码块顺序即文件内容。
3. 文档里引用了两个由其它任务提供的符号，你**不要实现**，保持引用即可：
   * `LedgerDate.timeLabel(_:)`（`Entry` / `TrashEntry` 的 `timeText` 用到）
   * 无其它跨任务符号。
4. 落完每个文件后，逐个 `struct` / `enum` 与文档核对：协议列表（`Codable` / `Encodable`）、`Hashable`、`Sendable`、
   `Identifiable`、属性的类型与可选性。特别检查：
   * 响应 DTO 一律 `Codable`（文档已是），请求体一律 `Encodable`；
   * `var fresh: Bool?`（`Family`）保持 `var`；`FamilyRenameRequest` 等 `var` 成员的 `struct` 保持成员名；
   * `BusinessKind` 的 `extension BusinessKind: Codable` 两段实现完整；
   * 计算属性（`id` / `noteText` / `timeText` / `beneficiaryKey` / `isSpecial` / `label` 等）原样保留。
5. 允许你在发现文档笔误（不可能编译的写法）时做**最小修正**，但必须在汇报的「契约偏差」里逐条列出。

## 自检（完成前必须执行）

1. 仓库根目录运行：`python -I tools/check_swift.py --only Core/Models`
   要求：`ERROR 0`；输出中 `[MISS]` 且分组为 `Models` 的条目为 **0**。
2. `Glob FamilyBills/Core/Models/*.swift` 恰好 14 个文件。
3. 通读每个文件一遍，确认没有截断、括号配对。

## 汇报

按 `docs/04-WORKER-RULES.md` §5 的格式汇报（文件清单 + 行数、契约偏差、自检结果）。
