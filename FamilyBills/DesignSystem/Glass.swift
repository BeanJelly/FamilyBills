import SwiftUI

// 任务 A4 · 液态玻璃修饰器（docs/02-DESIGN-SYSTEM.md §1）
// 分层模型：玻璃只给「浮在内容之上的控件」；承载文字 / 数字 / 表单的卡片一律实底（cardSurface）。

extension View {
    /// 浮动胶囊（月份选择、筛选条、Toast 等）：内边距 + 液态玻璃（in: .capsule）
    func glassCapsule(tint: Color? = nil) -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: .capsule)
    }

    /// 浮动圆形按钮底（悬浮「记一笔」/ 聊天等）：液态玻璃（in: .circle）
    func glassCircle(tint: Color? = nil, interactive: Bool = true) -> some View {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return frame(minWidth: 56, minHeight: 56)
            .glassEffect(glass, in: .circle)
    }

    /// 内容层实底卡面：Theme.panel 填充 + 细描边 + 轻阴影（不加 glassEffect）
    func cardSurface(radius: CGFloat = Theme.cardRadius) -> some View {
        background(
            RoundedRectangle(cornerRadius: radius)
                .fill(Theme.panel)
        )
        .overlay(
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(Theme.borderLight, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.04), radius: 8, x: 0, y: 2)
    }

    /// 列表 / 滚动内容让出底部悬浮按钮的高度，避免最后一行被遮住。
    /// single = true：这个页面右下角只有聊天按钮（「我的」下的各页）；false：聊天 + 「记一笔」两个按钮（账单 / 统计 / 回收站 / 待收回）
    func floatingControlsInset(single: Bool = false) -> some View {
        contentMargins(.bottom, single ? 100 : 170, for: .scrollContent)
    }
}
