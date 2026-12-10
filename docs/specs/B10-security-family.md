# 任务 B10 · 账号与安全（改密 / Face ID 应用锁 / 通行密钥 / 全量备份 / API Token）+ 家庭成员与邀请

项目根目录：`D:\workspace\idea\familyBills`（iOS 应用 FamilyBills；源码根 `FamilyBills/`）
Web 源（只读参考，**逐段移植对象**）：
`D:\workspace\idea\jizhang\frontend\src\views\settings\{SecuritySettingsView,FamilySettingsView}.vue`、`components\TokenManager.vue`

## 必读（按顺序）

1. `docs/04-WORKER-RULES.md`（全文）
2. `docs/02-DESIGN-SYSTEM.md`（全文）
3. `docs/03-MIGRATION-MAP.md` §2、§4、**§3.10**（你的业务规则清单）
4. `docs/01c-CONTRACT-APP.md` §2–§4（`Route`、`AppModel.signOut / settings.biometricLockEnabled`）
5. `docs/01b-CONTRACT-CORE.md` §3.1、§3.8、§3.10（`AuthService`、`BackupService`、`TokenService`、`FeaturesStore`）
6. 上面列出的 Web 源
7. **真实源码**：`FamilyBills/Core/**`、`FamilyBills/DesignSystem/**`、`FamilyBills/App/**`、`FamilyBills/Features/Auth/AppLockView.swift`（A7 实现，仅了解）

## 目标

「账号与安全」与「家庭成员与邀请」两个设置页。

## 你负责的文件（只能创建这些）

| 文件 | 内容 |
| --- | --- |
| `FamilyBills/Features/Security/SecuritySettingsView.swift` | `SecuritySettingsView`（改密 + 应用锁 + 通行密钥 + 全量备份）+ `SecurityModel` |
| `FamilyBills/Features/Security/TokenManagerView.swift` | `TokenManagerView` + `TokenManagerModel` |
| `FamilyBills/Features/Family/FamilySettingsView.swift` | `FamilySettingsView` + `FamilySettingsModel` + 改名 Sheet |

## 账号与安全 `SecuritySettingsView`（`SecuritySettingsView.vue`）

`.navigationTitle("账号与安全")`；`List(.insetGrouped)` + 分区（每个分区 = 一个 `Section`，标题右侧可带说明小字）：

1. **修改密码**：当前密码 / 新密码（8–64）/ 确认新密码；「两次输入的新密码不一致」；说明「修改后，所有设备都需要重新登录」；
   `auth.changePassword(currentPassword:newPassword:)` 成功 → `app.signOut()` → toast「密码已修改，请重新登录」。
2. **Face ID 解锁**（原生新增）：`Toggle` 绑定 `app.settings.biometricLockEnabled`；说明「开启后每次回到 App 需要通过面容 ID / 密码解锁（不会登出，会话仍然有效）。」。
3. **通行密钥**：`auth.listPasskeys()`；列表（名称或「未命名」+ 添加于 / 最近使用 / 已云备份）+ 删除（确认「删除这把通行密钥？/ {name}删除后该设备将无法免密登录。」）；
   说明「通行密钥在网页端（Safari）里添加，可用于网页端免密登录；这里可以查看与删除。原生端靠长效登录态与 Face ID 解锁保持便捷。」
   （原生注册 / 登录需要 Associated Domains 与正式签名，见 `03 §4`，本次不做。）
4. **全量备份**：说明文案照 Web；「下载全量备份（JSON）」→ `backup.downloadBackup()` → 临时文件 → 本地 Sheet（文件名 + `ShareLink`）；
   toast「全量备份已保存」；「从备份文件恢复」→ `.fileImporter`（JSON）→ > 64MB 提示「备份文件超过 64 MB 上限」→ 确认
   「从备份恢复到当前账本？/「{文件名}」将导入到当前账本；已存在的相同数据自动跳过（可重复执行），预算以备份为准覆盖，成员按账号匹配。此操作不可撤销。」→
   `backup.importBackup(json:)` → 成功 toast「已恢复：账目 N、转账 N、分类 N、账户 N、预算 N、周期 N、体重 N…」（后缀「、已存在跳过 N」「、备注有改动视为同一笔 N」按返回值）→
   `app.usage.track(.backupImport)` + `app.dataChanged()`；下载成功 `track(.backupExport)`。
5. **API Token**（`TokenManagerView`，`TokenManager.vue`）：标题「API Token · iOS 快捷指令等外部工具的访问凭证」+「生成」；
   新 Token 只显示一次：提示「请立即复制保存（仅显示一次）：」+ 等宽文本 + 复制按钮（`UIPasteboard.general.string = token`，toast「已复制」）；
   未复制就再点「生成」→ 确认「当前 Token 已保存？/ 生成新 Token 后，这里将不再显示当前凭证。请确认已复制或手动保存。」；
   列表：`{tokenPrefix}…` + 创建时间 / 最近使用或「未使用」+ 撤销（确认「撤销此 Token？/ 使用此 Token 的快捷指令将无法继续记账。」）；
   空态「还没有 Token。生成后可在 iPhone 快捷指令中使用，配置方法见使用帮助。」

## 家庭成员与邀请 `FamilySettingsView`（`FamilySettingsView.vue`）

* `.navigationTitle("家庭成员与邀请")`；`task`：`try? await app.features.get()` 取 `system.familyMaxMembers`（缺省 2）。
* 家庭卡：家庭名（+ 创建者可见的小字「家庭名称可随时修改」+ 右上铅笔 → 改名 Sheet：家庭名称 ≤ 40，占位「如：我们的小日子」；
  校验「家庭名须为 1–40 字」；`auth.renameFamily(name:)` → `await app.session.refresh()` → toast「家庭名称已更新」）。
* 成员列表：头像（按序号 `Theme.memberOwner / memberPartner`）+ 昵称（自己加「我」chip）+「家庭创建者 / 家庭成员」+ 右侧对勾「共同记账」。
* 邀请区（成员数 < 上限 且 当前用户是创建者）：标题「邀请家人，一起记账」；说明「对方通过链接创建独立账号，即可共享这个账本（n / 上限 位成员）。」；
  按钮「生成邀请链接 / 重新生成邀请」（已有时先确认「重新生成邀请？/ 旧邀请链接会立即失效，新链接有效期为 24 小时。」）→ `auth.createInvitation()`：
  链接只读展示 + 「复制链接」（toast「邀请链接已复制」）+ `ShareLink(item: invitation.url)` + 「有效期至 {时间}，仅可使用一次。」
  失败 → 显示错误并 `session.refresh()`（吞错）。
* 满员：「成员已满员（n 人）。如需扩容，请联系管理员在「系统管理」中调整上限。」；非创建者：「n 位成员，共同记账。邀请由家庭创建者发起。」

## 自检

1. `python -I tools/check_swift.py --only Features/Security`、`Features/Family`：`ERROR 0`、`WARN 0`。
2. `[MISS]`：`SecuritySettingsView`、`FamilySettingsView` 为 0。
3. 逐条核对 `03 §3.10` 的安全 / 家庭条目；文案逐字对照。

## 汇报

按 `docs/04-WORKER-RULES.md` §5。
