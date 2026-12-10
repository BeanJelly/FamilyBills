# 01b · 契约：Core（工具 / 网络 / 服务 / 仓库）

> 任务 **A2**（网络 + 基础工具）、**A3**（服务层）、**A5**（仓库 + 业务工具）按本文实现；其它任务只读、按名调用。
> 所有签名（名称、参数标签、返回类型）必须**逐字一致**——视图层是按这份契约并行开发的。

---

## 1. Utilities（纯函数）

### 1.1 `Money.swift`【A2】

```swift
import Foundation

/// 金额格式化与校验（口径与 Web 端 lib/format.ts 一致）
enum Money {
    static let maxText = "99999999.99"

    /// "1,234.56"（千分位 + 固定 2 位小数，负数为 "-1,234.56"）
    static func format(_ value: Decimal, digits: Int = 2) -> String
    /// 负号（U+2212 "−"）置于 ¥ 前："¥1,234.56" / "−¥1,234.56"
    static func signed(_ value: Decimal, digits: Int = 2) -> String
    /// 无千分位、固定 2 位："1234.56"（接口请求与本地存储用）
    static func plain(_ value: Decimal, digits: Int = 2) -> String
    /// 紧凑展示：整数去掉 ".00"（"1234" / "12.5"）
    static func compact(_ value: Decimal) -> String
    /// 合法记账金额：^\d{1,8}(\.\d{1,2})?$ 且 0 < x ≤ 99,999,999.99
    static func isValidAmount(_ text: String) -> Bool
    /// 合法十进制文本（允许 0 与负号，最多两位小数；用于期初余额 / 对账 / 区间筛选）
    static func isDecimalText(_ text: String) -> Bool
    static func parse(_ text: String) -> Decimal?
    /// value < 0 → "−"，否则 ""
    static func minusSign(_ value: Decimal) -> String
}

extension Decimal {
    var doubleValue: Double { get }
    var intValue: Int { get }
    func rounded(toPlaces places: Int = 2) -> Decimal
    var absolute: Decimal { get }
}
```

实现要求：`format` 先按 `digits` 做 **plain 舍入**（`NSDecimalRound`，`.plain`），再手动补小数位并插入千分位；
**不要**用 `Decimal(Double)` 构造（会出现 `3.1400000000000001` 一类尾数），`doubleValue` 用 `NSDecimalNumber(decimal:)`。

### 1.2 `LedgerDate.swift`【A2】

```swift
import Foundation

/// 账本日期工具：业务上的「今天 / 本月」一律按 Asia/Shanghai；日期 = "yyyy-MM-dd"，时刻 = "HH:mm[:ss]"
enum LedgerDate {
    static let shanghai: TimeZone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 28_800) ?? .current

    static func today() -> String                          // "2026-12-10"
    static func nowTime() -> String                        // "HH:mm"
    static func currentMonth() -> String                   // "2026-12"
    static func currentYear() -> Int
    static func monthRange(_ month: String) -> (start: String, end: String)
    static func shiftMonth(_ month: String, _ offset: Int) -> String
    static func shiftDays(_ day: String, _ offset: Int) -> String
    static func daysInMonth(_ month: String) -> Int
    static func year(of month: String) -> Int              // "2026-12" → 2026
    static func monthNumber(of month: String) -> Int       // "2026-12" → 12
    static func isValidMonth(_ value: String) -> Bool      // ^\d{4}-(0[1-9]|1[0-2])$ 且 ≥ 1900-01
    static func isValidDate(_ value: String) -> Bool       // ^\d{4}-\d{2}-\d{2}$ 且真实存在的日期
    static func dayLabel(_ date: String) -> String         // 今天 → "今天"；否则 "12月10日 周三"
    static func weekdayLabel(_ date: String) -> String     // "周一" … "周日"
    static func monthLabel(_ month: String) -> String      // "2026 年 12 月"
    static func timeLabel(_ value: String?) -> String      // "HH:mm:ss" → "HH:mm"；nil / 空 → ""
    static func normalizeTime(_ value: String) -> String   // "HH:mm" → "HH:mm:ss"
    static func clockTime(_ date: Date) -> String          // 设备本地时区 "HH:mm"
    static func timestamp(_ date: Date) -> String          // 设备本地时区 "2026/11/16 09:12:33"

    /// 宽容解析接口时间戳（见下）
    static func parse(_ value: String) -> Date?
    /// Date → "yyyy-MM-dd"（按 Asia/Shanghai 的年月日；DatePicker 用）
    static func string(from date: Date) -> String
}
```

`parse` 必须接受：`2026-11-16T09:12:33.123456+08:00`（小数秒 0–9 位）、`…Z`、`…+08:00`、
`2026-11-16T09:12:33`（无时区 → 按 Asia/Shanghai）、`2026-11-16`（仅日期 → 当天 00:00 Asia/Shanghai）。
**手工拆分字符串 + `DateComponents` + `Calendar` 实现**（不要依赖 `ISO8601DateFormatter`，它对小数秒位数挑剔）。
本枚举不得持有 `static let` 的 `DateFormatter` / `Calendar`（非 `Sendable`）；需要时在函数内创建。

### 1.3 `KeyValueStore.swift`【A2】

```swift
import Foundation

/// 本地键值存储（UserDefaults + JSON），对应 Web 端 localStorage 的轻量键
@MainActor
enum KeyValueStore {
    static func save<T: Encodable>(_ value: T, key: String)
    static func load<T: Decodable>(_ type: T.Type, key: String) -> T?
    static func remove(key: String)
    /// 清除某前缀的全部键（登出时用）
    static func removeAll(withPrefix prefix: String)
}
```

### 1.4 `ArithmeticEvaluator.swift`【A5】 · 金额加减算式

```swift
enum ArithmeticEvaluator {
    /// "10+5" → "15.00"、"12.5-3-0.5" → "9.00"；不是算式或非法 → nil
    static func evaluate(_ input: String) -> String?
}
```

规则（同 `lib/arithmetic.ts`）：去空白后长度 ≥ 3 且第 2 位起含 `+`/`-`；整体匹配
`^\d{1,8}(\.\d{1,2})?([+-]\d{1,8}(\.\d{1,2})?)+$`；按运算符切分求和；合计须 > 0 且 ≤ 99,999,999.99；结果 `Money.plain`。

### 1.5 `RecurringMath.swift`【A5】 · 周期账单日历计算

```swift
enum RecurringStatus: String, Hashable, Sendable {
    case pending, active, completed, stopped

    var label: String      // 未开始 / 生效中 / 已完结 / 已停用
}

struct RecurringProgress: Hashable, Sendable {
    let totalPeriods: Int
    let paidPeriods: Int
    let remainingPeriods: Int
    let paidAmount: Decimal
    let remainingAmount: Decimal
    /// 0–100 整数
    let pct: Int
}

struct RecurringPlanEntry: Hashable, Sendable, Identifiable {
    let due: String
    let index: Int
    var id: Int { index }
}

struct RecurringPlan: Hashable, Sendable {
    let total: Int
    let paid: Int
    let upcoming: [RecurringPlanEntry]
    let truncated: Bool
}

enum RecurringMath {
    /// 严格晚于今天的下一期扣款日
    static func nextDue(_ item: Recurring, today: String = LedgerDate.today()) -> String
    static func status(_ item: Recurring, today: String = LedgerDate.today()) -> RecurringStatus
    /// 起始 + 截止齐全才可算
    static func progress(_ item: Recurring, today: String = LedgerDate.today()) -> RecurringProgress?
    static func remainingDuration(_ item: Recurring, remainingPeriods: Int) -> String
    static func plan(_ item: Recurring, today: String = LedgerDate.today()) -> RecurringPlan?
    /// 1 = 明天
    static func daysUntilNextDue(_ item: Recurring, today: String = LedgerDate.today()) -> Int
    /// "每月 5 日" / "每周一" / "每年 3 月 5 日" / "每 3 天"
    static func frequencyLabel(_ item: Recurring) -> String
}
```

逐函数移植 `lib/recurring.ts`（`nextRecurringDue` / `recurringStatus` / `recurringProgress` /
`remainingDuration` / `recurringPlan` / `daysUntilNextDue`），口径必须一致（含「已还期数」判定与 200 期截断）。
日期运算用 `LedgerDate.shiftDays` / `shiftMonth`，全部按 Asia/Shanghai 的年月日。

### 1.6 `Hashtags.swift`【A5】

```swift
struct NoteSegment: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable { case text, tag }
    let kind: Kind
    let value: String
    var id: String { "\(kind)-\(value)" }
}

enum Hashtags {
    /// `#` 或全角 `＃` 后跟 1–20 个非空白、非 # 字符
    static func segments(_ note: String) -> [NoteSegment]     // 无标签 → 单段全文
    static func tags(_ note: String) -> [String]              // 去重，保持出现顺序
}
```

### 1.7 `QuickTags.swift`【A5】

```swift
enum QuickTags {
    /// 分类名 → 高频备注胶囊（无则为空数组）
    static func tags(forCategory name: String) -> [String]
}
```

字典原样移植 `lib/quickTags.ts`（餐饮 / 买菜 / 购物 / 居住 / 交通 / 养娃 / 房贷车贷 / 娱乐 / 人情 / 医疗）。

### 1.8 `Beneficiary.swift`【A5】

```swift
struct BeneficiaryOption: Hashable, Sendable, Identifiable {
    let key: String
    let label: String
    var id: String { key }
}

/// 归属色调
enum BeneficiaryTone: Hashable, Sendable { case home, child, owner, partner }

enum Beneficiary {
    /// 家庭公共 + 各成员 + 孩子
    static func options(_ members: [Member]) -> [BeneficiaryOption]
    /// key → 展示名（空 / "HOME" → "家庭公共"；"CHILD" → "孩子"；"M:<id>" → 昵称，找不到 → "家庭公共"）
    static func label(_ key: String?, members: [Member]) -> String
    /// 公共 = 主色；成员按在 members 中的下标：0 → owner（金），其余 → partner（玫）；孩子 = child
    static func tone(_ key: String?, members: [Member]) -> BeneficiaryTone
}
```

### 1.9 `CSVImportParser.swift`【A5】 · 账单 CSV 解析

```swift
/// 一行导入数据；type == nil 表示跳过
struct ImportRow: Hashable, Sendable, Identifiable {
    let line: Int
    let type: EntryType?
    let amount: String
    let occurredOn: String
    let occurredTime: String?
    let note: String
    let categoryName: String?
    let accountName: String?
    let memberName: String?
    let skipReason: String?
    var id: Int { line }
    var isSkipped: Bool { type == nil }
}

enum ImportFormat: String, Hashable, Sendable { case ledger, wechat, alipay, generic, unknown }

struct ImportParseResult: Hashable, Sendable {
    let format: ImportFormat
    let rows: [ImportRow]
    let totalLines: Int
    let skipped: Int
}

enum CSVImportParser {
    /// 编码自动识别：严格 UTF-8 优先，失败回退 GB18030
    static func decodeText(_ data: Data) -> String
    static func parse(_ text: String) -> ImportParseResult
    /// 内容哈希 + 出现序号派生的稳定 UUID（同文件重复导入在服务端命中幂等直接跳过）
    static func stableRequestID(row: ImportRow, familySalt: String, occurrence: Int) -> String
}
```

逐函数移植 `lib/importParse.ts`（`splitCsvLine` / `cleanAmount` / `detectFormat` / `findColumn` /
四种 `parseXxxRow` / `readCsvText` / `parseImportCsv` / `stableRequestId`）。
`stableRequestID` 用 `CryptoKit.SHA256`（同步函数）；`decodeText` 用
`CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))` 得到 GB18030 的 `String.Encoding`。

### 1.10 `ImageCompression.swift`【A5】

```swift
enum ImageCompression {
    /// 缩到宽 ≤ maxWidth（默认 1080）+ JPEG(0.7)；非图片或解码失败返回 nil（调用方回退原图）
    static func compress(_ data: Data, maxWidth: Int = 1080, quality: CGFloat = 0.7) -> Data?
    /// dataURI 之外的纯 base64（识别接口 JSON body 用）
    static func base64(_ data: Data) -> String
    static func isImage(_ data: Data) -> Bool
}
```

用 ImageIO（`CGImageSourceCreateWithData` → `CGImageSourceCreateThumbnailAtIndex`
（`kCGImageSourceThumbnailMaxPixelSize`）→ `CGImageDestination` JPEG），不要走 UIKit。

---

## 2. Networking

### 2.1 `APIError.swift`【A2】

```swift
import Foundation

/// 统一错误。status == 0 表示网络层错误 / 取消。
struct APIError: Error, Sendable, Hashable {
    let status: Int
    /// NETWORK_ERROR / CANCELLED 或服务端返回的 code
    let code: String
    let message: String
    /// DUPLICATE_SUSPECTED 时附带的相似账目
    let existing: [Entry]?

    var isNetworkError: Bool { status == 0 && code == "NETWORK_ERROR" }
    var isCancelled: Bool { code == "CANCELLED" }
    var isUnauthorized: Bool { status == 401 }

    static func network(writing: Bool) -> APIError
    static func cancelled() -> APIError

    /// 把任意错误转成可展示文案
    static func message(_ error: any Error) -> String
}
```

文案与 Web 端一致：
* 写请求网络失败：`暂时无法连接。填写内容已保留；请重试，或刷新账单确认是否已经保存。`
* 读请求网络失败：`暂时无法连接到账本，请检查网络后重试。`
* 取消：`请求已取消`；非 `APIError` 的其它错误：`操作失败，请稍后重试`。

### 2.2 `APIClient.swift`【A2】

```swift
import Foundation

enum HTTPMethod: String, Sendable {
    case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE"
}

/// 下载得到的文件（导出 / 备份 / 附件）
struct DownloadedFile: Sendable {
    let data: Data
    let fileName: String
    /// 写入临时目录并返回 URL（供 ShareLink、预览使用；同名覆盖）
    func writeToTemporaryDirectory() throws -> URL
}

@MainActor
final class APIClient {
    /// 查询参数：nil 与空字符串会被丢弃（同 Web 端 queryString）
    typealias Query = [String: String?]

    let session: URLSession
    var baseURL: URL
    /// 任何请求遇到 401 时在主线程调用
    var onUnauthorized: (() -> Void)?

    init(baseURL: URL)
    /// 末尾多余的 "/" 会被归一化
    convenience init(baseURLString: String)

    /// path 不含 "/api" 前缀，例如 "entries"、"entries/12/attachments"
    func url(for path: String, query: Query = [:], chatUser: Int? = nil) -> URL

    func request<T: Decodable>(_ method: HTTPMethod, _ path: String, query: Query = [:],
                               body: Data? = nil, chatUser: Int? = nil,
                               timeout: TimeInterval = 20) async throws -> T
    /// 用于无响应体（204 / 空）的写接口；有 JSON 体也视为成功
    func requestEmpty(_ method: HTTPMethod, _ path: String, query: Query = [:],
                      body: Data? = nil, timeout: TimeInterval = 20) async throws
    func encode<T: Encodable>(_ value: T) throws -> Data

    /// 二进制下载（导出 CSV / xlsx、备份 JSON）；校验 Content-Type 为 csv / xlsx / json
    func download(_ path: String, query: Query = [:], chatUser: Int? = nil,
                  timeout: TimeInterval = 120) async throws -> DownloadedFile
    /// 原始字节（带 Cookie 的图片 / 附件内容）；非 2xx 抛 APIError
    func data(_ path: String, query: Query = [:], chatUser: Int? = nil,
              timeout: TimeInterval = 60) async throws -> Data

    /// multipart/form-data 上传；progress 在主线程回调 0…1
    func upload<T: Decodable>(_ path: String, fileField: String, fileData: Data, fileName: String,
                              mimeType: String, formFields: [String: String] = [:],
                              chatUser: Int? = nil,
                              progress: (@MainActor (Double) -> Void)? = nil,
                              timeout: TimeInterval = 120) async throws -> T

    /// SSE 事件流（聊天）：GET + `Accept: text/event-stream`
    func eventStream(_ path: String, query: Query = [:]) async throws -> URLSession.AsyncBytes
}

/// 全局 JSON 编解码器（JSONDecoder / JSONEncoder 非 Sendable，只能挂在 MainActor 上）
@MainActor
enum APIJSON {
    static let decoder: JSONDecoder     // dateDecodingStrategy = .custom { LedgerDate.parse(...) }
    static let encoder: JSONEncoder     // nil 可选键省略；日期 .iso8601
}
```

实现要求：

1. **请求头**：所有请求带 `X-Requested-With: FamilyLedger`、`X-Ledger-Client-Protocol: 2`、`Accept-Language: zh-CN`；
   有 body 时带 `Content-Type: application/json`（上传除外）；`chatUser != nil` 时带 `X-Chat-User`。**绝不发送 `Origin`**。
2. **Cookie**：`URLSession(configuration: .default)`（共享 Cookie 存储），不要自定义 Cookie、不要用 `URLSession.shared` 的无 Cookie 配置。
3. **查询编码**：`URLComponents` + `URLQueryItem`；拼完后把 `percentEncodedQuery` 里的 `+` 替换为 `%2B`。
4. **错误映射**：`URLError.cancelled` → `.cancelled()`；其它 `URLError` → `.network(writing: method != .get)`；
   非 2xx → 解析 `{code, message, existing}` 为 `APIError`（缺省 code `REQUEST_FAILED`、message `请求失败，请稍后再试`）；
   **status 401 且 path 不是 "auth/login"** → 先调用 `onUnauthorized?()` 再抛出。
5. **下载文件名**：解析 `Content-Disposition` 的 `filename*=UTF-8''…`（`removingPercentEncoding`），回退 `filename="…"`；
   Content-Type 不合法抛 `APIError(status: 502, code: "INVALID_EXPORT", message: "导出文件格式不正确，请重试")`。
6. **上传**：手工拼 multipart（boundary 随机），用 `session.upload(for:from:delegate:)`；进度用
   `final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate`（唯一允许的 NSObject 委托；**不要**给它加 `Sendable` /
   `@unchecked Sendable`——`NSObject` 超类非 `Sendable`，对象只在 `upload` 方法内创建并直接交给 `URLSession`），
   在 `urlSession(_:task:didSendBodyData:totalBytesSent:totalBytesExpectedToSend:)` 里通过 `Task { @MainActor in progress?(…) }` 回调。
7. **`chatUser`**：设置后既发 `X-Chat-User` 请求头，也在查询串里追加 `user=<id>`（`/chat/attachments/{id}/content` 要求；
   其它聊天接口会忽略）。`eventStream` 同样接受可选的 `chatUser`。

### 2.3 `MultipartBody.swift`【A2】

```swift
enum MultipartBody {
    /// 生成 multipart/form-data 请求体
    static func build(boundary: String, fields: [String: String], fileField: String,
                      fileName: String, mimeType: String, fileData: Data) -> Data
}
```

---

## 3. Services（接口调用层）【A3】

每个 Service 都是 `@MainActor final class XxxService`，持有 `private let api: APIClient`，`init(api: APIClient)`。
方法体就是把参数编码后调用 `api.request` / `api.requestEmpty` / `api.download` / `api.upload`，**不含业务规则**。
请求体里的 `requestId` 由调用方生成（`UUID().uuidString.lowercased()`），Service 不负责生成（`AdminService` 除外）。

```swift
@MainActor
final class Services {
    let auth: AuthService
    let entries: EntryService
    let accounts: AccountService
    let settlement: SettlementService
    let statements: StatementService
    let statistics: StatisticsService
    let recurring: RecurringService
    let savings: SavingsService
    let weights: WeightService
    let budgets: BudgetService
    let backup: BackupService
    let tokens: TokenService
    let chat: ChatService
    let admin: AdminService

    init(api: APIClient)
}
```

### 3.1 `AuthService.swift`

| 方法 | 请求 |
| --- | --- |
| `func login(_ input: LoginRequest) async throws -> Session` | POST `auth/login` |
| `func register(_ input: RegisterRequest) async throws -> Session` | POST `auth/register` |
| `func logout() async throws` | POST `auth/logout` |
| `func updateProfile(nickname: String) async throws -> Session` | PATCH `auth/profile` |
| `func changePassword(currentPassword: String, newPassword: String) async throws` | PUT `auth/password` |
| `func invitationPreview(token: String) async throws -> InvitationPreview` | GET `invitations/{token}` |
| `func join(token: String, input: JoinRequest) async throws -> Session` | POST `invitations/{token}` |
| `func joinExisting(token: String, device: String) async throws -> Session` | POST `invitations/{token}/join-existing` |
| `func createInvitation() async throws -> CreatedInvitation` | POST `family/invitations` |
| `func renameFamily(name: String) async throws` | PATCH `family/name` |
| `func listPasskeys() async throws -> [PasskeyCredential]` | GET `webauthn/credentials` |
| `func deletePasskey(id: Int) async throws` | DELETE `webauthn/credentials/{id}` |

### 3.2 `EntryService.swift`

```swift
/// GET /entries 查询条件（start / end 必填）
struct EntryListQuery: Hashable, Sendable {
    var start: String
    var end: String
    var type: EntryType?
    var categoryId: Int?
    var memberId: Int?
    var beneficiary: String?
    var accountId: Int?
    var amountMin: String?
    var amountMax: String?
    var tagId: Int?
    /// 备注关键词（含 #标签）
    var keyword: String?
    var sort: EntrySort?
    var page: Int = 1
    var size: Int = 20
}

/// GET /trash/entries 查询条件
struct TrashQuery: Hashable, Sendable {
    var type: EntryType?
    var memberId: Int?
    var deletedBy: Int?
    var cursor: String?
    var size: Int = 20
}

enum EntryExportFormat: String, Sendable { case standard, settlementV1 = "settlement-v1", xlsx }
```

| 方法 | 请求 |
| --- | --- |
| `func list(_ query: EntryListQuery) async throws -> EntriesPage` | GET `entries`（query 键：start, end, type, categoryId, memberId, beneficiary, accountId, amountMin, amountMax, tagId, q, sort, page, size） |
| `func entry(id: Int) async throws -> Entry` | GET `entries/{id}` |
| `func create(_ input: EntryInput) async throws -> Entry` | POST `entries` |
| `func update(id: Int, input: EntryInput) async throws -> Entry` | PUT `entries/{id}` |
| `func delete(id: Int, version: Int) async throws` | DELETE `entries/{id}?version=` |
| `func recognize(imageBase64: String) async throws -> RecognitionResponse` | POST `entries/recognize` body `{imageBase64}` |
| `func history(entryID: Int, beforeID: String? = nil) async throws -> HistoryPage` | GET `entries/{id}/history?size=20&beforeId=` |
| `func batchDelete(_ items: [VersionedID]) async throws -> BatchResult` | POST `entries/batch-delete`（body 为数组） |
| `func batchChangeCategory(_ items: [VersionedID], to categoryID: Int) async throws -> BatchResult` | POST `entries/batch-category` body `{items, categoryId}` |
| `func linkCandidates(start: String, end: String? = nil, amount: String? = nil, memberID: Int? = nil, keyword: String? = nil, page: Int? = nil, size: Int? = nil) async throws -> LinkCandidatePage` | GET `entries/link-candidates` |
| `func linkIncome(incomeID: Int, sourceID: Int, sourceVersion: Int, incomeVersion: Int) async throws -> CommandResult` | POST `entries/{incomeId}/link-recovery` body `{sourceId, sourceVersion, incomeVersion, requestId}` |
| `func attachments(entryID: Int) async throws -> [EntryAttachment]` | GET `entries/{id}/attachments` |
| `func uploadAttachment(entryID: Int, fileData: Data, fileName: String, mimeType: String) async throws -> EntryAttachment` | POST `entries/{id}/attachments`（multipart，文件字段 `file`） |
| `func deleteAttachment(id: Int) async throws` | DELETE `attachments/{id}` |
| `func attachmentContent(id: Int, thumb: Bool) async throws -> Data` | GET `attachments/{id}/content[?thumb=true]` |
| `func export(_ query: EntryListQuery, format: EntryExportFormat) async throws -> DownloadedFile` | GET `entries/export`（忽略 sort / page / size，追加 format） |
| `func trash(_ query: TrashQuery) async throws -> TrashPage` | GET `trash/entries` |
| `func trashEntry(id: Int) async throws -> TrashEntry` | GET `trash/entries/{id}` |
| `func restoreEntry(id: Int, version: Int, requestId: String, force: Bool) async throws -> RestoreResult` | POST `entries/{id}/restore` body `{version, requestId, force}` |
| `func purgeEntry(id: Int) async throws` | DELETE `trash/entries/{id}` |
| `func emptyTrash() async throws -> EmptyTrashResult` | POST `trash/empty` |
| `func categories() async throws -> [Category]` | GET `categories` |
| `func createCategory(type: EntryType, name: String, icon: String, color: String) async throws` | POST `categories` |
| `func updateCategory(id: Int, name: String, icon: String, color: String) async throws` | PUT `categories/{id}` |
| `func deleteCategory(id: Int) async throws` | DELETE `categories/{id}` |
| `func tags() async throws -> [TagOption]` | GET `tags` |
| `func renameTag(id: Int, name: String) async throws` | PATCH `tags/{id}` body `{name}` |
| `func deleteTag(id: Int) async throws` | DELETE `tags/{id}` |
| `func subscriptionsOverview() async throws -> SubscriptionsOverview` | GET `subscriptions/overview` |

### 3.3 `AccountService.swift`

| 方法 | 请求 |
| --- | --- |
| `func list() async throws -> [Account]` | GET `accounts` |
| `func options() async throws -> [AccountOption]` | GET `accounts/options` |
| `func creditBills() async throws -> [CreditBill]` | GET `accounts/credit-bills` |
| `func create(_ input: AccountInput) async throws` | POST `accounts` |
| `func update(id: Int, input: AccountInput) async throws` | PUT `accounts/{id}` |
| `func delete(id: Int) async throws` | DELETE `accounts/{id}` |
| `func restore(id: Int) async throws` | POST `accounts/{id}/restore` |
| `func reconcile(id: Int, currentBalance: String) async throws -> Account` | POST `accounts/{id}/reconcile` body `{currentBalance}`（**数字**，`Double` 形式） |
| `func transfers(start: String, end: String, accountID: Int? = nil, page: Int? = nil, size: Int? = nil) async throws -> TransferPage` | GET `transfers` |
| `func createTransfer(_ input: TransferInput) async throws -> Transfer` | POST `transfers` |
| `func transfer(id: Int) async throws -> Transfer` | GET `transfers/{id}` |
| `func updateTransfer(id: Int, input: TransferInput) async throws -> Transfer` | PUT `transfers/{id}` |
| `func deleteTransfer(id: Int, version: Int) async throws` | DELETE `transfers/{id}?version=` |
| `func netWorth() async throws -> NetWorth` | GET `networth` |

### 3.4 `SettlementService.swift`

| 方法 | 请求 |
| --- | --- |
| `func settlement(entryID: Int) async throws -> SettlementView` | GET `entries/{id}/settlement` |
| `func createRefund(sourceEntryID: Int, _ request: RefundRequest) async throws -> CommandResult` | POST `entries/{id}/refunds` |
| `func cancelRecovery(recoveryID: Int, recoveryVersion: Int, sourceVersion: Int) async throws -> CommandResult` | POST `recoveries/{id}/cancel` |
| `func restoreRecovery(recoveryID: Int, recoveryVersion: Int, sourceVersion: Int) async throws -> CommandResult` | POST `recoveries/{id}/restore` |
| `func unlinkRecovery(recoveryID: Int, recoveryVersion: Int, sourceVersion: Int) async throws -> CommandResult` | POST `recoveries/{id}/unlink` |
| `func receivables(kind: String? = nil, progress: String = "open", overdue: Bool? = nil, sourceMemberID: Int? = nil, cursor: String? = nil, size: Int? = nil) async throws -> ReceivableList` | GET `receivables`（overdue 用 "true"/"false"） |
| `func receivable(id: Int) async throws -> ReceivableView` | GET `receivables/{id}` |
| `func markReceivable(_ request: MarkReceivableRequest) async throws -> ReceivableCommandResult` | POST `receivables` |
| `func editReceivable(id: Int, _ request: EditReceivableRequest) async throws -> ReceivableCommandResult` | PUT `receivables/{id}` |
| `func addReceipt(receivableID: Int, _ request: ReceiptRequest) async throws -> ReceivableCommandResult` | POST `receivables/{id}/receipts` |
| `func cancelReceivable(id: Int, receivableVersion: Int, sourceVersion: Int) async throws -> ReceivableCommandResult` | POST `receivables/{id}/cancel` |
| `func restoreReceivable(id: Int, receivableVersion: Int, sourceVersion: Int) async throws -> ReceivableCommandResult` | POST `receivables/{id}/restore` |
| `func receivableHistory(id: Int, beforeID: String? = nil, size: Int = 20) async throws -> ReceivableHistoryPage` | GET `receivables/{id}/history` |

### 3.5 `StatementService.swift`

| 方法 | 请求 |
| --- | --- |
| `func list() async throws -> [StatementRow]` | GET `statements` |
| `func detail(id: Int) async throws -> StatementDetail` | GET `statements/{id}` |
| `func generate(month: String) async throws -> StatementDetail` | POST `statements/generate` body `{month}` |
| `func event(id: Int, action: String, note: String? = nil) async throws -> StatementDetail` | POST `statements/{id}/events` body `{action, note?}` |

### 3.6 `StatisticsService.swift`

```swift
struct StatisticsQuery: Hashable, Sendable {
    var year: Int?
    var month: Int?
    var start: String?
    var end: String?
    var memberID: Int?
}
```

| 方法 | 请求 |
| --- | --- |
| `func statistics(_ query: StatisticsQuery) async throws -> Statistics` | GET `statistics`（year, month, start, end, memberId） |
| `func categoryTrends(year: Int, memberID: Int? = nil) async throws -> [CategoryTrend]` | GET `statistics/category-trends`（返回 `.categories ?? []`） |
| `func heatmap(year: Int, memberID: Int? = nil) async throws -> HeatmapResponse` | GET `statistics/heatmap` |
| `func fundFlow(year: Int, memberID: Int? = nil) async throws -> FundFlowResponse` | GET `statistics/flow` |
| `func yearCompare(year: Int, memberID: Int? = nil) async throws -> YearCompare` | GET `statistics/compare` |
| `func report(year: Int) async throws -> ReportData` | GET `report` |
| `func review(year: Int, month: Int, regenerate: Bool = false) async throws -> ReviewData` | GET `review`（regenerate 时追加 `regenerate=true`） |
| `func healthCheck() async throws -> HealthReport` | GET `health-check` |

### 3.7 `RecurringService.swift` · `SavingsService.swift` · `WeightService.swift` · `BudgetService.swift`

| 方法 | 请求 |
| --- | --- |
| `RecurringService.list() async throws -> [Recurring]` | GET `recurring` |
| `RecurringService.create(_ input: RecurringInput) async throws` | POST `recurring` |
| `RecurringService.update(id: Int, input: RecurringInput) async throws` | PUT `recurring/{id}` |
| `RecurringService.disable(id: Int) async throws` | DELETE `recurring/{id}` |
| `RecurringService.skip(id: Int) async throws` | POST `recurring/{id}/skip` |
| `RecurringService.generateNow(id: Int) async throws` | POST `recurring/{id}/generate-now` |
| `SavingsService.list() async throws -> [SavingsGoal]` | GET `goals` |
| `SavingsService.create(_ input: GoalInput) async throws` | POST `goals` |
| `SavingsService.update(id: Int, input: GoalInput) async throws` | PUT `goals/{id}` |
| `SavingsService.archive(id: Int, version: Int) async throws -> SavingsGoal` | POST `goals/{id}/archive` body `{version}`（返回更新后的目标） |
| `SavingsService.restore(id: Int, version: Int) async throws -> SavingsGoal` | POST `goals/{id}/restore` body `{version}` |
| `SavingsService.delete(id: Int) async throws` | DELETE `goals/{id}` |
| `SavingsService.contribute(goalID: Int, _ input: ContributionInput) async throws -> SavingsGoal` | POST `goals/{id}/contributions` |
| `SavingsService.removeContribution(goalID: Int, contributionID: Int) async throws -> SavingsGoal` | DELETE `contributions/{cid}?goalId=` |
| `WeightService.list() async throws -> WeightResponse` | GET `weights` |
| `WeightService.record(_ input: WeightRecordRequest) async throws -> WeightResponse` | POST `weights` |
| `WeightService.delete(id: Int) async throws -> WeightResponse` | DELETE `weights/{id}` |
| `WeightService.saveProfile(_ input: BodyProfileRequest) async throws` | PUT `body-profile` |
| `BudgetService.overview(month: String? = nil) async throws -> BudgetOverview` | GET `budget[?month=]` |
| `BudgetService.save(month: String? = nil, _ request: BudgetSaveRequest) async throws` | PUT `budget[?month=]` |
| `BudgetService.yearly(year: Int) async throws -> BudgetYearly` | GET `budget/yearly?year=` |
| `BudgetService.saveYearly(year: Int, _ request: BudgetYearlySaveRequest) async throws -> BudgetYearly` | PUT `budget/yearly?year=` |

### 3.8 `BackupService.swift` · `TokenService.swift` · `AdminService.swift`

| 方法 | 请求 |
| --- | --- |
| `BackupService.downloadBackup() async throws -> DownloadedFile` | GET `backup` |
| `BackupService.importBackup(json: Data) async throws -> BackupImportResult` | POST `backup/import`（**原始 JSON 字节**作为 body，Content-Type application/json） |
| `TokenService.list() async throws -> [TokenRow]` | GET `tokens` |
| `TokenService.create() async throws -> TokenCreation` | POST `tokens` |
| `TokenService.revoke(id: Int) async throws` | DELETE `tokens/{id}` |
| `AdminService.settings() async throws -> AdminSettings` | GET `admin/settings` |
| `AdminService.updateSettings(_ input: AdminSettingsUpdate) async throws -> AdminSettings` | PUT `admin/settings` |
| `AdminService.clearInviteCode() async throws -> AdminSettings` | PUT `admin/settings` body `{inviteCode: ""}` |
| `AdminService.generateInviteCode() async throws -> InviteCodeResult` | POST `admin/settings/invite-code` |
| `AdminService.overview() async throws -> UsageOverview` | GET `admin/overview` |
| `AdminService.automationTasks() async throws -> [AutomationTask]` | GET `admin/automation`（字典转数组，按键排序） |
| `AdminService.runAutomationTask(_ task: String) async throws` | POST `admin/automation/{task}` |
| `AdminService.featureUsage() async throws -> [FeatureUsageRow]` | GET `admin/usage`（数组） |

### 3.9 `ChatService.swift`

| 方法 | 请求（全部带 `X-Chat-User`） |
| --- | --- |
| `func state(user: Int) async throws -> ChatState` | GET `chat/state` |
| `func page(user: Int, beforeSeq: String? = nil, afterSeq: String? = nil, limit: Int = 50) async throws -> ChatPage` | GET `chat/messages` |
| `func send(user: Int, _ request: ChatSendRequest) async throws -> ChatMessage` | POST `chat/messages` |
| `func markRead(user: Int, lastReadSeq: String) async throws -> ChatState` | POST `chat/read` |
| `func attachmentConfig() async throws -> ChatAttachmentConfig` | GET `chat/attachments/config`（无 chatUser） |
| `func uploadAttachment(user: Int, uploadID: String, fileData: Data, fileName: String, mimeType: String, progress: (@MainActor (Double) -> Void)? = nil) async throws -> ChatAttachment` | POST `chat/attachments`（multipart：`uploadId` + `file`） |
| `func downloadAttachment(id: String, user: Int) async throws -> DownloadedFile` | GET `chat/attachments/{id}/content?user=&download=true` |
| `func attachmentContent(id: String, user: Int, thumb: Bool) async throws -> Data` | GET `chat/attachments/{id}/content?user=[&thumb=true]` |
| `func eventStream(clientID: String) async throws -> URLSession.AsyncBytes` | GET `chat/events?clientId=`（SSE） |

### 3.10 `FeaturesStore.swift` · `UsageTracker.swift`【A3】

```swift
/// 系统运行时开关（GET /features，公开接口）。60 秒去重缓存，同 Web 端 fetchFeatures。
/// 注：DTO `Features`（含嵌套 System / Settlement / Statement）声明在本文件（FeaturesStore.swift）里。
@MainActor @Observable
final class FeaturesStore {
    private(set) var current: Features?
    init(api: APIClient)
    func get() async throws -> Features
    func invalidate()
}

enum UsageFeature: String, Sendable {
    case entryCreate = "entry.create", transferCreate = "transfer.create"
    case entryRecognize = "entry.recognize", chatMessage = "chat.message", chatAttachment = "chat.attachment"
    case offlineEnqueue = "offline.enqueue", offlineReplay = "offline.replay"
    case backupExport = "backup.export", backupImport = "backup.import"
    case tagManage = "tag.manage", exportFile = "export.file", recurringAdvance = "recurring.advance"
    case statementGenerate = "statement.generate", csvImport = "csv.import"
}

/// 功能使用度埋点：同一功能每个自然日（Asia/Shanghai）至多上报一次；失败静默。
@MainActor @Observable
final class UsageTracker {
    init(api: APIClient)
    func track(_ feature: UsageFeature)
}
```

---

## 4. Stores（跨页面共享状态）【A5】

### 4.1 `SessionStore.swift`（移植 `stores/session.ts`）

```swift
enum SessionPhase: Hashable, Sendable { case booting, signedOut, signedIn, unreachable }

@MainActor @Observable
final class SessionStore {
    private(set) var current: Session?
    private(set) var categories: [Category] = []
    private(set) var budgetTotal: Decimal = 0
    /// 上月结转（逐月预算）；可用 = budgetTotal + budgetCarry
    private(set) var budgetCarry: Decimal = 0
    private(set) var budgetCategories: [CategoryBudget] = []
    private(set) var initialized = false
    private(set) var checking = false
    private(set) var connectionError = ""

    init(api: APIClient, cache: OfflineCache)

    /// booting = 未初始化；signedIn = 有会话；unreachable = 无会话且连不上；其余 signedOut
    var phase: SessionPhase { get }
    var user: SessionUser? { get }
    var family: Family? { get }
    var members: [Member] { get }
    /// 当前用户是否家庭创建者
    var isOwner: Bool { get }
    /// 本地数据隔离作用域 "familyId:userId"（未登录为空串）
    var scope: String { get }

    /// 读缓存会话（立即可渲染）→ GET /auth/me。有缓存会话时不等待网络。
    func initialize(force: Bool = false) async
    func refresh() async throws
    /// 60 秒去重 + 并发合并；按家庭缓存分类
    func loadCategories(force: Bool = false) async
    /// 60 秒去重；失败保留上次预算
    func loadBudget(force: Bool = false) async
    func invalidateBudget()
    func setCategories(_ next: [Category])
    /// 登录 / 注册 / 改昵称后写入并持久化
    func setSession(_ next: Session)
    /// 登出 / 401：清会话、分类、预算、离线缓存与搜索历史
    func clear()

    func categories(of type: EntryType) -> [Category]
    func category(id: Int) -> Category?
    func member(id: Int) -> Member?
    /// 成员在 family.members 中的下标（账单行金 / 玫配色依据）
    func memberIndex(id: Int) -> Int?
}
```

内部（`@ObservationIgnored`）状态：`revision`（换账号后丢弃过期响应）、各类 `inFlight` 任务、时间戳。
会话与分类缓存落在 Application Support（`session.json`、`categories-<familyId>.json`），登出时一并删除。

### 4.2 `OfflineCache.swift`（移植 `lib/offlineCache.ts`）

```swift
struct CachedEnvelope<Value> {
    let savedAt: Date
    let data: Value
}

@MainActor @Observable
final class OfflineCache {
    /// 同分组前缀（如 "stats:12:"）配合 maxGroupEntries 按时间淘汰最旧条目；maxGroupEntries <= 0 不淘汰
    func save<T: Encodable>(_ value: T, key: String, group: String? = nil, maxGroupEntries: Int = 0)
    func load<T: Decodable>(_ type: T.Type, key: String) -> CachedEnvelope<T>?
    func clear(key: String)
    func clearAll()
}
```

落盘位置 Application Support/OfflineCache/<sha 或安全化 key>.json，内容 `{savedAt, data}`，编码用 `APIJSON.encoder`。
**缓存键约定**（与 Web 一致）：`ledger:<familyId>:<month>`、`stats:<familyId>:<queryKey>`（group `stats:<familyId>:`，6 条）、
`stats-trends:<familyId>:<year>:<scope>`（group `stats-trends:<familyId>:`，4 条）、`networth:<familyId>`、`accounts:<familyId>`。

### 4.3 `OfflineQueue.swift`（移植 `lib/offlineQueue.ts`）

```swift
enum QueuedKind: String, Codable, Hashable, Sendable { case entry, transfer }

struct QueuedWrite: Codable, Identifiable, Hashable, Sendable {
    var id: String { requestId }
    let kind: QueuedKind
    let queuedAt: Date
    /// 入队时的登录用户 id（requestId 幂等键含 created_by，换账号不得重放）
    let enqueuerId: Int
    /// "/entries" 或 "/transfers"
    let path: String
    /// 首次提交的原始 JSON；重放时原样 POST
    let body: Data
    let requestId: String
    /// 以下三项仅用于列表展示
    let entryType: String?
    let amount: String
    let note: String
}

enum QueueError: Error, Equatable { case limitReached }

struct QueuedFailure: Identifiable, Hashable, Sendable {
    var id: String { item.requestId + "-" + String(index) }
    let index: Int
    let item: QueuedWrite
    let message: String
}

struct ReplayResult: Hashable, Sendable {
    var synced: Int = 0
    var failures: [QueuedFailure] = []
}

@MainActor @Observable
final class OfflineQueue {
    static let maxItems = 100
    static let maxFailures = 20

    /// send：实际发起请求（由 AppModel 注入，调用 api.requestEmpty(.post, item.path, body: item.body)）
    /// 异步闭包类型必须显式标 @MainActor（否则闭包转换会丢失全局 actor，Swift 6 编译失败）
    init(send: @escaping @MainActor (QueuedWrite) async throws -> Void)

    private(set) var items: [QueuedWrite] = []
    private(set) var failures: [QueuedFailure] = []
    var pendingCount: Int { get }
    /// 待同步金额合计
    var pendingTotal: Decimal { get }
    var isReplaying: Bool { get }

    /// 超上限抛 QueueError.limitReached
    func enqueue(_ item: QueuedWrite) throws
    /// 队列为空或全部属于当前用户
    func belongsToCurrent(userId: Int?) -> Bool
    func dismissFailure(id: String)
    /// 串行重放（FIFO）：成功 / 幂等命中 → 出队；4xx 校验类 → 出队进失败卡；断网 / 401 / 429 / 5xx → 停止保队
    func replay() async -> ReplayResult
    func clear()
}
```

### 4.4 `QuickEntryStore.swift`（移植 `lib/quickEntry.ts`）

```swift
struct RecentTemplate: Hashable, Sendable, Identifiable {
    var id: String { key }
    let type: EntryType
    let amount: String
    let categoryID: Int
    let note: String
    let at: Date
    let pinned: Bool
    /// 组合唯一键（类型 + 金额 + 分类 + 备注）
    var key: String { "\(type.rawValue)|\(amount)|\(categoryID)|\(note)" }
}

@MainActor @Observable
final class QuickEntryStore {
    static let maxTemplates = 20
    /// scopeProvider 返回 SessionStore.scope
    init(scopeProvider: @escaping () -> String)

    /// 保存成功后累计分类频次
    func bumpCategory(_ type: EntryType, categoryID: Int)
    /// 该类型最常用分类；无记录返回 nil
    func topCategory(_ type: EntryType) -> Int?
    func pushRecent(type: EntryType, amount: String, categoryID: Int, note: String)
    /// 编辑器「最近」胶囊：全部置顶 + 最近未置顶（默认 8 条）
    func recentTemplates(limit: Int = 8) -> [RecentTemplate]
    func allTemplates() -> [RecentTemplate]
    func togglePinTemplate(key: String)
    func removeTemplate(key: String)
}
```

### 4.5 `ToastCenter.swift` · `ConnectivityMonitor.swift`

```swift
enum ToastStyle: Hashable, Sendable { case success, error, info, warning }

struct Toast: Identifiable, Equatable {
    let id: UUID
    let message: String
    let style: ToastStyle
    /// 秒；默认 2.2
    let duration: TimeInterval
}

@MainActor @Observable
final class ToastCenter {
    private(set) var current: Toast?
    func show(_ message: String, style: ToastStyle = .info, duration: TimeInterval = 2.2)
    func success(_ message: String)
    func error(_ message: String)
    func dismiss()
}

/// 网络可达性（NWPathMonitor）；主线程发布 isOnline
@MainActor @Observable
final class ConnectivityMonitor {
    init()
    private(set) var isOnline = true
    func start()
    func stop()
}
```


## 修订 · 2026-12-10 审计修复

- `AuthService`：删除无人调用的 `me()`（会话刷新由 `SessionStore` 直接请求 `auth/me`）。
- `OfflineQueue`：
  - `init(send:directory:)` 新增可选参数 `directory`（默认 Application Support；单元测试指到临时目录）；
  - 删除无人使用的 `staleItems` / `staleInterval`；
  - `replay()` 把 `409 OPERATION_BUSY`（家庭写锁被占）归入「暂时失败、保留队列」——服务端原话是「稍后用同一请求重试」。
    以前它被当成校验类 4xx 移进失败卡，这笔账就再也入不了账。
- `ImageCompression` 新增后台执行版本（非隔离 async，调用处 `await`，不占主线程）：
  `compressInBackground(_:)`、`prepareAttachmentInBackground(_:) -> (data: Data, isImage: Bool)`、
  `jpegDataInBackground(_ image: UIImage)`、`decodeInBackground(_:) -> UIImage?`。
- `CSVImportParser.parseInBackground(_ data: Data) async -> ImportParseResult`。
- 新增 `FileReading.readInBackground(_ url: URL) async throws -> Data`。
- `APIClient.upload` 的进度回调最多每 100 毫秒上报一次（发完的那一次一定上报）。
- `AppConfig.clientProtocol` 现在被 `APIClient` 实际使用（请求头 `X-Ledger-Client-Protocol`）。
- 单元测试（`FamilyBillsTests/`，Swift Testing）：`Money`、`LedgerDate.parse`、`OfflineQueue.replay` 的分类、`ChatWindowState`。
