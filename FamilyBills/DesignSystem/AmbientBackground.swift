import SwiftUI

// 任务 A4 · 氛围背景层（docs/02-DESIGN-SYSTEM.md §1 分层模型最底层）
// 3 个低饱和径向渐变（翡翠 / 青蓝 / 金）+ 90 秒极慢漂移；Reduce Motion 时静止；不参与命中测试。

@MainActor struct AmbientBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    var body: some View {
        let opacity = colorScheme == .dark ? 0.17 : 0.12
        ZStack {
            Theme.pageBackground
            blob(Theme.primary, opacity: opacity, size: 340)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: -60 + driftAmount(26), y: -50 + driftAmount(16))
            blob(Theme.income, opacity: opacity, size: 380)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 30 + driftAmount(-28), y: 40 + driftAmount(-20))
            blob(Theme.memberOwner, opacity: opacity, size: 300)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .offset(x: 10, y: 120 + driftAmount(-24))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear { startDrift() }
    }

    private func driftAmount(_ magnitude: CGFloat) -> CGFloat {
        drift ? magnitude : 0
    }

    private func startDrift() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 90).repeatForever(autoreverses: true)) {
            drift = true
        }
    }

    /// 大圆形径向渐变光斑。渐变到圆边缘刚好变透明，本身就是软的；
    /// 不要再叠 blur——光斑在持续漂移，带模糊的图层每帧都要重新合成，白白耗电
    private func blob(_ color: Color, opacity: Double, size: CGFloat) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [color.opacity(opacity), Color.clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: size / 2
                )
            )
            .frame(width: size, height: size)
    }
}
