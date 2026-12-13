import SwiftUI
import UIKit

// 任务 A7 · 登录页（移植 Web 端 views/LoginView.vue）
// AuthHeader 是登录 / 注册 / 邀请页共用的品牌头部；ServerAddressSheet 供登录页修改服务器地址。

/// 品牌 + 标语公共头部：品牌行恒显示；showsStory == true 时附登录页专属的大标题与简笔示意卡
@MainActor struct AuthHeader: View {
    var showsStory: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Theme.primary)
                    .frame(width: 40, height: 40)
                    .overlay {
                        Image(systemName: "house.fill")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Theme.onPrimary)
                    }
                Text("小家账本")
                    .font(.headline)
                    .foregroundStyle(Theme.textHeading)
            }
            .accessibilityElement(children: .combine)
            if showsStory {
                story
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var story: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("两个人的账，\n记得清清楚楚。")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Theme.textHeading)
                .fixedSize(horizontal: false, vertical: true)
            Text("随手记一笔，月底对清账——\n谁付的、花在哪，两个人都看得见。")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            illustrationCard
        }
    }

    /// 简笔示意卡「这个月的账」：纯装饰，两行示例 + 合计
    private var illustrationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "house.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text("这个月的账")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                Spacer(minLength: 8)
                Image(systemName: "leaf.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.primary)
            }
            illustrationRow(icon: "coffee", title: "早餐豆浆油条", caption: "餐饮 · 小林付的")
            illustrationRow(icon: "house", title: "本周买菜", caption: "日用 · 小夏付的")
            Rectangle()
                .fill(Theme.borderLight)
                .frame(height: 1)
            Text("合计 ¥56.00")
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.textHeading)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .accessibilityHidden(true)
    }

    private func illustrationRow(icon: String, title: String, caption: String) -> some View {
        HStack(spacing: 10) {
            CategoryIconView(name: icon, color: nil, size: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.text)
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer(minLength: 8)
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.primary)
        }
    }
}

/// 登录页
@MainActor struct LoginView: View {
    @Environment(AppModel.self) private var app
    var onRegister: (() -> Void)? = nil
    var onJoin: ((String) -> Void)? = nil
    var onHelp: (() -> Void)? = nil

    @State private var username = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var busy = false
    @State private var formError = ""
    @State private var showServerSheet = false
    @State private var successTick = 0
    @State private var errorTick = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                AuthHeader(showsStory: true)
                formCard
                linksRow
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showServerSheet) {
            ServerAddressSheet()
        }
        .sensoryFeedback(.success, trigger: successTick)
        .sensoryFeedback(.error, trigger: errorTick)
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
    }

    private var registrationOpen: Bool {
        app.features.current?.system.registrationOpen == true
    }

    // MARK: - 表单卡

    private var formCard: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            VStack(alignment: .leading, spacing: 4) {
                Text("欢迎回家")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                Text("登录你们的家庭账本，接着记这个月的账。")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            fieldColumn(label: "账号") {
                TextField("请输入账号", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            fieldColumn(label: "密码", tightVertical: true) {
                HStack(spacing: 8) {
                    Group {
                        if showPassword {
                            TextField("请输入密码", text: $password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("请输入密码", text: $password)
                        }
                    }
                    .textContentType(.password)
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
                }
            }
            if !formError.isEmpty {
                Text(formError)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            submitButton
            helpFooter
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
                Text(busy ? "正在登录…" : "进入小家账本")
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(Theme.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.primary)
        .disabled(busy || username.isEmpty || password.isEmpty)
    }

    private var helpFooter: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("第一次使用？请通过家人发来的邀请链接加入，或")
            if registrationOpen {
                Button("注册创建新的家庭账本") {
                    onRegister?()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.primary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                helpLink("先看看使用帮助") {
                    onHelp?()
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            } else {
                helpLink("先看看使用帮助") {
                    onHelp?()
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .font(.footnote)
        .foregroundStyle(Theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func helpLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title) {
            action()
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.primary)
    }

    private func fieldColumn<V: View>(label: String, tightVertical: Bool = false, @ViewBuilder field: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            field()
                .font(.body)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12)
                .padding(.vertical, tightVertical ? 0 : 8)
                .background(
                    RoundedRectangle(cornerRadius: Theme.chipRadius)
                        .fill(Theme.insetBackground)
                )
        }
    }

    // MARK: - 表单下方入口

    private var linksRow: some View {
        HStack(alignment: .center, spacing: 20) {
            Button("粘贴邀请链接") {
                pasteInviteLink()
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            Spacer(minLength: 16)
            Button("服务器") {
                showServerSheet = true
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .font(.footnote)
        .buttonStyle(.plain)
        .foregroundStyle(Theme.textMuted)
    }

    /// 从剪贴板提取邀请链接里的 token；没有则轻提示
    private func pasteInviteLink() {
        guard let text = UIPasteboard.general.string,
              let token = Self.joinToken(in: text) else {
            app.toast.show("剪贴板里没有邀请链接")
            return
        }
        onJoin?(token)
    }

    /// 提取 "/join/<token>"（43 位 base64url）里的邀请 token
    private static func joinToken(in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "/join/([A-Za-z0-9_-]{43})") else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let capture = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[capture])
    }

    private func submit() async {
        guard !busy, !username.isEmpty, !password.isEmpty else { return }
        busy = true
        formError = ""
        defer { busy = false }
        do {
            let session = try await app.services.auth.login(
                LoginRequest(username: username, password: password, device: AppConfig.loginDevice)
            )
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

/// 服务器地址设置（登录页入口）：一个地址输入 + 保存；非法地址行内报错
@MainActor struct ServerAddressSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("服务器地址", text: $text)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !error.isEmpty {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                    Button("保存") {
                        save()
                    }
                } footer: {
                    Text(AppConfig.defaultServerURLString)
                }
            }
            .navigationTitle("服务器")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            if text.isEmpty {
                text = app.settings.serverURLString
            }
        }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            error = "服务器地址格式不正确"
            return
        }
        app.updateServerURL(trimmed)
        // 换了服务器：公开 features（注册入口 / 上限等）立即按新地址重取
        Task { _ = try? await app.features.get() }
        dismiss()
    }
}
