import SwiftUI

// 任务 A7 · 应用锁遮罩（docs/01c-CONTRACT-APP.md §4「应用锁」）
// 不透明整屏覆盖：出现时自动尝试一次系统验证，失败保持锁定，只提供手动解锁按钮，无任何绕过入口。

@MainActor struct AppLockView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            Theme.pageBackground
                .ignoresSafeArea()
            VStack(spacing: 18) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Theme.primary)
                    .frame(width: 72, height: 72)
                    .overlay {
                        Image(systemName: "house.fill")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(Theme.onPrimary)
                    }
                Text("小家账本已锁定")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textHeading)
                Text("开启应用锁后，每次回到 App 都需要验证。")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await app.unlock() }
                } label: {
                    Text("用面容 ID / 密码解锁")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.onPrimary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.primary)
                .padding(.top, 6)
            }
            .padding(.horizontal, 24)
        }
        .task {
            // 进入后台时也会切到上锁态：那时系统验证弹不出来，不白试一次；
            // 回到前台后由 AppModel.didBecomeActive() 触发验证
            if PrivacyShield.isForegroundActive() {
                await app.unlock()
            }
        }
    }
}
