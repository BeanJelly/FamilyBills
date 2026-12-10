# 任务 B9 · 家庭聊天（SSE 实时 + 轮询兜底 + 已读回执 + 附件）

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐行移植对象**）：`D:\workspace\idea\jizhang\frontend\src\stores\chat.ts`（全部状态机）、`lib\chatState.ts`
（`mergeChatWindow` / `visibleReadCursor` / `MAX_CHAT_MESSAGES`）、`lib\chatApi.ts`（常量）、`components\{ChatPanel,ChatAttachmentList}.vue`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文）
3. `docs/03-MIGRATION-MAP.md` §2、**§3.9**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §3–§4（`AppSheet.chat`、`ChatStore` 契约、`AppModel`）
5. `docs/01b-CONTRACT-CORE.md` §2.2（`APIClient.eventStream`）、§3.9（`ChatService`）、§4.1（`SessionStore`）
6. `docs/01a-CONTRACT-MODELS.md` §12（`ChatState`、`ChatMessage`、`ChatAttachment`、`PendingMessage`、`ChatSeq`）
7. 上面列出的 Web 源（`stores/chat.ts` 必须完整读）
8. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`

## 目标

根级 Sheet `ChatSheet()` 与其状态机 `ChatStore`：夫妻两人的实时聊天、未读角标、已读回执、图片 / 文件附件、机器人命令回复（`/本月` 等，服务端以 `SYSTEM` 消息返回，无需特殊处理）。

## 你负责的文件（`FamilyBills/Features/Chat/`，只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `ChatStore.swift` | `ChatStore`、`ChatConnection`、`AttachmentDraft`、`DraftStatus`、`ChatWindowState`（`mergeChatWindow` / `visibleReadCursor` 的 Swift 版） |
| `ChatSheet.swift` | `ChatSheet`（面板 UI：头部、消息列表、输入区） |
| `ChatMessageRow.swift` | 消息气泡、日期分隔、「以下为新消息」分隔、SYSTEM 卡片、待确认消息 |
| `ChatAttachmentsView.swift` | 消息内附件（缩略图 / 文件行 / 视频占位）、输入区待发送附件（进度 / 重试 / 移除）、`ChatAttachmentPicker` |
| `ChatPreviewSheet.swift` | `ChatPreviewSheet`（全屏图片预览；其它文件走 `ShareLink`） |

## ChatStore（契约 + 下面的成员；`init(api:chat:session:)`）

```swift
enum ChatConnection: Hashable, Sendable { case connecting, connected, offline }
enum DraftStatus: Hashable, Sendable { case uploading, ready, failed }
struct AttachmentDraft: Identifiable, Hashable, Sendable {
    var id: String { uploadID }
    /// UUID，同时作为上传接口的 uploadId
    let uploadID: String
    let fileName: String
    let size: Int
    let mimeType: String
    let fileData: Data
    var progress: Double          // 0…1
    var status: DraftStatus
    var attachment: ChatAttachment?
    var error: String?
}
```

（上传中的任务句柄放 `ChatStore` 的 `@ObservationIgnored private var uploadTasks: [String: Task<Void, Never>]`，不要放进 `AttachmentDraft`。）

* 状态：`state: ChatState?`、`messages: [ChatMessage]`、`pending: [PendingMessage]`、`draft: String`、`attachmentDrafts: [AttachmentDraft]`、
  `attachmentsEnabled: Bool`、`open: Bool`、`isLoading / isLoadingOlder / isLoadingNewer / hasOlder / hasNewer / initialized: Bool`、`error: String`、
  `connection: ChatConnection`、`through: String`、`firstUnread: String?`、`viewRevision: Int`、`followingLatest: Bool`、`userId: Int?`、
  `private(set) var unread: Int`；计算 `canSend`、`maxDraftLength = 2000`。
* 内部（`@ObservationIgnored`）：`familyId`、`generation`、`attempts`、`syncTask`、`syncAgain`、`readTask`、`readTarget`、`clientId`（`KeyValueStore` 键 `jz_chat_client`）、
  `streamTask: Task<Void, Never>?`、`reconnectTask`、`pollTask`、`readTimerTask`、`seen: Set<String>`、`active: Bool`。
* 方法：`start()`、`stop()`、`resume()`、`pause()`、`show() async`（= 打开面板：`open = true` + `loadInitial`）、`hide()`、
  `loadInitial(_ app:)`、`synchronize(_ app:)`、`loadOlder(_:)`、`loadNewer(_:)`、`send(_ app:, existing: PendingMessage? = nil)`、
  `editFailed(_:)`、`markRead(_ seq:)`、`addAttachments(_ app:, files: [(data: Data, fileName: String, mimeType: String)])`、
  `retryUpload(_ app:, id:)`、`removeAttachment(id:)`、`acknowledge(cursor:)`（供面板把「亲眼看到」的游标上报）。
* 身份：`session.current?.user.id` / `family.id`；`session.scope` 变化（`AppModel.identityChanged` 会 `stop()` / `start()`）。

### 事件流（SSE）

* `streamTask`：`chat.eventStream(clientID:)` → 逐行读取 `bytes.lines`，解析 SSE 帧（`event:` / `data:` / `retry:` / 空行分隔；`:` 开头的注释行忽略）：
  * `chat.ready` → `attempts = 0`、`connection = .connected`、`synchronize()`；
  * `chat.changed` → `synchronize()`；
  * `chat.heartbeat` → 忽略。
* 流结束 / 出错：`connection = .offline`、`synchronize()`，`1s × 2^min(attempts, 5) + 0…0.5s 随机` 后重连（上限 30 秒）。服务端每 5 分钟会主动断流，属正常。
* 轮询兜底：`while !Task.isCancelled { sleep(pollDelay); if active { synchronize() } }`，`pollDelay` = 已连接且面板未开 300 秒，否则 30 秒。
* 后台（`pause()`）断流、前台（`resume()`）重连并同步。

### 状态同步与窗口（照 `stores/chat.ts`）

* `applyState`：校验 `lastSeq / stateVersion` 为字符串；账号或家庭变化 → `session.refresh()`（吞错）+ 抛「登录账号已变更，正在重新同步」；
  旧版本（`ChatSeq.compare(next.stateVersion, state.stateVersion) < 0`）丢弃；`unread = state.unreadCount`。
* `merge`（`ChatWindowState.mergeChatWindow`：按 `seq` 去重排序，上限 300；方向 older / newer 决定裁掉哪头）→ 更新 `hasOlder / hasNewer / through`；
  用本批里「自己发的」或 `SYSTEM` 消息的 `clientMessageId` 消掉对应 `pending`。
* `synchronize`：在途合并（`syncAgain`）；面板打开且已初始化且无更新的待读且 `lastSeq > through` → `loadNewer`（窗口满且未跟随最新则只置 `hasNewer`）；
  错误：`CHAT_IDENTITY_CHANGED` → `session.refresh()`。
* `loadInitial`：有未读 → `afterSeq = lastReadSeq` 向前拉；否则 `beforeSeq = lastSeq + 1`（十进制字符串加一，`ChatSeq` 旁写一个私有 `inc(_:)`）取最新 50 条；
  `firstUnread`、`through`、`hasOlder / hasNewer`、`initialized = true`；随后补一次 `synchronize`。
* `loadOlder` / `loadNewer`：带 `generation` / `viewRevision` 校验；`loadNewer` 后若已追平 `lastSeq` → 再 `synchronize`。
* 已读：`markRead(seq)` 仅在面板打开且 App 在前台时记录 `readTarget = max(readTarget, seq)`，400ms 防抖后 `flushRead`
  （`chat.markRead` → `applyState`；失败 2 秒后重试，直到追平）。游标计算用 `visibleReadCursor` 的移植版（见 `chatState.ts`：不能跨「未读首条早于窗口首条」的缺口确认）。
* 发送（照 `send`）：`content` 归一换行后 `trim`；校验：空内容且无附件 → 「请填写消息或添加附件，文字最多 2000 字」；含 `\0` 或超长同样报错；
  附件未就绪 → 「请等待附件上传完成，或移除上传失败的附件」；待确认 ≥ 30 → 「待确认消息较多，请先重试已有消息」；
  成功 → `merge([saved])` + `synchronize`；失败 → `status = .failed`、`retryable = !(400 / 403 / 404 / 409)`、
  揙示「发送结果待确认，请点击消息重试；不会重复发送」/ `CHAT_ATTACHMENT_UNAVAILABLE` → 「附件已过期或不可用，请重新选择附件发送」/ 身份变更提示。
* `editFailed`：不可重试且草稿为空 → 文字放回输入框并移出 `pending`；提示「消息已放回输入框，请修改后发送」（有附件时「…请重新选择附件后发送」）。
* 附件：`attachmentsEnabled` 来自 `attachmentConfig()`（60 秒缓存）；限制：每条 ≤ 5 个、单个 1 字节–20MB、合计 ≤ 50MB（超限提示文案照 `chat.ts`）；
  串行上传 `chat.uploadAttachment(user:uploadID:fileData:fileName:mimeType:progress:)`；`stop()` 时中止在途上传（`generation` + 取消任务）。

## ChatSheet（根级 Sheet）

* `.presentationDetents([.large])`；关闭按钮 → `app.sheets.dismiss()`（同时 `chat.hide()`）。
* 头部：对方头像（首字）+ 昵称（无则「家庭聊天」）+ 状态行（已连接「你们的日常，随时聊聊」/ 连接中「正在连接…」/ 断开「实时连接中断，正在重连」）。
* 状态分支：加载中「正在加载聊天…」；`state.available == false` →「等另一位家人到来 / 邀请另一位家庭成员后，就能在这里聊天。」+「邀请家庭成员」
  （关闭面板 + `app.router.open(.family)`）；否则消息列表。
* 消息列表（`List` 或 `ScrollViewReader` + `ScrollView`，**倒着读**：顶部「查看更早的消息」按钮（`hasOlder`）、日期分隔、「以下为新消息」、
  气泡（自己在右、对方在左；`SYSTEM` 居中卡片）；底部待确认气泡（「发送中…」/「发送未完成 · 重新编辑」/「发送待确认 · 点击重试」）；
  「继续阅读新消息」（`hasNewer`）。每条消息行 `onAppear` → `chat.acknowledge(cursor:)`（把该 seq 记入 `seen` 并重算游标）。
* 「查看未读消息」浮动按钮（`unread > 0` 且（无更新或首条未读不在窗口内））→ 滚到 `firstUnread`（找不到则 `loadInitial`）。
* 输入区：待发送附件列表（文件名 / 大小 / 状态 / 进度条 / 重试 / 移除）；`TextField(axis: .vertical)`（占位「和对方说点什么…」，≤ 2000 字，右下角计数）；
  回车发送（换行用 Shift+回车的习惯在触屏上不适用：键盘上的 return 键 = 发送）；「添加附件」（`PhotosPicker` 选图片 + `.fileImporter` 选任意文件，
  两者结果统一成 `(data, fileName, mimeType)`）；「发送」按钮（`.buttonStyle(.glassProminent)`，`!canSend` 时禁用）。
* 消息元信息：时间（`LedgerDate.clockTime`）；自己的消息显示「已读 / 未读」（`ChatSeq.compare(state.peerLastReadSeq, seq) >= 0`）。
* 附件渲染：图片 = 缩略图（`AuthenticatedImage(chatAttachmentID:user:thumb: true)`，失败回退原图，再失败降级为文件行）；点击全屏预览
  `ChatPreviewSheet`；视频（`contentType` 以 `video/` 开头）用 `VideoPlayer`（`AVKit`，`loadTransferable` 不需要：用 `AuthenticatedImage` 同样的方式取字节写临时文件后再播，
  或直接显示文件行 + 下载）；其它文件 = 文件图标 + 名称 + 大小 + 下载（`downloadAttachment` → 临时文件 → `ShareLink`）。
* 键盘：列表随键盘上移（`ScrollView` + `.safeAreaInset(edge: .bottom)` 放输入区即可）。

## 自检

1. `python -I tools/check_swift.py --only Features/Chat`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`ChatStore`、`ChatConnection`、`ChatSheet` 及 `ChatStore` 成员（`unread / connection / start / stop / resume / pause`）为 0。
3. 逐条核对 `03 §3.9`；把 `stores/chat.ts` 的每个函数与你的实现一一对应，在汇报里列出对应表。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
