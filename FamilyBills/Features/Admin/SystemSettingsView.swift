import SwiftUI

// 任务 B11 · 系统管理（移植 Web 端 views/settings/SystemSettingsView.vue）。
// 仅管理员（服务端二次校验，ADMIN_REQUIRED → 无权限态）：运行时开关 + 家庭人数上限、
// 注册邀请码、用量总览、每日备份心跳与恢复演练、自动化任务、功能使用度。
// 设置加载失败可重试；用量 / 自动化清单 / 功能使用度任一失败不影响其它面板。

/// restoreDrillLast（JSON 字符串）→ RestoreDrill；解析失败按「还没有演练记录」处理
private enum RestoreDrillParser {
    static func parse(_ raw: String?) -> RestoreDrill? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(RestoreDrill.self, from: data)
    }
}

@MainActor
@Observable
final class SystemSettingsModel {
    /// 功能键 → 中文名（照 Web 端 featureUsageLabel）
    static let featureUsageLabels: [String: String] = [
        "entry.create": "记一笔", "transfer.create": "内部转账", "entry.recognize": "截图识别",
        "chat.message": "聊天", "chat.attachment": "聊天附件", "offline.enqueue": "离线暂存",
        "offline.replay": "离线同步", "passkey.login": "通行密钥登录", "backup.export": "备份导出",
        "backup.import": "备份恢复", "tag.manage": "标签管理", "export.file": "文件导出",
        "recurring.advance": "周期立即记账", "statement.generate": "对账单生成", "csv.import": "账单 CSV 导入",
    ]

    var isLoading = false
    var loadError = ""
    /// ADMIN_REQUIRED：服务端判定无管理员权限
    var denied = false
    var isSaving = false
    var inviteBusy = false
    /// 用量总览重试进行中（与整页加载互斥）
    var usageBusy = false
    /// 自动化清单重试进行中（与整页加载互斥）
    var autoTasksBusy = false
    /// 保存运行时开关失败的错误（switchesSection 内展示）
    var settingsError = ""
    /// 邀请码生成 / 清除失败的错误（inviteSection 内展示）
    var inviteError = ""
    var successTick = 0
    var errorTick = 0

    // —— 运行时开关草稿（保存成功后以服务端返回为准）——
    var registrationOpen = false
    var weeklyReportEnabled = false
    var dueReminderEnabled = false
    var automationEnabled = false
    var maxDraft = ""

    // —— 注册邀请码 ——
    var inviteCode = ""

    // —— 用量总览 ——
    var usage: UsageOverview?
    var usageError = false

    // —— 每日备份 ——
    var backupHeartbeat = ""
    var restoreDrill: RestoreDrill?

    // —— 自动化任务 ——
    var autoTasks: [AutomationTask] = []
    /// 自动化清单加载失败（可重试）
    var autoTasksError = false
    /// 正在运行的 task 键；空串 = 空闲（同一时刻只跑一个）
    var autoRunning = ""

    // —— 功能使用度 ——
    var featureUsage: [FeatureUsageRow] = []

    var settings: AdminSettings?
    var usageRows: [FeatureUsageRow] { featureUsage }
    @ObservationIgnored private var gate = GenerationGate()

    // MARK: - 加载

    /// 首次进入与「重试」：设置 + 用量 + 自动化清单 + 功能使用度并发拉取（支持取消传播与竞态保护）
    @MainActor func loadAll(_ app: AppModel) async {
        // 非管理员不再发任何管理请求：本地账号表就能判定，服务端反正也会拒
        guard app.session.user?.admin == true else {
            denied = true
            loadError = ""
            isLoading = false
            return
        }
        let request = gate.next()
        let settingsTask = Task { try await app.services.admin.settings() }
        let usageTask = Task { try await app.services.admin.overview() }
        let autoTask = Task { try await app.services.admin.automationTasks() }
        let featureTask = Task { try? await app.services.admin.featureUsage() }
        defer {
            settingsTask.cancel()
            usageTask.cancel()
            autoTask.cancel()
            featureTask.cancel()
            if gate.isCurrent(request) {
                isLoading = false
            }
        }

        isLoading = true
        loadError = ""
        denied = false
        do {
            let loaded = try await settingsTask.value
            guard gate.isCurrent(request) else { return }
            settings = loaded
            apply(loaded)
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if (error as? APIError)?.code == "ADMIN_REQUIRED" {
                // 无权限即止：defer 已取消其余三个在途请求，不再逐个撞 ADMIN_REQUIRED
                denied = true
                return
            }
            // 设置是整页的基础（开关 / 邀请码都在它之下）：加载失败直接停在错误态给重试，
            // 不再往下展示只有用量 / 自动化的半页
            loadError = APIError.message(error)
            return
        }

        usageError = false
        do {
            let loadedUsage = try await usageTask.value
            guard gate.isCurrent(request) else { return }
            usage = loadedUsage
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled != true {
                usageError = true
            }
        }

        do {
            let loadedAuto = try await autoTask.value
            guard gate.isCurrent(request) else { return }
            autoTasks = loadedAuto
            autoTasksError = false
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled != true {
                autoTasksError = true
            }
        }
        if let rows = await featureTask.value, gate.isCurrent(request) {
            featureUsage = Array(rows.prefix(14))
        }
    }

    /// 用量总览失败只置 usageError，不影响其它面板。
    /// 代数守卫 + 忙标记：快速连点重试只保留最新一次的结果；期间丢了管理员权限（ADMIN_REQUIRED）
    /// 时整页切到无权限态
    @MainActor func loadUsage(_ app: AppModel) async {
        guard !usageBusy else { return }
        let request = gate.next()
        let task = Task { try await app.services.admin.overview() }
        usageBusy = true
        defer {
            task.cancel()
            if gate.isCurrent(request) {
                usageBusy = false
            }
        }
        usageError = false
        do {
            let loadedUsage = try await task.value
            guard gate.isCurrent(request) else { return }
            usage = loadedUsage
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if (error as? APIError)?.code == "ADMIN_REQUIRED" {
                denied = true
                return
            }
            usageError = true
        }
    }

    /// 自动化清单失败置 autoTasksError（页内可重试）；代数守卫与 ADMIN_REQUIRED 处理同 loadUsage
    @MainActor func loadAutoTasks(_ app: AppModel) async {
        guard !autoTasksBusy else { return }
        let request = gate.next()
        let task = Task { try await app.services.admin.automationTasks() }
        autoTasksBusy = true
        defer {
            task.cancel()
            if gate.isCurrent(request) {
                autoTasksBusy = false
            }
        }
        do {
            let loadedAuto = try await task.value
            guard gate.isCurrent(request) else { return }
            autoTasks = loadedAuto
            autoTasksError = false
        } catch {
            guard gate.isCurrent(request) else { return }
            if (error as? APIError)?.isCancelled == true { return }
            if (error as? APIError)?.code == "ADMIN_REQUIRED" {
                denied = true
                return
            }
            autoTasksError = true
        }
    }

    private func apply(_ loaded: AdminSettings) {
        registrationOpen = loaded.registrationOpen
        weeklyReportEnabled = loaded.weeklyReportEnabled
        dueReminderEnabled = loaded.dueReminderEnabled
        automationEnabled = loaded.automationEnabled
        maxDraft = String(loaded.familyMaxMembers)
        inviteCode = loaded.inviteCode ?? ""
        backupHeartbeat = loaded.backupLastDailyAt ?? ""
        restoreDrill = RestoreDrillParser.parse(loaded.restoreDrillLast)
    }

    // MARK: - 保存设置

    @MainActor func save(_ app: AppModel) async {
        guard !isSaving else { return }
        let trimmed = maxDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let maxMembers = Int(trimmed), maxMembers >= 2, maxMembers <= 100 else {
            settingsError = "家庭人数上限须为 2–100 的整数"
            errorTick += 1
            return
        }
        isSaving = true
        settingsError = ""
        defer { isSaving = false }
        do {
            let saved = try await app.services.admin.updateSettings(AdminSettingsUpdate(
                registrationOpen: registrationOpen,
                familyMaxMembers: maxMembers,
                weeklyReportEnabled: weeklyReportEnabled,
                dueReminderEnabled: dueReminderEnabled,
                automationEnabled: automationEnabled))
            apply(saved)
            app.features.invalidate()
            successTick += 1
            app.toast.success("系统设置已保存")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            settingsError = APIError.message(error)
            errorTick += 1
        }
    }

    // MARK: - 注册邀请码

    /// 生成 8 位邀请码并直接保存（服务端生成，重新生成即作废旧码）
    @MainActor func generateInviteCode(_ app: AppModel) async {
        guard !inviteBusy else { return }
        inviteBusy = true
        inviteError = ""
        defer { inviteBusy = false }
        do {
            let result = try await app.services.admin.generateInviteCode()
            inviteCode = result.inviteCode
            app.features.invalidate()
            successTick += 1
            app.toast.success("已生成新邀请码，旧码同时作废")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            inviteError = APIError.message(error)
            errorTick += 1
        }
    }

    /// 清除邀请码：注册回到无门槛（成功配额仍生效）
    @MainActor func clearInviteCode(_ app: AppModel) async {
        guard !inviteBusy else { return }
        inviteBusy = true
        inviteError = ""
        defer { inviteBusy = false }
        do {
            let saved = try await app.services.admin.clearInviteCode()
            inviteCode = saved.inviteCode ?? ""
            app.features.invalidate()
            successTick += 1
            app.toast.success("邀请码已清除，注册不再需要邀请码")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            inviteError = APIError.message(error)
            errorTick += 1
        }
    }

    // MARK: - 自动化任务

    @MainActor func runAutomation(_ task: String, _ app: AppModel) async {
        guard autoRunning.isEmpty else { return }
        autoRunning = task
        defer { autoRunning = "" }
        do {
            try await app.services.admin.runAutomationTask(task)
            successTick += 1
            app.toast.success("已触发（结果看服务日志 / 推送）")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.show(APIError.message(error))
        }
    }

    // MARK: - 附件存储文案（B / KB / MB / GB，同 Web 端 attachmentText）

    var attachmentText: String {
        guard let usage else { return "—" }
        let bytes = Double(usage.attachmentBytes)
        let kilo = 1024.0
        if bytes >= kilo * kilo * kilo {
            return String(format: "%.1f GB", bytes / kilo / kilo / kilo)
        }
        if bytes >= kilo * kilo {
            return String(format: "%.1f MB", bytes / kilo / kilo)
        }
        if bytes >= kilo {
            return String(format: "%.1f KB", bytes / kilo)
        }
        return String(usage.attachmentBytes)
    }
}

@MainActor
struct SystemSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = SystemSettingsModel()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 邀请码动作的确认弹层（重新生成会作废旧码、清除会放开注册，都不该一触即发）
    @State private var showGenerateConfirm = false
    @State private var showClearConfirm = false
    /// 待确认立即运行的自动化任务（会真实执行一次，不该一触即发）
    @State private var automationTarget: AutomationTask?

    var body: some View {
        List {
            if model.denied {
                Section {
                    AsyncStateView(kind: .error, title: "没有管理员权限",
                                   message: "系统管理仅对管理员账号开放。")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } else if model.isLoading && model.settings == nil {
                Section {
                    AsyncStateView(kind: .loading, title: "正在加载系统设置")
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } else if model.settings != nil {
                switchesSection
                inviteSection
                usageSection
                backupSection
                automationSection
                featureUsageSection
            } else if !model.loadError.isEmpty {
                errorSection
            } else {
                // 兜底：加载被取消（切页 / 登出）后四个状态都不成立，白屏改可重试
                Section {
                    AsyncStateView(kind: .error, title: "加载被中断",
                                   message: "页面还没加载完就中断了，点「重新加载」再试一次。",
                                   actionTitle: "重新加载",
                                   action: { Task { await model.loadAll(app) } })
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
        .confirmationDialog("重新生成邀请码？", isPresented: $showGenerateConfirm,
                            titleVisibility: .visible) {
            Button("重新生成（旧码作废）") {
                Task { await model.generateInviteCode(app) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前邀请码会立即作废，用旧码注册的人将无法再通过。")
        }
        .confirmationDialog("清除邀请码？", isPresented: $showClearConfirm,
                            titleVisibility: .visible) {
            Button("清除邀请码", role: .destructive) {
                Task { await model.clearInviteCode(app) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后任何人都能注册，不再需要邀请码（成功后的注册配额仍然生效）。")
        }
        .confirmationDialog("立即运行这个任务？", isPresented: runAutomationPresented,
                            titleVisibility: .visible) {
            Button("立即运行", role: .destructive) {
                if let target = automationTarget {
                    Task { await model.runAutomation(target.task, app) }
                }
                automationTarget = nil
            }
            Button("取消", role: .cancel) {
                automationTarget = nil
            }
        } message: {
            Text(automationConfirmMessage)
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Route.system.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadAll(app) }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .onChange(of: model.maxDraft) { _, newValue in
            if newValue.count > 3 {
                model.maxDraft = String(newValue.prefix(3))
            }
        }
    }

    // MARK: - 加载失败 + 重试

    private var runAutomationPresented: Binding<Bool> {
        Binding(
            get: { automationTarget != nil },
            set: { if !$0 { automationTarget = nil } }
        )
    }

    private var automationConfirmMessage: String {
        let label = automationTarget?.label ?? "该任务"
        return "「" + label + "」会立即在服务器上执行一次（幂等锚点兜底，重复触发安全），结果请看服务日志 / 推送。"
    }

    private var errorSection: some View {
        Section {
            AsyncStateView(kind: .error, title: "系统设置加载失败",
                           message: model.loadError,
                           actionTitle: "重试",
                           action: {
                               Task { await model.loadAll(app) }
                           })
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    // MARK: - 运行时开关

    private var switchesSection: some View {
        @Bindable var model = model
        return Section {
            toggleRow(title: "开放注册", isOn: $model.registrationOpen,
                      hint: "开启后，任何人都能在登录页注册并创建自己的新账本；关闭后仅限邀请加入。")
            toggleRow(title: "周报推送", isOn: $model.weeklyReportEnabled,
                      hint: "每周一早上推送上周家庭收支摘要（上周无支出则不推），点开直达统计页。")
            toggleRow(title: "到期提醒", isOn: $model.dueReminderEnabled,
                      hint: "服务器推送给全家的到期提醒：周期账单与信用卡还款日提前 3 天、1 天各推一次（信用卡还款日当天再提醒一次），点开直达对应页面。iPhone 本机的提醒是另一套，在到期前 1 天上午 9 点，去「通知与提醒」设置。")
            toggleRow(title: "自动化推送总闸", isOn: $model.automationEnabled,
                      hint: "每月复盘摘要自动生成并推送（消耗 AI 额度）、当天没记账的 21:30 轻提醒、元旦推送上一年度报告。关闭后以上全部静默。")
            maxMembersField
            if !model.settingsError.isEmpty {
                Text(model.settingsError)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            saveButton
        } header: {
            SectionHeader(title: "运行时开关", caption: "改完点击保存立即生效，无需重启服务")
        }
    }

    private func toggleRow(title: String, isOn: Binding<Bool>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: isOn)
                .tint(Theme.primary)
                .disabled(model.isSaving)
            Text(hint)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    private var maxMembersField: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            Text("家庭人数上限（2–100）")
                .font(.subheadline)
                .foregroundStyle(Theme.text)
            TextField("2–100", text: $model.maxDraft)
                .keyboardType(.numberPad)
                .font(.body.monospacedDigit())
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(Theme.insetBackground)
                )
            Text("每个家庭可邀请的成员总数；已经加入的成员不受调整影响。")
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var saveButton: some View {
        AsyncActionButton(
            title: model.isSaving ? "保存中…" : "保存设置",
            style: .primary,
            busy: model.isSaving,
            disabled: model.inviteBusy
        ) {
            KeyboardHelper.dismiss()
            Task { await model.save(app) }
        }
    }

    // MARK: - 注册邀请码

    private var inviteSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("当前邀请码")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                if model.inviteCode.isEmpty {
                    Text("未设置——注册不要求邀请码")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(model.inviteCode)
                        .font(.body.monospaced())
                        .tracking(2)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                }
                if !model.inviteError.isEmpty {
                    Text(model.inviteError)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    Button {
                        showGenerateConfirm = true
                    } label: {
                        HStack(spacing: 8) {
                            if model.inviteBusy {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(model.inviteCode.isEmpty ? "生成邀请码" : "重新生成")
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.glass)
                    .disabled(model.inviteBusy || model.isSaving)
                    if !model.inviteCode.isEmpty {
                        Button {
                            showClearConfirm = true
                        } label: {
                            Text("清除")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.glass)
                        .foregroundStyle(Theme.danger)
                        .disabled(model.inviteBusy || model.isSaving)
                        .accessibilityLabel("清除邀请码")
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            SectionHeader(title: "注册邀请码", caption: "设置后注册须填写邀请码；清空后开放注册（配额仍生效）")
        }
    }

    // MARK: - 用量总览

    private var usageSection: some View {
        Section {
            if model.usageError && model.usage == nil {
                AsyncStateView(kind: .error, title: "用量数据加载失败",
                               message: "管理页其余功能不受影响。",
                               actionTitle: "重新加载",
                               action: { Task { await model.loadUsage(app) } })
            } else if let usage = model.usage {
                LazyVGrid(columns: usageColumns, spacing: 8) {
                    usageCard(String(usage.families), label: "家庭")
                    usageCard(String(usage.users), label: "用户")
                    usageCard(String(usage.entries), label: "账目（近 30 天 +\(String(usage.entriesLast30d))）")
                    usageCard(String(usage.chatMessages), label: "聊天消息")
                    usageCard(model.attachmentText, label: "附件存储")
                    usageCard(String(usage.pushSubscriptions), label: "推送订阅")
                    usageCard(String(usage.statements), label: "对账单")
                    usageCard("\(String(usage.glm.maxPerFamilyPerWindow)) 次/户",
                              label: "识别额度（窗口已用 \(String(usage.glm.usedTotal))）")
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        } header: {
            SectionHeader(title: "用量总览", caption: "公开化灰度期观测：注册、账目与消耗的当下快照")
        }
    }

    /// 常规两列、宽屏四列（同 Web 端栅格）；辅助字号降为单列
    private var usageColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: 8)]
        }
        return [GridItem(.adaptive(minimum: 150), spacing: 8)]
    }

    private func usageCard(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(Theme.textHeading)
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.subtleBackground)
        )
    }

    // MARK: - 每日备份

    private var backupSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if model.backupHeartbeat.isEmpty {
                    Text("还没有心跳记录——今日 03:30 首次备份成功后出现。")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("\(Text("最近一次成功：").foregroundColor(Theme.textSecondary))\(Text(heartbeatHead).foregroundColor(Theme.textHeading))\(Text("（断档超 26 小时会推送告警）").foregroundColor(Theme.textSecondary))")
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                drillLine
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        } header: {
            SectionHeader(title: "每日备份", caption: "服务器 03:30 自动备份（数据库 + 附件，保留 14 天）")
        }
    }

    /// 同 Web 端 slice(0, 16).replace('T', ' ')
    private var heartbeatHead: String {
        String(model.backupHeartbeat.prefix(16)).replacingOccurrences(of: "T", with: " ")
    }

    /// iOS 26 起弃用 Text + Text 拼接：各段保留配色，合成单条 Text 插值
    private var drillLine: Text {
        let lead = Text("恢复演练：每周日自动把最新备份恢复到临时库验证——")
            .foregroundColor(Theme.textSecondary)
        guard let drill = model.restoreDrill else {
            return Text("\(lead)\(Text("还没有演练记录（周日 04:35 首跑）").foregroundColor(Theme.textSecondary))")
        }
        if drill.status == "ok" {
            let dateText = String((drill.date ?? "").prefix(8))
            let entriesText = drill.entries.map { String($0) } ?? "?"
            return Text("\(lead)\(Text("上次成功（" + dateText + "，" + entriesText + " 条）").foregroundColor(Theme.income))\(Text("，失败会推送告警").foregroundColor(Theme.textSecondary))")
        }
        return Text("\(lead)\(Text("上次失败：" + (drill.error ?? "未知原因")).foregroundColor(Theme.danger))\(Text("，失败会推送告警").foregroundColor(Theme.textSecondary))")
    }

    // MARK: - 自动化任务

    private var automationSection: some View {
        Section {
            if model.autoTasks.isEmpty && model.autoTasksError {
                ErrorBanner(message: "自动化任务清单加载失败。",
                            actionTitle: "重新加载",
                            action: {
                                Task { await model.loadAutoTasks(app) }
                            })
            } else if model.autoTasks.isEmpty {
                Text("任务清单加载中或不可用。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
            } else {
                ForEach(model.autoTasks) { item in
                    HStack(alignment: .center, spacing: 10) {
                        Text(item.label)
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button {
                            automationTarget = item
                        } label: {
                            HStack(spacing: 6) {
                                if model.autoRunning == item.task {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(model.autoRunning == item.task ? "运行中…" : "立即运行")
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.primary)
                        .disabled(model.autoRunning != "" || model.autoTasksBusy)
                        .accessibilityLabel("立即运行 " + item.label)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            SectionHeader(title: "自动化任务", caption: "立即运行一次（幂等锚点兜底，重复触发安全）")
        }
    }

    // MARK: - 功能使用度

    private var featureUsageSection: some View {
        Section {
            if model.usageRows.isEmpty {
                Text("暂无数据——使用各功能后逐月积累。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
            } else if dynamicTypeSize.isAccessibilitySize {
                // 辅助功能大字号：固定列宽放不下，改为每行纵向堆叠（自带月份与天数说明）
                ForEach(model.usageRows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SystemSettingsModel.featureUsageLabels[row.feature] ?? row.feature)
                            .font(.footnote)
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(row.month + " · 活跃 " + String(row.days) + " 天")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            } else {
                usageHeaderRow
                ForEach(model.usageRows) { row in
                    HStack(alignment: .center, spacing: 8) {
                        Text(SystemSettingsModel.featureUsageLabels[row.feature] ?? row.feature)
                            .font(.footnote)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.month)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 64, alignment: .leading)
                        Text(String(row.days))
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }
        } header: {
            SectionHeader(title: "功能使用度", caption: "活跃天/月：哪天用过记一天，指导功能去留")
        }
    }

    private var usageHeaderRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("功能")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("月份")
                .frame(width: 64, alignment: .leading)
            Text("活跃天")
                .frame(width: 48, alignment: .trailing)
        }
        .font(.caption)
        .foregroundStyle(Theme.textMuted)
    }
}
