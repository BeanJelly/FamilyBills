import SwiftUI

// 任务 A4 · 液态玻璃修饰器（docs/02-DESIGN-SYSTEM.md §1）
// 分层模型：玻璃只给「浮在内容之上的控件」；承载文字 / 数字 / 表单的卡片一律实底（cardSurface）。

extension View {
    /// 浮动胶囊（Toast、示例退出按钮等）：内边距 + 液态玻璃（in: .capsule）
    func glassCapsule(tint: Color? = nil) -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: .capsule)
    }

    /// 导航栏里的紧凑胶囊（月份切换、「全部日期」）：内容自己带内边距，外层只包一层薄玻璃
    func glassPill() -> some View {
        padding(.horizontal, 4)
            .padding(.vertical, 4)
            .glassEffect(.regular, in: .capsule)
    }

    /// 内容层实底卡面：Theme.panel 填充 + 细描边 + 轻阴影（不加 glassEffect）。
    /// 阴影挂在 background 里的实底形状上：CoreAnimation 拿到显式的圆角路径来画阴影，
    /// 不再把整张卡的所有子视图离屏合成一遍再算阴影。
    func cardSurface(radius: CGFloat = Theme.cardRadius) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Theme.panel)
                .shadow(color: Color.black.opacity(0.045), radius: 10, x: 0, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.border.opacity(0.75), lineWidth: 0.75)
        )
    }
}
