# 任务 C2 · README 与交付说明

项目根目录：`D:\workspace\idea\familyBills`

## 必读

1. `docs/00-DEVELOPMENT-PLAN.md`、`docs/01-ARCHITECTURE.md`、`docs/03-MIGRATION-MAP.md`
2. `project.yml`、`.github/workflows/build-ipa.yml`、`FamilyBills/Support/Info.plist`
3. `D:\workspace\idea\jizhang\README.md`（原项目 README，只读参考）

## 目标

在仓库根目录写一份面向项目主人的 `README.md`（中文），让没有看过本编排过程的人也能：本地跑起来、云端出包、安装到手机、知道和 Web 版的差异。

## 你负责的文件

仅 `README.md`（仓库根目录，新建）。

## README 结构

1. **项目简介**：小家账本 iOS——现有 Web 版（Vue 3 + Vant）的 100% 原生 SwiftUI 重构；技术栈（Swift 6、SwiftUI、iOS 26 Liquid Glass、XcodeGen、零第三方依赖、不用 WKWebView）；对接现有后端 `/api`。
2. **目录结构**：`project.yml`、`FamilyBills/{App,Core,DesignSystem,Features,Resources,Support}`、`.github/workflows`、`docs/`（方案文档索引：00–04 与 `specs/`）、`tools/`（两个自检脚本）、`Design/`（图标源文件与生成脚本）。
3. **本地开发**（需要 Apple 芯片的 Mac + macOS 26.6 以上 + Xcode 27；2026-12-10 起由 Xcode 26 切换）：
   ```bash
   brew install xcodegen
   xcodegen generate
   open FamilyBills.xcodeproj      # 选择 FamilyBills scheme，Cmd+R
   ```
   说明 `.xcodeproj` 是生成物、已被 gitignore；新增文件后需重新 `xcodegen generate`。
4. **云端打包（GitHub Actions）**：
   * 推送到 `main`（或手动 Run workflow）→ `Build IPA` → 在运行页底部的 Artifacts 下载 `FamilyBills-unsigned-<run>-<sha>.zip`（解压得 `.ipa`）。
   * 流程：`xcode-27` 镜像（macOS 27 + Xcode 27，iOS 27 SDK；2026-12-10 起由 `macos-latest` + Xcode 26 切换）→ `xcodegen generate` → `xcodebuild` Release（`CODE_SIGNING_ALLOWED=NO`）→ `Payload/` 打包 `.ipa` → 上传。
   * 默认**无签名**，可用于自签工具或 TrollStore；正式签名的扩展位见工作流文件末尾「附录：正式签名」。
   * 只改文档不会触发构建（`paths-ignore`）。
5. **首次配置**：服务器地址（默认 `https://money.wangmazi.net`，登录页「服务器」可改）；登录设备类型为 MOBILE（与同一 Apple ID 下 iPhone 上的 PWA 会话互斥，后端「同类型设备单会话」规则）。
6. **功能对照表**（Web → iOS）：按 `docs/03-MIGRATION-MAP.md` §1 精简成表格；交互转译要点（底部弹层 → Sheet、确认框 → confirmationDialog、FAB → 悬浮玻璃按钮、ECharts → Swift Charts / 自绘、Web Storage → 文件缓存 / UserDefaults）。
7. **与 Web 版的差异（重要）**：
   * 不支持推送（Web Push 依赖浏览器；原生推送需 APNs 与后端改动）；
   * 通行密钥仅支持查看与删除（原生注册 / 登录需 Associated Domains + 正式签名）；
   * 通用链接 `https://<域名>/join/...` 需要 AASA 文件与 Associated Domains 权益；当前支持 `familybills://join/<token>` 与粘贴邀请链接；
   * 新增：Face ID 应用锁；金额打码；外观三态；离线只读缓存与离线写队列（与 Web 等价）。
8. **验证状态**（如实写）：本地无 Xcode，开发阶段用 `tools/check_swift.py --strict` 与 `tools/check_usage.py` 做静态自检；**尚未在真实 Xcode 上编译过**，首次 CI 运行可能暴露编译错误——给出排查步骤（看失败步骤的「编译错误汇总」→ 修复 → 重跑）。
9. **业务规则速览**：照搬原 README「核心业务规则」并补充原生相关约定（金额字符串传输、Cookie 会话 90 天自动续期、`X-Ledger-Client-Protocol: 2`）。

## 要求

* 只写事实；不夸大（例如不要写「已通过编译 / 已在真机运行」）。
* 不包含任何服务器账号、密码、部署 IP 等敏感信息（不要抄 `deploy/服务器部署信息.md` 的内容）。
* Markdown 结构清晰，命令可直接复制。

## 自检与汇报

* 通读一遍，确认与 `project.yml` / 工作流 / `Info.plist` 中的名称、路径、版本号一致。
* 按 `docs/04-WORKER-RULES.md` §5 汇报（文件：`README.md` + 行数）。
