# 任务 A2 · 网络层 + 金额 / 日期 / 键值存储

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，用于核对口径）：`D:\workspace\idea\jizhang\frontend\src\lib\api.ts`、`format.ts`
后端（只读，核对响应形状）：`D:\workspace\idea\jizhang\backend\src\main\java\dev\familyledger\config\WebConfig.java`、`common\ApiErrorHandler.java`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/01-ARCHITECTURE.md` §1、§4（Swift 6 规则、后端接口约定）
3. `docs/01b-CONTRACT-CORE.md` §1.1–§1.3、§2（全文逐行——这是你的规格）
4. `docs/01a-CONTRACT-MODELS.md` §1、§3（`Entry`、`APIConstants`；由任务 A1 落地，你只按名引用）

## 目标

实现与服务器通信的全部底层能力，以及三个最基础的工具：

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Core/Utilities/Money.swift` | 金额格式化 / 校验 / `Decimal` 扩展（`01b §1.1`） |
| `FamilyBills/Core/Utilities/LedgerDate.swift` | 账本日期工具（`01b §1.2`） |
| `FamilyBills/Core/Utilities/KeyValueStore.swift` | UserDefaults + JSON 键值存储（`01b §1.3`） |
| `FamilyBills/Core/Networking/APIError.swift` | 统一错误（`01b §2.1`） |
| `FamilyBills/Core/Networking/APIClient.swift` | HTTP 客户端 + `APIJSON` + `UploadProgressDelegate`（`01b §2.2`） |
| `FamilyBills/Core/Networking/MultipartBody.swift` | multipart 请求体拼装（`01b §2.3`） |

## 你负责的文件

仅上表 6 个文件（都在已存在的空目录里）。不要创建其它文件。

## 实现要点

### Money

* 舍入用 `NSDecimalRound(&result, &value, digits, .plain)`；千分位**手动**插入（每 3 位一个 `,`），不要用 `NumberFormatter`
  的行为差异；负号统一用 U+2212 `−`（`minusSign`），`format` 的负数用 ASCII `-`。
* `parse`：`Decimal(string: trimmed, locale: nil)`（允许前导 `-`）。
* `isValidAmount` / `isDecimalText`：用 `range(of:options:.regularExpression)` 或逐字符判断；
  上限比较用 `Money` 内的私有常量 `Decimal(string: "99999999.99") ?? 0`，不要用 `Decimal(Double)`。
* 自测用例（逐个手算确认）：
  * `format(1234.5)` → `"1,234.50"`；`format(99999999.99)` → `"99,999,999.99"`；`format(-530.1)` → `"-530.10"`
  * `signed(-530.1)` → `"−¥530.10"`；`signed(86.5)` → `"¥86.50"`
  * `plain(12.5)` → `"12.50"`；`compact(9000)` → `"9000"`；`compact(12.5)` → `"12.5"`
  * `isValidAmount("12.5") == true`、`isValidAmount("0") == false`、`isValidAmount("1.234") == false`、
    `isValidAmount("100000000") == false`；`isDecimalText("-120.00") == true`、`isDecimalText("1.234") == false`

### LedgerDate

* 所有「今天 / 年月日 / 星期」以 `Asia/Shanghai` 的 `Calendar(identifier: .gregorian)` 计算；`Calendar` 在函数内创建
  （本枚举不得有 `static let calendar`——`Calendar` 非 `Sendable`）。
* 展示类（`dayLabel` / `weekdayLabel` / `monthLabel`）用**手工拼接**：月份、日期、星期用整数 + 数组
  （`["周一","周二","周三","周四","周五","周六","周日"]`，`calendar.component(.weekday)` 周日 = 1）。
  `dayLabel` 格式：`"12月9日 周三"`；今天 → `"今天"`。
* `timestamp` / `clockTime` 按**设备本地时区**：`date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: Locale(identifier: "zh_CN")))`
  得到形如 `"2026/11/16 09:12:33"`；`clockTime` 用 `.dateTime.hour().minute()`。
* `parse` 手工拆分：`<日期>[T<时刻>][<小数秒>][Z | ±HH:MM]`；小数秒截到毫秒；无时区按 `shanghai`；`Z` / 偏移用 UTC 日历换算成 `Date`。
  自测：`"2026-11-16T09:12:33.123456+08:00"` 与 `"2026-11-16T01:12:33.123Z"` 解析结果相等；
  `"2026-11-16T09:12:33"` 按上海时间；`"2026-11-16"` → 上海当天 00:00；`"abc"` → `nil`。
* 自测：`shiftMonth("2026-12", 1)` → `"2027-01"`；`shiftMonth("2026-01", -1)` → `"2025-12"`；
  `monthRange("2024-02")` → `("2024-02-01", "2024-02-29")`；`shiftDays("2026-03-01", -1)` → `"2026-02-28"`；
  `daysInMonth("2024-02")` → 29；`normalizeTime("08:20")` → `"08:20:00"`；`timeLabel("08:20:00")` → `"08:20"`；
  `isValidMonth("2026-13") == false`、`isValidDate("2026-02-30") == false`。

### APIClient

* `session = URLSession(configuration: .default)`（共享 Cookie 存储；`httpShouldSetCookies = true`）。
* `baseURL` 归一化：去掉末尾所有 `/`；`url(for:query:chatUser:)` = `baseURL` + `"/api/"` + `path` + 查询串。
  查询丢掉 `nil` 与空串；`URLComponents.percentEncodedQuery` 里的 `+` 替换为 `%2B`。
* 请求头见 `01b §2.2 实现要求 1`；超时用 `URLRequest.timeoutInterval`。
* `request<T>`：`session.data(for:)` → 非 2xx 走错误映射 → 2xx 用 `APIJSON.decoder` 解码（空体 → 抛
  `APIError(status: 502, code: "INVALID_RESPONSE", message: "服务返回了无法解析的数据，请稍后再试")`）。
* `requestEmpty`：2xx 即成功（忽略响应体）。
* `download`：`session.data(for:)`，检查 `HTTPURLResponse.mimeType` / `Content-Type`
  （`text/csv` / `spreadsheetml` / `json`），文件名解析见 `01b §2.2 实现要求 5`。
* `data`：2xx 返回原始 `Data`。
* `upload`：`multipart/form-data; boundary=<随机>`；`session.upload(for:from:delegate:)`；错误映射同上。
* `eventStream`：`session.bytes(for:)`；非 2xx 先读出字节再按错误映射抛出。
* 错误映射细节：
  * `URLError.code == .cancelled` → `APIError.cancelled()`；其它 `URLError` → `.network(writing: method != .get)`；
  * 解码失败（`DecodingError`）且 HTTP 为 2xx → 上面的 `INVALID_RESPONSE`；
  * 非 2xx：`ServerErrorBody { code?: String; message?: String; existing?: [Entry] }`；
  * 401 且 `path != "auth/login"`：先 `onUnauthorized?()` 再抛。
* `APIJSON`：`decoder.dateDecodingStrategy = .custom { decoder in … LedgerDate.parse … }`，解析失败抛
  `DecodingError.dataCorruptedError(in: container, debugDescription:)`；`encoder` 日期 `.iso8601`。
* `UploadProgressDelegate`：`final class … : NSObject, URLSessionTaskDelegate, Sendable`，仅一个 `let onProgress: @Sendable (Double) -> Void`。

## 自检

1. `python -I tools/check_swift.py --only Networking` 与 `--only Core/Utilities`：`ERROR 0`。
2. `check_swift.py` 的 `[MISS]` 中，属于你类型的成员为 0（`Money`、`LedgerDate`、`KeyValueStore`、`APIError`、
   `APIClient`、`MultipartBody`、`UploadProgressDelegate`、`HTTPMethod`、`DownloadedFile`、`APIJSON`）。
   （`ArithmeticEvaluator` 等 A5 的类型缺失属正常，忽略。）
3. 通读 6 个文件；对照上面的自测用例逐条手算。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
