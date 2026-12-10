# 任务 A3 · 服务层（接口调用）+ 功能开关 + 埋点

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，逐个核对请求方法 / 路径 / 请求体 / 响应）：
`D:\workspace\idea\jizhang\frontend\src\lib\{ledgerApi,settlementApi,statementApi,trendsApi,goalsApi,netWorthApi,chatApi,usage}.ts`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/01b-CONTRACT-CORE.md` §3（全文——这是你的规格）、§2.2（`APIClient` 的签名）
3. `docs/01a-CONTRACT-MODELS.md`（浏览一遍，知道有哪些 DTO / 请求体类型）
4. 上面列出的 Web `lib/*Api.ts`（每个方法都对应其中一行，请求形状以它为准）

## 目标

实现 `FamilyBills/Core/Services/` 下 17 个文件——把 Web 端所有接口调用原样搬成 Swift：

`Services.swift`（聚合器）、`AuthService.swift`、`EntryService.swift`、`AccountService.swift`、
`SettlementService.swift`、`StatementService.swift`、`StatisticsService.swift`、`RecurringService.swift`、
`SavingsService.swift`、`WeightService.swift`、`BudgetService.swift`、`BackupService.swift`、`TokenService.swift`、
`ChatService.swift`、`AdminService.swift`、`FeaturesStore.swift`、`UsageTracker.swift`。

## 你负责的文件

仅上述 17 个文件（`FamilyBills/Core/Services/` 已存在且为空）。不要创建其它文件。
`EntryListQuery` / `TrashQuery` / `EntryExportFormat` 写在 `EntryService.swift`，`StatisticsQuery` 写在 `StatisticsService.swift`。

## 实现要点

* 每个 Service：
  ```swift
  import Foundation

  @MainActor
  final class EntryService {
      private let api: APIClient
      init(api: APIClient) { self.api = api }

      func entry(id: Int) async throws -> Entry {
          try await api.request(.get, "entries/\(id)")
      }
  }
  ```
  方法名、参数标签、返回类型**逐字按 `01b §3`**。路径参数用字符串插值；查询参数用 `APIClient.Query`（`nil` / 空串会被丢弃）。
* 无响应体的写接口用 `api.requestEmpty`；有响应体的用 `api.request`。响应体类型以 `01b §3` 表格为准。
* 需要生成 `requestId` 的只有 `AdminService` 不需要——**Service 一律不生成 requestId**，由调用方放进请求体。
* 特别注意：
  * `EntryService.batchDelete` 的 body 是**数组**（`try api.encode(items)`）；
  * `EntryService.export`：query 去掉 `sort / page / size`，追加 `format`；用 `api.download`；
  * `EntryService.attachmentContent` / `ChatService.attachmentContent` 用 `api.data`；
  * `EntryService.recognize` 超时 60 秒；body 用一个私有 `Encodable` 结构体 `{ imageBase64: String }`；
  * `AccountService.reconcile` 的 body：`{ "currentBalance": Double }`（**数字**，`Double(text) ?? 0`）；
  * `SettlementService.receivables` 的 `overdue` → `"true"` / `"false"`；
  * `StatisticsService.review` 在 `regenerate` 时追加 `regenerate=true`；
  * `StatisticsService.categoryTrends` 解码 `CategoryTrends` 后返回 `.categories ?? []`；
  * `BackupService.importBackup(json:)`：把传入的 `Data` **原样**作为 body（不要重新编码）；
  * `ChatService` 所有方法带 `chatUser: user`（`attachmentConfig` 除外）；`uploadAttachment` 用 `api.upload(…, fileField: "file",
    formFields: ["uploadId": uploadID], chatUser: user, progress: progress)`；
  * `AdminService.automationTasks`：解码 `AutomationTasksResponse`，转成按 `task` 排序的 `[AutomationTask]`；
  * `AdminService.featureUsage`：直接解码 `[FeatureUsageRow].self`。
* 私有的请求体结构体（如 `imageBase64`）写在所在文件内，命名 `XxxBody`，不要放进 Models。
* `FeaturesStore`：60 秒时间缓存 + 在途任务合并（`@ObservationIgnored private var inFlight: Task<Features, Error>?`）；
  成功后 `current = value`；`invalidate()` 清空 `current` 与时间戳。
* `UsageTracker`：本地按「功能 → 日期（`LedgerDate.today()`）」去重，键 `ledger.usageReported`，值 `[String: String]`
  （用 `KeyValueStore`）；上报 `api.requestEmpty(.post, "usage", body: …)`，失败静默（`Task { try? await … }`）。

## 自检

1. `python -I tools/check_swift.py --only Core/Services`：`ERROR 0`。
2. `check_swift.py` 输出的 `[MISS] 成员未声明：XxxService.yyy` 为 **0**（Services 分组的类型全部已声明）。
3. 逐条对照 `01b §3` 的表格：每个 Service 的方法数量、HTTP 方法、路径字符串拼写（`auth/login`、`entries/{id}/attachments`、
   `statistics/category-trends`、`budget/yearly`、`contributions/{cid}?goalId=`…）。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
