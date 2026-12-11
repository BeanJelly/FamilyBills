import SwiftUI

// 任务 A4 · 氛围背景层（docs/02-DESIGN-SYSTEM.md §1 分层模型最底层）
// 3 个低饱和径向渐变光斑（翡翠 / 青蓝 / 金），完全静态。
// 旧版的 90 秒 .repeatForever 漂移动画在整棵不透明页面后面常驻 60/120fps 合成，
// 耗电远大于观感收益，已移除；光斑本身就是软边，静止时依旧自然。不参与命中测试。

@MainActor struct AmbientBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let opacity = colorScheme == .dark ? 0.17 : 0.12
        ZStack {
            Theme.pageBackground
            blob(Theme.primary, opacity: opacity, size: 340)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: -60, y: -50)
            blob(Theme.income, opacity: opacity, size: 380)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 30, y: 40)
            blob(Theme.memberOwner, opacity: opacity, size: 300)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .offset(x: 10, y: 120)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// 大圆形径向渐变光斑。渐变到圆边缘刚好变透明，本身就是软的；
    /// 不要再叠 blur——模糊图层每帧都要重新合成，白白耗电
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
