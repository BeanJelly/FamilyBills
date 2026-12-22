import SwiftUI

// 任务 A4 · 实底卡面容器 + 进度条 + 状态小胶囊（docs/02-DESIGN-SYSTEM.md §6.7）

/// 实底卡面 + 可选头部（图标 / 标题 / 说明 / 右侧操作）；横向页边距 16 由调用方给。
/// 操作区走泛型 Action 而不是 AnyView：保留 SwiftUI 结构身份，状态（按钮高亮、动画）不被重置
@MainActor struct PanelCard<Content: View, Action: View>: View {
    private let title: String?
    private let caption: String?
    private let systemImage: String?
    private let actionView: Action?
    private let content: Content

    init(title: String? = nil, caption: String? = nil, systemImage: String? = nil,
         action: Action?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.caption = caption
        self.systemImage = systemImage
        self.actionView = action
        self.content = content()
    }

    /// 不带操作区的便捷构造（Action 具体化为 EmptyView，保持结构 diffing 稳定）
    init(title: String? = nil, caption: String? = nil, systemImage: String? = nil,
         @ViewBuilder content: () -> Content) where Action == EmptyView {
        self.init(title: title, caption: caption, systemImage: systemImage,
                  action: nil, content: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || caption != nil || actionView != nil {
                header
            }
            // content 可能是 ViewBuilder 拼出的 TupleView（多个兄弟视图）：
            // 必须先用一个 VStack 收拢成单一视图，再套卡面——直接修饰会把每个兄弟拆成独立白卡
            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .cardSurface()
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundColor(Theme.primary)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(title)
                        .font(.headline)
                        .foregroundColor(Theme.textHeading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundColor(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if let actionView {
                actionView
            }
        }
    }
}

/// 细进度条：progress 0…1（超出会被截断）；进度以横向缩放表达（与 Web 端 scaleX 一致）。
/// animated 默认 false：列表滚动会不断重建行，弹簧动画只在调用方显式要的时候才挂。
@MainActor struct ProgressBar: View {
    private let progress: Double
    private let tint: Color
    private let height: CGFloat
    private let animated: Bool

    init(progress: Double, tint: Color = Theme.primary, height: CGFloat = 8,
         animated: Bool = false) {
        self.progress = progress
        self.tint = tint
        self.height = height
        self.animated = animated
    }

    var body: some View {
        // NaN / ±Inf（上游除零、溢出产生）直接钳制会原样穿透（min(max(.nan, 0), 1) 还是 .nan，
        // Int(.nan) 会崩溃）：非有限值一律按 0 画空条
        let clamped = progress.isFinite ? min(max(progress, 0), 1) : 0
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Theme.borderLight)
            Capsule()
                .fill(tint)
                .scaleEffect(x: clamped, y: 1, anchor: .leading)
        }
        .frame(height: height)
        .animation(animated ? .snappy : nil, value: clamped)
        .accessibilityElement()
        .accessibilityLabel("进度")
        .accessibilityValue("\(String(Int((clamped * 100).rounded())))%")
    }
}

/// 行内小标签：小胶囊（.caption，chipRadius）
@MainActor struct StatusChip: View {
    private let text: String
    private let background: Color
    private let foreground: Color

    init(_ text: String, background: Color = Theme.subtleBackground,
         foreground: Color = Theme.textSecondary) {
        self.text = text
        self.background = background
        self.foreground = foreground
    }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundColor(foreground)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(background)
            )
            .fixedSize(horizontal: true, vertical: false)
    }
}
