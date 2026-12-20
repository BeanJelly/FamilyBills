# 任务 A5 · 共享状态仓库 + 业务工具（纯函数）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐行移植对象**）：`D:\workspace\idea\jizhang\frontend\src\`
`stores/session.ts`、`lib/{offlineCache,offlineQueue,quickEntry,arithmetic,recurring,hashtags,quickTags,beneficiary,importParse,imageCompress}.ts`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/01-ARCHITECTURE.md` §1、§6（数据流）
3. `docs/01b-CONTRACT-CORE.md` §1.4–§1.10、§4（全文——这是你的规格）、§2.2（`APIClient` / `APIJSON`，由 A2 实现）
4. 上面列出的 Web 源文件（逐个完整读）
5. **真实源码**：`FamilyBills/Core/Models/*`（A1）、`FamilyBills/Core/Utilities/{Money,LedgerDate,KeyValueStore}.swift`、
   `FamilyBills/Core/Networking/*`（A2）、`FamilyBills/Core/Services/*`（A3）——写之前 `Grep` 确认你要用的符号。

## 目标

实现两块：**(a) 跨页面共享状态的 6 个仓库；(b) 7 个业务工具（纯函数 / 纯计算）**。

## 你负责的文件

`FamilyBills/Core/Stores/`：`SessionStore.swift`、`OfflineCache.swift`、`OfflineQueue.swift`、`QuickEntryStore.swift`、
`ToastCenter.swift`、`ConnectivityMonitor.swift`。
`FamilyBills/Core/Utilities/`：`ArithmeticEvaluator.swift`、`RecurringMath.swift`、`Hashtags.swift`、`QuickTags.swift`、
`Beneficiary.swift`、`CSVImportParser.swift`、`ImageCompression.swift`。

（`FeaturesStore.swift`、`UsageTracker.swift` 由 A3 负责，已在 `Core/Services/`。）

## 实现要点

### 业务工具（先做，最简单）

* `ArithmeticEvaluator`：见 `01b §1.4`。自测：`"10+5"` → `"15.00"`；`"12.5-3-0.5"` → `"9.00"`；`"12"` → nil；`"1+2-"` → nil；`"5-8"` → nil。
* `RecurringMath`：逐函数移植 `recurring.ts`，日期运算全部走 `LedgerDate`（`today()`、`shiftDays`、`shiftMonth`、
  `daysInMonth`、`year(of:)`、`monthNumber(of:)`）。`nextDue`：
  * WEEKLY：严格晚于今天的下一个 `dayOfWeek`（ISO：周一 = 1）；
  * YEARLY：今年 `monthOfYear/dayOfMonth`，已过则明年；
  * INTERVAL：锚点 = `lastGeneratedOn ?? startDate ?? 今天`，按 `intervalDays ?? 2` 的整数倍推进到今天之后；
  * MONTHLY：本月 `dayOfMonth ?? 1`，已过则下月。
  自测（设今天为 `2026-12-10`，周四）：MONTHLY dayOfMonth 10 → `2027-01-10`；dayOfMonth 25 → `2026-12-25`；
  WEEKLY dayOfWeek 4（周四）→ `2026-12-17`；dayOfWeek 5 → `2026-12-11`；YEARLY 12 月 10 日 → `2027-12-10`。
* `Hashtags`：移植 `hashtags.ts`（正则 `[＃#]([^\s＃#]{1,20})`，用 `NSRegularExpression`）。自测：`"周末买菜 #旅行 #美食"` →
  段落 `text("周末买菜 ")`, `tag("旅行")`, `text(" ")`, `tag("美食")`；`tags` → `["旅行", "美食"]`；重复标签去重。
* `QuickTags`：原样搬字典。
* `Beneficiary`：移植 `beneficiary.ts`（`options` 顺序：家庭公共、各成员、孩子）。
* `CSVImportParser`：完整移植 `importParse.ts`（含 CSV 引号转义、括号后缀归一、前 20 行找列头、四种格式、编码识别、稳定 UUID）。
  `ImportRow.type == nil` 即 SKIP 行。自测：`splitCsvLine` 对 `"a,""b,c"",d"` → `["a", "b,c", "d"]`；
  `detectFormat` 对四种表头各给一例确认。
* `ImageCompression`：ImageIO 缩放 + JPEG；宽 ≤ `maxWidth` 或非图片时返回 `nil`；`base64` = `data.base64EncodedString()`。

### 仓库

* **`OfflineCache`**（`offlineCache.ts`）：目录 `Application Support/FamilyBills/OfflineCache/`；
  文件名 = key 的 SHA-256（`CryptoKit`）十六进制 + `.json`；`index.json` 记录 `{ key: savedAt毫秒 }` 供分组淘汰；
  写入原子（`.atomic`）；编解码用 `APIJSON`。`save` 的 `group` / `maxGroupEntries` 语义同 Web。
* **`OfflineQueue`**（`offlineQueue.ts`）：两个文件（队列、失败卡）原子写入 Application Support；
  `QueuedWrite.body` 在 JSON 里用 `Data` 的 base64 自动编解码（`Codable` 对 `Data` 默认 base64 ✓）。
  `replay()` 的分支照 Web：成功出队；`status == 0`（断网）/ 401 / 408 / 429 / ≥500 / `OPERATION_BUSY` → 停止保队；
  其它 4xx → 进失败卡；按 `requestId` 出队；`replaying` 期间重入直接返回空结果。
  **失败卡满 20 条时的处理与 Web 不同**（`90c0936` 起）：不停止出队，而是每进一张新卡就把最旧的一张轮换掉、继续重放——
  停下会让队头一张永久失败的账目堵死后面的有效账目；代价是被轮换掉的旧失败卡不再出现在失败卡列表里
  （`OfflineQueueTests.failureCapRotatesOldestAndKeepsDraining` / `failureRotationDoesNotBlockValidItems`）。
  `pendingTotal` 只累计 `entry` 类型的金额。`belongsToCurrent`：队列空或全部属于当前用户。
* **`QuickEntryStore`**（`quickEntry.ts`）：键 `jz_cat_freq_v1:<scope>`、`jz_recent_entries_v1:<scope>`（`KeyValueStore`）；
  读取时做与 Web 相同的合法性清洗（类型 / 金额字符串 / 分类 id / 时间戳 / pinned）；排序（置顶优先 → 时间倒序）、
  上限 20、`recentTemplates(limit:)` = `max(limit, 置顶数)` 条。`pushRecent` 保留已有置顶状态。
* **`ToastCenter`**：`show` 生成 `Toast`（`UUID()`），赋给 `current`；相同文案 1 秒内重复出现时直接刷新不重置也可——保持简单：
  每次都新建。`success` / `error` 是便捷方法。
* **`ConnectivityMonitor`**：`NWPathMonitor()`，`pathUpdateHandler` 里 `Task { @MainActor in self.isOnline = … }`；
  `start()` 启动一次（重复调用无副作用），`stop()` 取消。
* **`SessionStore`**（`session.ts`，最重要）：
  * 缓存目录 `Application Support/FamilyBills/`：`session.json`、`categories-<familyId>.json`（`Codable` 包装结构体私有于文件内）。
  * `initialize(force:)`：`force == false` 且 `current == nil` 时先读磁盘缓存（校验形状：`user.id` 为数字、
    `family.members` 含本人）并立即 `initialized = true`；然后后台 `refresh()`（错误吞掉）。
  * `refresh()`：`GET /auth/me` → 与发起时的 `revision` 一致才应用（`useIdentity`、`connectionError = ""`、落盘）；
    失败：`revision` 一致且**非 401** 时写 `connectionError`；然后重新抛出。
  * `useIdentity`：家庭变化 → 清分类与预算、丢弃在途请求；`categories` 为空时读该家庭的磁盘缓存。
  * `loadCategories(force:)`：60 秒窗口 + 在途合并 + `revision` / 家庭 id 校验；成功 `setCategories` 并落盘。
  * `loadBudget(force:)`：60 秒窗口 + 代数（generation）校验；失败保留旧值；`invalidateBudget()` 让代数 +1 并清零。
  * `setSession` / `clear` 的副作用与 Web 一致（`clear` 还要删磁盘缓存、`cache.clearAll()`、
    `KeyValueStore.removeAll(withPrefix: "jz-search-history:")`）。
  * `phase`：见 `01b §4.1`。
  * `scope` = `"\(familyId):\(userId)"`，未登录返回 `""`。
* 所有仓库的内部非 UI 状态（`revision`、`inFlight`、时间戳、任务句柄）加 `@ObservationIgnored`。

## 自检

1. `python -I tools/check_swift.py --only Core/Stores`、`--only Core/Utilities`：`ERROR 0`。
2. `check_swift.py` 的 `[MISS]`：`Stores` 分组类型、以及 `ArithmeticEvaluator / RecurringMath / Hashtags / QuickTags /
   Beneficiary / CSVImportParser / ImageCompression` 及其成员为 0。
3. 上面的每个自测用例逐一手算。
4. 通读全部文件，确认没有改动 / 覆盖 A1–A3 的文件（`Utilities` 目录里 `Money.swift` 等不得被重写）。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
