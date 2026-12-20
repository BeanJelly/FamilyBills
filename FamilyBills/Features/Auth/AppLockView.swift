import SwiftUI

// 任务 A7 · 应用锁遮罩（docs/01c-CONTRACT-APP.md §4「应用锁」）
// 不透明整屏覆盖：锁定态出现时由 AppModel 统一发起一次自动验证（didBecomeActive / bootstrap），
// 失败保持锁定，只提供手动解锁按钮，无任何绕过入口。视图自身不再触发验证，避免多处挂载时重复弹窗。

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
    }
}
