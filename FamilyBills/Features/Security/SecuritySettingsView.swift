import SwiftUI
import LocalAuthentication
import UniformTypeIdentifiers

// 任务 B10 · 账号与安全（移植 Web 端 views/settings/SecuritySettingsView.vue）。
// 分区：修改密码（成功后登出回登录页）/ Face ID 应用锁（原生新增）/ 通行密钥列表与删除
// （原生端不做注册，见 03 §4）/ 全量备份下载与恢复（≤ 64MB，确认后导入，幂等可重复）。
// API Token 区块在 TokenManagerView.swift（移植 TokenManager.vue）。

/// 下载完成的备份文件（本地 Sheet 分享用）
private struct BackupExportFile: Identifiable {
    let url: URL
    let fileName: String

    var id: String { url.absoluteString }
}

/// 已选择、待确认恢复的备份文件
private struct PendingBackupImport {
    let url: URL
    let fileName: String
}

@MainActor
@Observable
final class SecurityModel {
    /// 备份文件大小上限（同 Web 端 file.size > 64 * 1024 * 1024）
    static let maxImportBytes = 64 * 1024 * 1024

    // —— 修改密码 ——
    var currentPassword = ""
    var newPassword = ""
    var confirmPassword = ""
    var passwordError = ""
    var isChangingPassword = false

    // —— 通行密钥 ——
    var passkeys: [PasskeyCredential] = []
    var passkeyBusy = false
    /// 通行密钥列表加载失败信息（空 = 无错误；视图给出重试入口）
    var passkeyLoadError = ""

    // —— 关闭应用锁前的身份验证 ——
    /// 系统验证进行中：开关 binding 在此期间拒绝再次触发，避免连发多个验证弹窗
    var isVerifyingDisable = false

    // —— 全量备份 ——
    var isBackingUp = false
    var isImporting = false
    fileprivate var exportedFile: BackupExportFile?
    /// 非 nil 时弹出恢复确认
    fileprivate var pendingImport: PendingBackupImport?

    var successTick = 0
    var errorTick = 0

    /// 恢复确认弹层正文（Web 端 showConfirmDialog message）
    var importConfirmMessage: String {
        let name = pendingImport?.fileName ?? ""
        return "「" + name + "」将导入到当前账本；已存在的相同数据自动跳过（可重复执行），预算以备份为准覆盖，成员按账号匹配。此操作不可撤销。"
    }

    // MARK: - 修改密码

    @MainActor func changePassword(_ app: AppModel) async {
        guard !isChangingPassword else { return }
        if confirmPassword != newPassword {
            passwordError = "两次输入的新密码不一致"
            errorTick += 1
            return
        }
        if newPassword.count < 8 || newPassword.count > 64 {
            passwordError = "新密码需 8–64 位"
            errorTick += 1
            return
        }
        passwordError = ""
        isChangingPassword = true
        defer { isChangingPassword = false }
        do {
            try await app.services.auth.changePassword(currentPassword: currentPassword, newPassword: newPassword)
            // 改密成功：内存里的密码明文立即清掉（随后登出回登录页）
            wipePasswords()
            successTick += 1
            // 所有会话失效：清本地会话回登录页，再提示（同 Web 端 session.clear → toast）
            await app.signOut()
            app.toast.success("密码已修改，请重新登录")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            passwordError = APIError.message(error)
            errorTick += 1
        }
    }

    // MARK: - 通行密钥

    /// 设备是否设置了锁屏密码。没设的话系统验证无从谈起（unlock 会直接放行），
    /// 应用锁等于没锁，开关要禁用。回前台时经 refreshDeviceAuth() 重查。
    private(set) var deviceAuthAvailable = true

    /// 清空内存中的密码明文（改密成功 / 离开页面时调用）
    func wipePasswords() {
        currentPassword = ""
        newPassword = ""
        confirmPassword = ""
    }

    /// 通行密钥列表；失败不打断其余设置（同 Web 端 catch），但把错误亮出来给重试入口；
    /// 顺带复查锁屏密码状态
    @MainActor func loadPasskeys(_ app: AppModel) async {
        refreshDeviceAuth()
        do {
            let list = try await app.services.auth.listPasskeys()
            passkeys = list
            passkeyLoadError = ""
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            passkeyLoadError = APIError.message(error)
        }
    }

    /// 设备是否设置了锁屏密码。没设的话系统验证无从谈起（unlock 会直接放行），
    /// 应用锁等于没锁，开关要禁用。回前台时重查（可能中途被用户设置/关闭）。
    func refreshDeviceAuth() {
        deviceAuthAvailable = LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    @MainActor func deletePasskey(_ app: AppModel, _ credential: PasskeyCredential) async {
        guard !passkeyBusy else { return }
        passkeyBusy = true
        defer { passkeyBusy = false }
        do {
            try await app.services.auth.deletePasskey(id: credential.id)
            passkeys.removeAll { $0.id == credential.id }
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.show(APIError.message(error))
        }
    }

    // MARK: - 全量备份

    @MainActor func downloadBackup(_ app: AppModel) async {
        guard !isBackingUp else { return }
        isBackingUp = true
        defer { isBackingUp = false }
        do {
            let file = try await app.services.backup.downloadBackup()
            // 唯一前缀：连续导出两份备份 / 默认名撞车时不互相覆盖
            let url = try await file.writeToTempInBackground(
                prefix: "backup" + String(UUID().uuidString.prefix(8)))
            exportedFile = BackupExportFile(url: url, fileName: file.fileName)
            app.usage.track(.backupExport)
            successTick += 1
            app.toast.success("全量备份已保存")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.show(APIError.message(error))
        }
    }

    /// 关闭 Face ID 应用锁前先经系统生物识别/锁屏密码验证，防止拿到已解锁手机即可直接关锁。
    /// 失败即保持锁定（fail closed）：只有「设备没设锁屏密码」这一种情况放行（此时锁形同虚设），
    /// 其余错误（弹窗被系统取消、notInteractive / invalidContext 等）一律不放行并给出提示；
    /// 验证通过后还要复核会话仍在登录态（验证期间可能登录过期 / 被顶下线）
    @MainActor func verifyBeforeDisablingLock(_ app: AppModel) async -> Bool {
        let context = LAContext()
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            if (policyError as? LAError)?.code == .passcodeNotSet {
                return true
            }
            app.toast.show("无法发起身份验证，应用锁保持开启", style: .warning)
            return false
        }
        let verified: Bool = await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "验证身份以关闭应用锁") { success, _ in
                continuation.resume(returning: success)
            }
        }
        guard verified else {
            app.toast.show("身份验证未通过，应用锁保持开启", style: .warning)
            return false
        }
        // await 期间会话可能已变化：不在登录态时不允许再改安全设置
        guard app.session.phase == .signedIn else {
            app.toast.show("登录状态已变化，请重新登录后再关闭应用锁", style: .warning)
            return false
        }
        return true
    }

    /// 文件选择完成：超限直接提示，否则记下待确认。
    /// 安全作用域访问只在预检文件大小时临时开启并立即释放；确认恢复后由 importBackup
    /// 重新 startAccessingSecurityScopedResource（URL 一直保留在 pendingImport 里，不复制不搬移）
    func prepareImport(url: URL, _ app: AppModel) {
        let secured = url.startAccessingSecurityScopedResource()
        defer {
            if secured {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > SecurityModel.maxImportBytes {
            errorTick += 1
            app.toast.show("备份文件超过 64 MB 上限")
            return
        }
        pendingImport = PendingBackupImport(url: url, fileName: url.lastPathComponent)
    }

    @MainActor fileprivate func importBackup(_ target: PendingBackupImport, _ app: AppModel) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        let secured = target.url.startAccessingSecurityScopedResource()
        defer {
            if secured {
                target.url.stopAccessingSecurityScopedResource()
            }
        }
        // 备份最大 64MB：分块读取、超过上限立即中断（防止 FileProvider 返回 0 绕过预检后把超大文件读进内存）
        let data: Data
        do {
            data = try await FileReading.readInBackground(target.url, maxBytes: SecurityModel.maxImportBytes)
        } catch is FileReadingError {
            errorTick += 1
            app.toast.show("备份文件超过 64 MB 上限")
            return
        } catch {
            errorTick += 1
            app.toast.show("备份文件读取失败，请重新选择")
            return
        }
        do {
            let result = try await app.services.backup.importBackup(json: data)
            var message = "已恢复：账目 \(String(result.entries))、转账 \(String(result.transfers))、分类 \(String(result.categories))、账户 \(String(result.accounts))、预算 \(String(result.budgets))、周期 \(String(result.recurring))、体重 \(String(result.weights))"
            if result.skippedExisting > 0 {
                message += "、已存在跳过 \(String(result.skippedExisting))"
            }
            if result.skippedFuzzy > 0 {
                message += "、备注有改动视为同一笔 \(String(result.skippedFuzzy))"
            }
            app.usage.track(.backupImport)
            // 备份会覆盖预算、可能带回新的自定义分类：先作废再重取会话缓存，
            // 否则预算条和分类选择器在下次登录前一直显示恢复前的旧数据
            app.session.invalidateBudget()
            await app.session.loadCategories(force: true)
            await app.session.loadBudget(force: true)
            app.dataChanged(domains: .all)
            successTick += 1
            app.toast.success(message)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            app.toast.show(APIError.message(error))
        }
    }
}

@MainActor
struct SecuritySettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = SecurityModel()
    @State private var showImportPicker = false
    @State private var deletePasskeyTarget: PasskeyCredential?

    var body: some View {
        @Bindable var model = model
        @Bindable var settings = app.settings
        List {
            passwordSection
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "faceid")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Toggle("Face ID 解锁", isOn: biometricLockBinding)
                        .tint(Theme.primary)
                        .disabled(!model.deviceAuthAvailable || model.isVerifyingDisable)
                }
            } footer: {
                Text(model.deviceAuthAvailable
                     ? "开启后每次回到 App 需要通过面容 ID / 密码解锁（不会登出，会话仍然有效）。"
                     : "这台设备还没有设置锁屏密码，暂时无法使用 Face ID 解锁。")
                    .padding(.bottom, 6)
            }
            passkeySection
            backupSection
            TokenManagerView()
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(Route.security.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.loadPasskeys(app)
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .sensoryFeedback(.selection, trigger: settings.biometricLockEnabled)
        .onChange(of: scenePhase) { _, phase in
            // 回前台重查锁屏密码状态：可能在中途被设置或关闭；
            // 离开前台（进后台 / 被遮罩）即清密码明文：未提交的输入不在内存里过夜
            if phase == .active {
                model.refreshDeviceAuth()
            } else {
                model.wipePasswords()
            }
        }
        .onChange(of: model.currentPassword) { _, _ in
            clampPassword($model.currentPassword)
        }
        .onChange(of: model.newPassword) { _, _ in
            clampPassword($model.newPassword)
        }
        .onChange(of: model.confirmPassword) { _, _ in
            clampPassword($model.confirmPassword)
        }
        .onDisappear {
            // 离开页面即清密码明文：未提交的输入不在内存里过夜
            model.wipePasswords()
        }
        .sheet(item: $model.exportedFile) { file in
            BackupExportSheet(file: file)
        }
        .fileImporter(isPresented: $showImportPicker, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result {
                model.prepareImport(url: url, app)
            } else if case .failure(let error) = result {
                if let cocoa = error as? CocoaError, cocoa.code == .userCancelled { return }
                model.errorTick += 1
                app.toast.show("备份文件选择失败，请重试")
            }
        }
        .confirmationDialog("从备份恢复到当前账本？", isPresented: importConfirmPresented, titleVisibility: .visible) {
            Button("开始恢复", role: .destructive) {
                if let target = model.pendingImport {
                    Task { await model.importBackup(target, app) }
                }
                model.pendingImport = nil
            }
            Button("取消", role: .cancel) {
                model.pendingImport = nil
            }
        } message: {
            Text(model.importConfirmMessage)
        }
        .confirmationDialog("删除这把通行密钥？", isPresented: deletePasskeyPresented, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let target = deletePasskeyTarget {
                    Task { await model.deletePasskey(app, target) }
                }
                deletePasskeyTarget = nil
            }
            Button("取消", role: .cancel) {
                deletePasskeyTarget = nil
            }
        } message: {
            Text(passkeyDeleteMessage)
        }
    }

    // MARK: - 确认弹层绑定

    /// 三个密码输入框统一限长 64 位
    private func clampPassword(_ text: Binding<String>) {
        if text.wrappedValue.count > 64 {
            text.wrappedValue = String(text.wrappedValue.prefix(64))
        }
    }

    private var importConfirmPresented: Binding<Bool> {
        Binding(
            get: { model.pendingImport != nil },
            set: { if !$0 { model.pendingImport = nil } }
        )
    }

    private var deletePasskeyPresented: Binding<Bool> {
        Binding(
            get: { deletePasskeyTarget != nil },
            set: { if !$0 { deletePasskeyTarget = nil } }
        )
    }

    private var passkeyDeleteMessage: String {
        let name = deletePasskeyTarget?.name ?? "未命名"
        return name + "删除后该设备将无法免密登录。"
    }

    // MARK: - 修改密码

    @ViewBuilder
    private var passwordSection: some View {
        @Bindable var model = model
        Section {
            VStack(alignment: .leading, spacing: 12) {
                passwordField("当前密码", placeholder: "请输入当前密码", text: $model.currentPassword)
                passwordField("新密码", placeholder: "8–64 位", text: $model.newPassword)
                passwordField("确认新密码", placeholder: "8–64 位", text: $model.confirmPassword)
                if !model.passwordError.isEmpty {
                    Text(model.passwordError)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                AsyncActionButton(
                    title: model.isChangingPassword ? "修改中…" : "确认修改密码",
                    busy: model.isChangingPassword,
                    disabled: model.currentPassword.isEmpty || model.newPassword.isEmpty
                        || model.confirmPassword.isEmpty
                ) {
                    Task { await model.changePassword(app) }
                }
            }
            .padding(.vertical, 4)
        } header: {
            SectionHeader(title: "修改密码", caption: "修改后，所有设备都需要重新登录")
        }
    }

    private func passwordField(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            SecureField(placeholder, text: text)
                .font(.body)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(Theme.insetBackground)
                )
        }
    }

    // MARK: - 通行密钥

    @ViewBuilder
    private var passkeySection: some View {
        Section {
            ForEach(model.passkeys) { item in
                passkeyRow(item)
            }
            if model.passkeys.isEmpty, model.passkeyLoadError.isEmpty {
                Text("还没有通行密钥。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
            }
            if !model.passkeyLoadError.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("通行密钥列表没加载出来：" + model.passkeyLoadError)
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        Task { await model.loadPasskeys(app) }
                    } label: {
                        Text("重试")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primary)
                            .frame(minWidth: 44, minHeight: 30, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            SectionHeader(title: "通行密钥",
                          caption: "通行密钥在网页端（Safari）里添加，可用于网页端免密登录；这里可以查看与删除。原生端靠长效登录态与 Face ID 解锁保持便捷。")
        }
    }

    private func passkeyRow(_ item: PasskeyCredential) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "key.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name ?? "未命名")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                    .lineLimit(1)
                Text(passkeyMeta(item))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                deletePasskeyTarget = item
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.danger)
            .disabled(model.passkeyBusy)
            .accessibilityLabel("删除通行密钥 " + (item.name ?? "未命名"))
        }
        .padding(.vertical, 2)
    }

    /// 添加于 yyyy-MM-dd[ · 最近使用 yyyy-MM-dd][ · 已云备份]（同 Web 端 slice(0, 10)）
    private func passkeyMeta(_ item: PasskeyCredential) -> String {
        var text = "添加于 " + LedgerDate.string(from: item.createdAt)
        if let lastUsedAt = item.lastUsedAt {
            text += " · 最近使用 " + LedgerDate.string(from: lastUsedAt)
        }
        if item.backedUp {
            text += " · 已云备份"
        }
        return text
    }

    // MARK: - 全量备份

    @ViewBuilder
    private var backupSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("备份包含账目（含已删除）、转账、账户、预算（默认层与逐月层）、自定义分类、周期账单、待收回与体重记录；不含密码、API 令牌与聊天记录。建议大改动前或定期保存一份。")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                AsyncActionButton(
                    title: model.isBackingUp ? "正在生成…" : "下载全量备份（JSON）",
                    busy: model.isBackingUp,
                    disabled: model.isImporting
                ) {
                    Task { await model.downloadBackup(app) }
                }
                // 恢复接口是管理员能力（服务端二次校验）：非管理员直接不展示入口
                if app.session.user?.admin == true {
                    AsyncActionButton(
                        title: model.isImporting ? "恢复中…" : "从备份文件恢复",
                        style: .secondary,
                        busy: model.isImporting,
                        disabled: model.isBackingUp
                    ) {
                        showImportPicker = true
                    }
                    Text("已存在的相同数据自动跳过，可重复执行；成员需先按备份内账号邀请加入。")
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
        } header: {
            SectionHeader(title: "全量备份", caption: "家庭财务数据的完整 JSON 快照（含回收站与逐月预算）")
        }
    }

    /// 关闭应用锁前需通过生物识别 / 锁屏密码验证；开启无需再次验证。
    /// 验证在途时开关整体禁用（视觉 + 事件都拦），避免叠出多个系统验证弹窗
    private var biometricLockBinding: Binding<Bool> {
        Binding(
            get: { app.settings.biometricLockEnabled },
            set: { next in
                if next {
                    app.settings.biometricLockEnabled = true
                } else {
                    // 系统验证在途时拒绝再次触发：连点开关会叠出多个验证弹窗
                    guard !model.isVerifyingDisable else {
                        model.errorTick += 1
                        return
                    }
                    model.isVerifyingDisable = true
                    Task {
                        let verified = await model.verifyBeforeDisablingLock(app)
                        model.isVerifyingDisable = false
                        if verified {
                            app.settings.biometricLockEnabled = false
                        } else {
                            model.errorTick += 1
                        }
                    }
                }
            }
        )
    }
}

/// 下载完成的本地 Sheet：文件名 + 系统分享（同 B1 的 ExportSheet）
@MainActor
private struct BackupExportSheet: View {
    let file: BackupExportFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Theme.primary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("文件已就绪")
                            .font(.headline)
                            .foregroundStyle(Theme.textHeading)
                        Text(file.fileName)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                }
                ShareLink(item: file.url) {
                    Text("分享 / 存储到「文件」")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(Theme.onPrimary)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
            }
            .padding(18)
            .navigationTitle("全量备份")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .onDisappear {
            // 临时落盘的备份随弹层关闭清理（分享扩展已拿到自己的副本/句柄）
            StorageProtection.removeTemporaryFile(file.url)
        }
    }
}
