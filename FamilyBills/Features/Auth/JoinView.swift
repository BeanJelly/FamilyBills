import SwiftUI

// 任务 A7 · 邀请加入页（移植 Web 端 views/JoinView.vue）
// embedded == true：嵌在 AuthFlowView 的导航栈里（未登录深链进入），系统返回按钮回登录；
// embedded == false：独立根级 Sheet（已登录时经邀请链接进入），右上角「关闭」。

@MainActor struct JoinView: View {
    @Environment(AppModel.self) private var app
    let token: String
    let embedded: Bool

    @State private var preview: InvitationPreview?
    @State private var loading = true
    @State private var busy = false
    @State private var joiningExisting = false
    @State private var unavailable = ""
    @State private var retryable = false
    @State private var error = ""
    @State private var existingError = ""
    @State private var showAltForm = false
    @State private var nickname = ""
    @State private var username = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var showPassword = false
    @State private var showConfirm = false
    /// 以当前账号加入前的确认弹层（会解散当前的单人空账本，不该一触即发）
    @State private var showJoinExistingConfirm = false
    @State private var successTick = 0
    @State private var errorTick = 0

    var body: some View {
        Group {
            if embedded {
                page
            } else {
                NavigationStack {
                    page
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("关闭") {
                                    app.sheets.dismiss()
                                }
                                // 提交进行中不允许顺手关掉 Sheet（会中断建号流程）
                                .disabled(busy || joiningExisting)
                            }
                        }
                }
                .interactiveDismissDisabled(busy || joiningExisting)
            }
        }
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .task {
            await loadInvitation()
        }
        .onChange(of: nickname) { _, newValue in
            if newValue.count > 24 {
                nickname = String(newValue.prefix(24))
            }
        }
        .onChange(of: username) { _, newValue in
            if newValue.count > 32 {
                username = String(newValue.prefix(32))
            }
        }
        // 密码不在输入时静默截断：超长由 join() 的校验给出明确报错（静默切片会让用户
        // 以为保存的是粘贴的原文，登录时却对不上）
        .confirmationDialog("以当前账号加入？", isPresented: $showJoinExistingConfirm,
                            titleVisibility: .visible) {
            Button("加入并解散当前账本", role: .destructive) {
                Task { await joinWithCurrentAccount() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(joinExistingConfirmMessage)
        }
    }

    /// 确认弹层正文：说明当前空壳单人账本会被解散
    private var joinExistingConfirmMessage: String {
        let familyName = preview?.familyName ?? "目标家庭"
        return "你当前的单人账本是空壳，加入「" + familyName + "」后它会被解散，账目以新家庭为准。"
    }

    // MARK: - 页面骨架

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                AuthHeader()
                card
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            Circle()
                .fill(Theme.primarySoft)
                .frame(width: 52, height: 52)
                .overlay {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Theme.primary)
                }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            AsyncStateView(kind: .loading, title: "正在查看邀请",
                           message: "马上就能一起记录生活了。")
        } else if !unavailable.isEmpty {
            if retryable {
                AsyncStateView(kind: .error, title: "这个邀请暂时不能用",
                               message: unavailable,
                               actionTitle: "重新加载",
                               action: {
                                   Task { await loadInvitation() }
                               })
            } else {
                AsyncStateView(kind: .error, title: "这个邀请暂时不能用",
                               message: unavailable)
            }
        } else if let preview {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("一起记下我们的小日子")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.textHeading)
                    Text(preview.inviterNickname + " 邀请你加入「" + preview.familyName + "」")
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if app.session.current != nil {
                    joinedSection
                } else {
                    newAccountSection
                }
            }
        }
    }

    // MARK: - 已登录：以当前账号加入，或展开注册表单

    @ViewBuilder
    private var joinedSection: some View {
        let nicknameText = app.session.user?.nickname ?? ""
        let familyText = app.session.family?.name ?? ""
        Text("你已登录「" + nicknameText + "」（" + familyText + "）。")
            .font(.footnote)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.subtleBackground)
            )
        Button {
            // 先确认再执行：加入会解散当前的单人空账本，不该一触即发
            showJoinExistingConfirm = true
        } label: {
            HStack(spacing: 8) {
                if joiningExisting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                }
                Text(joiningExisting ? "正在加入…" : "以 " + nicknameText + " 加入这个家")
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(Theme.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(joiningExisting || busy)
        if !existingError.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(existingError)
                if existingError.contains("已有数据") {
                    Text("可先去「账单 → 更多 → 导出账单」备份数据，再回来处理。")
                }
            }
            .font(.footnote)
            .foregroundStyle(Theme.danger)
            .fixedSize(horizontal: false, vertical: true)
        }
        DisclosureGroup("改为创建新账号加入", isExpanded: $showAltForm) {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                joinField("昵称", text: $nickname, placeholder: "账本里怎么称呼你")
                joinField("登录账号", text: $username, placeholder: "3–32 位字母、数字或下划线",
                          contentType: .username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                passwordField("密码", text: $password, placeholder: "至少 8 位", shown: $showPassword)
                passwordField("确认密码", text: $confirm, placeholder: "再输入一次密码", shown: $showConfirm)
                if !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    Task { await join() }
                } label: {
                    HStack(spacing: 8) {
                        if busy {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(busy ? "正在创建…" : "创建新账号并加入")
                            .font(.body.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.glass)
                .disabled(busy || joiningExisting)
            }
            .padding(.top, Theme.spacing)
        }
    }

    // MARK: - 未登录：创建账号加入

    @ViewBuilder
    private var newAccountSection: some View {
        joinField("昵称", text: $nickname, placeholder: "账本里怎么称呼你")
        joinField("登录账号", text: $username, placeholder: "3–32 位字母、数字或下划线",
                  contentType: .username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        passwordField("密码", text: $password, placeholder: "至少 8 位", shown: $showPassword)
        passwordField("确认密码", text: $confirm, placeholder: "再输入一次密码", shown: $showConfirm)
        if !error.isEmpty {
            Text(error)
                .font(.footnote)
                .foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
        AsyncActionButton(title: busy ? "正在加入…" : "加入我们的家", busy: busy) {
            Task { await join() }
        }
    }

    private func joinField(_ title: String, text: Binding<String>, placeholder: String,
                           contentType: UITextContentType? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            TextField(placeholder, text: text)
                .textContentType(contentType)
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

    /// 密码输入行：明文 / 密文切换，眼睛按钮 44pt 触控区撑起行高
    private func passwordField(_ title: String, text: Binding<String>, placeholder: String, shown: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                Group {
                    if shown.wrappedValue {
                        TextField(placeholder, text: text)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        SecureField(placeholder, text: text)
                    }
                }
                .textContentType(.newPassword)
                Button {
                    shown.wrappedValue.toggle()
                } label: {
                    Image(systemName: shown.wrappedValue ? "eye.slash" : "eye")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(shown.wrappedValue ? "隐藏密码" : "显示密码")
            }
            .font(.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
        }
    }

    // MARK: - 数据

    private func loadInvitation() async {
        loading = true
        defer { loading = false }
        unavailable = ""
        do {
            preview = try await app.services.auth.invitationPreview(token: token)
        } catch {
            let apiError = error as? APIError
            if apiError?.isCancelled == true { return }
            unavailable = APIError.message(error)
            retryable = apiError?.status != 410
        }
    }

    /// 未登录：创建新账号加入
    private func join() async {
        // joiningExisting（拿现有账号直接加入）与注册加入互斥：两路并发会各自 setSession 互相覆盖
        guard !busy, !joiningExisting else { return }
        // 客户端先校验（同 RegisterView 口径），省一次必败请求
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUsername.isEmpty || trimmedNickname.isEmpty || password.isEmpty || confirm.isEmpty {
            error = "请填写昵称、用户名和密码"
            errorTick += 1
            return
        }
        if password.count < 8 || password.count > 64 {
            error = "密码需 8–64 位"
            errorTick += 1
            return
        }
        if password != confirm {
            error = "两次输入的密码不一致"
            errorTick += 1
            return
        }
        busy = true
        error = ""
        defer { busy = false }
        do {
            let session = try await app.services.auth.join(token: token, input: JoinRequest(
                username: trimmedUsername,
                nickname: trimmedNickname,
                password: password,
                device: AppConfig.loginDevice
            ))
            finish(with: session)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            self.error = APIError.message(error)
            errorTick += 1
        }
    }

    /// 已登录：以当前账号加入（空壳单人家庭时解散自己的空账本）
    private func joinWithCurrentAccount() async {
        guard !busy, !joiningExisting else { return }
        joiningExisting = true
        existingError = ""
        defer { joiningExisting = false }
        do {
            let session = try await app.services.auth.joinExisting(token: token, device: AppConfig.loginDevice)
            finish(with: session)
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            existingError = APIError.message(error)
            errorTick += 1
        }
    }

    private func finish(with session: Session) {
        app.session.setSession(session)
        successTick += 1
        app.router.pendingJoinToken = nil
        if !embedded {
            app.sheets.dismiss()
        }
        Task { await app.didSignIn() }
    }
}
