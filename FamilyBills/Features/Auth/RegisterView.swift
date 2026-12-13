import SwiftUI

// 任务 A7 · 注册页（移植 Web 端 views/RegisterView.vue）
// 开放注册由 features.system.registrationOpen 控制（管理员在线切换）；邀请码灰度：
// features.system.inviteCodeRequired 时必填，自动转大写。

@MainActor struct RegisterView: View {
    @Environment(AppModel.self) private var app
    var onBackToLogin: (() -> Void)? = nil

    @State private var features: Features?
    @State private var featuresError = ""
    @State private var nickname = ""
    @State private var username = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var familyName = ""
    @State private var inviteCode = ""
    @State private var busy = false
    @State private var formError = ""
    @State private var showPassword = false
    @State private var showConfirm = false
    @State private var successTick = 0
    @State private var errorTick = 0

    var body: some View {
        Group {
            if !featuresError.isEmpty && features == nil {
                errorState
            } else if features == nil {
                // features 未就绪（注册开关 / 邀请码要求未知）：先给加载占位，不放行表单
                loadingState
            } else if let features, !features.system.registrationOpen {
                closedState
            } else {
                formPage
            }
        }
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
        .task {
            await loadFeatures()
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
        .onChange(of: password) { _, newValue in
            if newValue.count > 64 {
                password = String(newValue.prefix(64))
            }
        }
        .onChange(of: confirm) { _, newValue in
            if newValue.count > 64 {
                confirm = String(newValue.prefix(64))
            }
        }
        .onChange(of: familyName) { _, newValue in
            if newValue.count > 40 {
                familyName = String(newValue.prefix(40))
            }
        }
        .onChange(of: inviteCode) { _, newValue in
            var next = newValue
            if next.count > 32 {
                next = String(next.prefix(32))
            }
            let upper = next.uppercased()
            if upper != next {
                inviteCode = upper
            }
        }
    }

    // MARK: - 状态页

    private var errorState: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            AuthHeader()
            Spacer(minLength: 12)
            AsyncStateView(kind: .error, title: "暂时连不上账本服务",
                           message: featuresError,
                           actionTitle: "重新加载",
                           action: {
                               Task { await loadFeatures() }
                           })
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loadingState: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            AuthHeader()
            Spacer(minLength: 12)
            AsyncStateView(kind: .loading, title: "正在获取注册设置")
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var closedState: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            AuthHeader()
            Spacer(minLength: 12)
            AsyncStateView(kind: .error, title: "当前未开放注册",
                           message: "小家账本采用邀请制：请联系家庭成员获取邀请链接，即可加入他们的账本。",
                           actionTitle: "回到登录",
                           action: {
                               onBackToLogin?()
                           })
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 表单页

    private var formPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                AuthHeader()
                formCard
                footerLink
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            VStack(alignment: .leading, spacing: 12) {
                Circle()
                    .fill(Theme.primarySoft)
                    .frame(width: 52, height: 52)
                    .overlay {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(Theme.primary)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text("开启我们的小家账本")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.textHeading)
                    Text("注册后会创建一个属于你们的新账本，之后也可以邀请家人加入。")
                        .font(.subheadline)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            formField("昵称", text: $nickname, placeholder: "账本里怎么称呼你")
            formField("登录账号", text: $username, placeholder: "3–32 位字母、数字或下划线")
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            passwordField("密码", text: $password, placeholder: "至少 8 位", shown: $showPassword)
            passwordField("确认密码", text: $confirm, placeholder: "再输入一次", shown: $showConfirm)
            formField("家庭名（选填）", text: $familyName, placeholder: "默认为「昵称的家」")
            if inviteCodeRequired {
                formField("邀请码", text: $inviteCode, placeholder: "请向邀请你的人索取")
                    .autocorrectionDisabled()
            }
            if !formError.isEmpty {
                Text(formError)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            submitButton
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    private var submitButton: some View {
        Button {
            Task { await submit() }
        } label: {
            HStack(spacing: 8) {
                if busy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.onPrimary)
                }
                Text(busy ? "正在创建…" : "创建我们的账本")
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(Theme.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(busy)
    }

    private var footerLink: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("已经有账号？")
            Button("直接登录") {
                onBackToLogin?()
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .font(.footnote)
        .foregroundStyle(Theme.textMuted)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var inviteCodeRequired: Bool {
        features?.system.inviteCodeRequired == true
    }

    private func formField(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            TextField(placeholder, text: text)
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

    private func loadFeatures() async {
        featuresError = ""
        do {
            features = try await app.features.get()
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            features = nil
            featuresError = APIError.message(error)
        }
    }

    private func submit() async {
        guard !busy else { return }
        // 客户端先校验（与 JoinView 同口径），省一次必败请求
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedUsername.isEmpty || trimmedNickname.isEmpty || password.isEmpty || confirm.isEmpty {
            formError = "请填写昵称、用户名和密码"
            errorTick += 1
            return
        }
        if password.count < 8 {
            formError = "密码至少 8 位"
            errorTick += 1
            return
        }
        if password != confirm {
            formError = "两次输入的密码不一致"
            errorTick += 1
            return
        }
        busy = true
        formError = ""
        defer { busy = false }
        do {
            let trimmedNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedFamily = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedCode = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
            let session = try await app.services.auth.register(RegisterRequest(
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                nickname: trimmedNickname,
                password: password,
                familyName: trimmedFamily.isEmpty ? nil : trimmedFamily,
                inviteCode: trimmedCode.isEmpty ? nil : trimmedCode,
                device: AppConfig.loginDevice
            ))
            app.session.setSession(session)
            successTick += 1
            await app.didSignIn()
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            formError = APIError.message(error)
            errorTick += 1
        }
    }
}
