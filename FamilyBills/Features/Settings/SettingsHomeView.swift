import SwiftUI

// 任务 A7 · 「我的」首页（移植 Web 端 views/SettingsView.vue）
// 方案 A：入口列表 + 用户卡原地展开改昵称；管理器全部下沉到 /settings/* 子页。
// 分类 / 预算摘要走 SessionStore；周期账单 / 账户计数在本页各请求一次（失败保留「加载中」不报错）。

/// 「我的」首页计数摘要缓存（键 settings-counts:<familyId>；仅本文件内使用）
private struct SettingsCountsCacheFile: Codable {
    let recurringCount: Int
    let accountCount: Int
}

@MainActor
@Observable
final class SettingsHomeModel {
    var nickname = ""
    /// nil = 尚未请求成功 → 显示「加载中」
    var recurringCount: Int?
    var accountCount: Int?
    var isSavingProfile = false
    var isLoggingOut = false
    var profileError = ""
    var successTick = 0
    var errorTick = 0
    /// 入口计数最近一轮请求失败（且无缓存可显）：行尾从「加载中」换成失败提示，不再永远转圈
    var countsLoadFailed = false
    @ObservationIgnored private var loadedOnce = false
    /// 上次拉计数的领域版本键（accounts:recurring）：无关领域变化不重复发起两笔计数请求
    @ObservationIgnored private var loadedCountsKey: String?
    /// 竞态守卫：旧一轮 load 未返回时不允许它覆盖新一轮的结果
    @ObservationIgnored private var generation = 0

    /// 从离线缓存同步预填昵称与入口计数（SWR：切到「我的」即显，不闪「加载中」）
    @MainActor func hydrateFromCache(_ app: AppModel) {
        if nickname.isEmpty {
            nickname = app.session.user?.nickname ?? ""
        }
        guard recurringCount == nil || accountCount == nil,
              let familyId = app.session.family?.id else { return }
        guard let cached = app.offlineCache.load(
            SettingsCountsCacheFile.self,
            key: "settings-counts:\(String(familyId))"
        ) else { return }
        if recurringCount == nil {
            recurringCount = cached.data.recurringCount
        }
        if accountCount == nil {
            accountCount = cached.data.accountCount
        }
    }

    /// 初次与 app.revision 变化时刷新摘要值（task(id:) 首次出现也会执行）
    @MainActor func load(_ app: AppModel) async {
        guard app.session.current != nil else { return }
        generation += 1
        let request = generation
        hydrateFromCache(app)
        var categoriesTask: Task<Void, Never>?
        var budgetTask: Task<Void, Never>?
        // 首次之外，分类 / 预算仍为空（上次加载失败）时也重试，而不是永远空着
        if !loadedOnce || app.session.categories.isEmpty || app.session.budgetCategories.isEmpty {
            loadedOnce = true
            categoriesTask = Task { await app.session.loadCategories() }
            budgetTask = Task { await app.session.loadBudget() }
        }
        let currentCountsKey = String(app.revisions.accounts) + ":" + String(app.revisions.recurring)
        if currentCountsKey != loadedCountsKey {
            loadedCountsKey = currentCountsKey
            // 两笔计数请求与分类/预算全并发：网络等待重叠，互不阻塞，取消自动传播
            let recurringTask = Task { try await app.services.recurring.list() }
            let accountsTask = Task { try await app.services.accounts.list() }
            defer {
                recurringTask.cancel()
                accountsTask.cancel()
            }
            let recurringList = try? await recurringTask.value
            guard request == generation else { return }
            if let list = recurringList {
                recurringCount = list.filter { $0.active }.count
            }
            let accountList = try? await accountsTask.value
            guard request == generation else { return }
            if let list = accountList {
                accountCount = list.filter { !$0.archived }.count
            }
            // 两笔请求本轮都拿到结果才回写离线缓存，
            // 避免把「旧缓存 + 半新值」的混合当成最新计数存回去
            if let recurring = recurringList, let accounts = accountList,
               let familyId = app.session.family?.id {
                app.offlineCache.save(
                    SettingsCountsCacheFile(
                        recurringCount: recurring.filter { $0.active }.count,
                        accountCount: accounts.filter { !$0.archived }.count),
                    key: "settings-counts:\(String(familyId))"
                )
            }
            if recurringList == nil || accountList == nil {
                // 任一失败（含被取消）：放开版本记号，下个周期重试；行尾提示改为失败而不是永远「加载中」
                loadedCountsKey = nil
                countsLoadFailed = true
            } else {
                countsLoadFailed = false
            }
        }
        await categoriesTask?.value
        await budgetTask?.value
    }

    @MainActor func saveProfile(_ app: AppModel) async {
        guard !isSavingProfile else { return }
        isSavingProfile = true
        profileError = ""
        defer { isSavingProfile = false }
        do {
            let session = try await app.services.auth.updateProfile(
                nickname: nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            app.session.setSession(session)
            nickname = session.user.nickname
            successTick += 1
            app.toast.success("昵称已更新")
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            errorTick += 1
            profileError = APIError.message(error)
        }
    }

    @MainActor func signOut(_ app: AppModel) async {
        guard !isLoggingOut else { return }
        isLoggingOut = true
        defer { isLoggingOut = false }
        await app.signOut()
    }
}

@MainActor struct SettingsHomeView: View {
    @Environment(AppModel.self) private var app
    @State private var model = SettingsHomeModel()
    @State private var profileOpen = false
    @State private var showLogoutConfirm = false
    /// 后台 Tab 收到领域变更时仅打脏标记，切回「我的」Tab 再拉计数，避免记账时后台多打 2 路请求
    @State private var needsRefreshWhenVisible = false

    private var settingsRevisionKey: String {
        String(app.revisions.accounts) + ":" + String(app.revisions.recurring)
    }

    var body: some View {
        @Bindable var model = model
        @Bindable var settings = app.settings
        List {
            if app.session.family != nil {
                userSection(nickname: $model.nickname)
                Section("家庭") {
                    navigationRow(.family, icon: "person.2", title: "家庭成员与邀请",
                                  value: String(app.session.members.count) + " 位成员")
                }
                Section("记账设置") {
                    navigationRow(.categories, icon: "square.grid.2x2", title: "分类管理", value: categoryCountText)
                    navigationRow(.tags, icon: "tag", title: "标签管理", value: "备注 #词 归集")
                    navigationRow(.budget, icon: "wallet.pass", title: "预算管理", value: budgetText, redactedValue: true)
                    navigationRow(.subscriptions, icon: "calendar", title: "订阅与日历", value: "固定支出 · 财务日历")
                    navigationRow(.recurring, icon: "repeat", title: "周期账单", value: recurringText)
                    navigationRow(.accounts, icon: "creditcard", title: "资金账户", value: accountText)
                    navigationRow(.goals, icon: "target", title: "储蓄目标", value: "共同存钱计划")
                }
                Section("通用") {
                    navigationRow(.receivables, icon: "banknote", title: "待收回（报销）", value: nil)
                    HStack(spacing: 10) {
                        sectionIcon("eye.slash")
                        Toggle("隐私模式", isOn: $settings.privacyOn)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            sectionIcon("paintpalette")
                            Text("外观")
                                .foregroundStyle(Theme.text)
                        }
                        Picker("外观", selection: $settings.appearance) {
                            ForEach(AppearanceSetting.allCases, id: \.self) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    .padding(.vertical, 4)
                    navigationRow(.trash, icon: "trash", title: "回收站", value: nil)
                    navigationRow(.importCSV, icon: "tablecells", title: "导入账单", value: "微信 / 支付宝 CSV")
                    navigationRow(.help, icon: "lifepreserver", title: "使用帮助", value: nil)
                    navigationRow(.weight, icon: "scalemass", title: "体重记录", value: "每日称重")
                    navigationRow(.notifications, icon: "bell.badge", title: "通知与提醒", value: notificationSummaryText)
                    if app.session.user?.admin == true {
                        navigationRow(.system, icon: "gearshape", title: "系统管理", value: nil)
                    }
                }
                Section("账号与安全") {
                    navigationRow(.security, icon: "checkmark.shield", title: "修改密码与 API 令牌", value: nil)
                }
            }
            // 退出登录不放在 family != nil 里面：被移出家庭 / 家庭解散后（family 为 nil）
            // 用户仍要能退出当前账号重新登录，而不是被卡死在这页
            Section {
                Button {
                    showLogoutConfirm = true
                } label: {
                    HStack(spacing: 10) {
                        sectionIcon("rectangle.portrait.and.arrow.right")
                        Text(model.isLoggingOut ? "正在退出…" : "退出登录")
                    }
                    .foregroundStyle(Theme.danger)
                }
                .disabled(model.isLoggingOut)
            } footer: {
                Text("小家账本 · v" + AppConfig.appVersion)
            }
        }
        .refreshable {
            // 计数请求失败后（行尾显示「加载失败」）下拉即可重试
            await model.load(app)
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .contentMargins(.bottom, 96, for: .scrollContent)
        .navigationTitle("我的家庭")
        .toolbar {
            // 聊天、记一笔：导航栏右上角一组（示例模式下不显示）
            ToolbarItem(placement: .topBarTrailing) {
                if !app.demo {
                    HStack(spacing: 0) {
                        ChatToolbarButton()
                        AddEntryToolbarButton()
                    }
                }
            }
        }
        .onAppear {
            model.hydrateFromCache(app)
            if needsRefreshWhenVisible {
                needsRefreshWhenVisible = false
                Task { await model.load(app) }
            }
        }
        .task {
            await model.load(app)
        }
        .onChange(of: settingsRevisionKey) { _, _ in
            if app.router.selectedTab == .settings {
                Task { await model.load(app) }
            } else {
                needsRefreshWhenVisible = true
            }
        }
        .onChange(of: app.router.selectedTab) { _, tab in
            if tab == .settings, needsRefreshWhenVisible {
                needsRefreshWhenVisible = false
                Task { await model.load(app) }
            }
        }
        .sensoryFeedback(.success, trigger: model.successTick)
        .sensoryFeedback(.error, trigger: model.errorTick)
        .sensoryFeedback(.selection, trigger: settings.privacyOn)
        .sensoryFeedback(.selection, trigger: settings.appearance)
        .confirmationDialog("退出当前账号？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("确认", role: .destructive) {
                Task { await model.signOut(app) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只退出当前设备，其他设备仍可使用。")
        }
        .onChange(of: model.nickname) { _, newValue in
            if newValue.count > 24 {
                model.nickname = String(newValue.prefix(24))
            }
        }
    }

    // MARK: - 用户卡（可展开）

    private func userSection(nickname: Binding<String>) -> some View {
        Section {
            Button {
                withAnimation(.snappy) {
                    profileOpen.toggle()
                }
                // 展开编辑器时把草稿同步成当前昵称：上次改到一半关掉留下的脏草稿不残留；
                // 上次保存失败的报错也一并清掉，重新展开是干净的表单
                if profileOpen {
                    model.nickname = displayName
                    model.profileError = ""
                }
            } label: {
                HStack(spacing: 12) {
                    AvatarView(name: displayName,
                               tone: app.session.isOwner ? .owner : .partner, size: 46)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.textHeading)
                            .lineLimit(1)
                        Text(subtitleText)
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: profileOpen ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            if profileOpen {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("登录账号")
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                        Spacer(minLength: 8)
                        Text(accountName)
                            .font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("昵称")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                        TextField("昵称", text: nickname)
                            .font(.body)
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.chipRadius)
                                    .fill(Theme.insetBackground)
                            )
                    }
                    if !model.profileError.isEmpty {
                        Text(model.profileError)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    AsyncActionButton(
                        title: model.isSavingProfile ? "保存中…" : "保存昵称",
                        style: .primary,
                        busy: model.isSavingProfile,
                        // 未改动或去空白后为空都不放行
                        disabled: nickname.wrappedValue == displayName
                            || nickname.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ) {
                        KeyboardHelper.dismiss()
                        Task { await model.saveProfile(app) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - 行构造

    private func navigationRow(_ route: Route, icon: String, title: String, value: String?, redactedValue: Bool = false) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 10) {
                sectionIcon(icon)
                Text(title)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if let value, !value.isEmpty {
                    if redactedValue {
                        Text(value)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .privacyRedacted()
                    } else {
                        Text(value)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private func sectionIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 24)
            .accessibilityHidden(true)
    }

    // MARK: - 摘要值

    private var displayName: String {
        app.session.user?.nickname ?? ""
    }

    private var accountName: String {
        app.session.user?.username ?? ""
    }

    private var subtitleText: String {
        let familyName = app.session.family?.name ?? ""
        return familyName + " · " + accountName
    }

    private var categoryCountText: String {
        let count = app.session.categories.count
        return count > 0 ? String(count) + " 个" : ""
    }

    private var budgetText: String {
        if app.session.budgetTotal > 0 {
            return "¥" + Money.compact(app.session.budgetTotal) + "/月"
        }
        return "未设置"
    }

    private var recurringText: String {
        if let count = model.recurringCount {
            return String(count) + " 笔"
        }
        return model.countsLoadFailed ? "加载失败，下拉重试" : "加载中"
    }

    private var accountText: String {
        if let count = model.accountCount {
            return String(count) + " 个"
        }
        return model.countsLoadFailed ? "加载失败，下拉重试" : "加载中"
    }

    private var notificationSummaryText: String {
        // 权限被拒 / 未询问时提醒一条都发不出去：直接写「未授权」，
        // 不再数「N 项已开启」误导用户以为提醒在工作
        guard app.notifications.isAuthorized else { return "未授权" }
        let settings = app.settings
        var enabled = 0
        if settings.dailyLedgerReminderEnabled { enabled += 1 }
        if settings.dailyWeightReminderEnabled { enabled += 1 }
        if settings.billDueReminderEnabled { enabled += 1 }
        if settings.budgetAlertEnabled { enabled += 1 }
        if settings.chatNotificationEnabled { enabled += 1 }
        return enabled > 0 ? String(enabled) + " 项已开启" : "未开启"
    }
}
