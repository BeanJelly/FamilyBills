import SwiftUI

// 任务 B4 · 资金流向桑基图（Canvas 自绘：列标题 + 胶囊节点 + 来源→目标渐变贝塞尔色带）。
// 收入列 → 账户列 → 支出列；选中色带时高亮相连节点并淡化其余路径，支持复点取消与触觉反馈。

/// 桑基布局：节点列与色带（Canvas 渲染与命中测试共用）
struct FundFlowLayout {
    struct Node {
        let name: String
        let value: Decimal
        let x: CGFloat
        let top: CGFloat
        let height: CGFloat
        let color: Color
        let labelLeading: Bool
    }

    struct Ribbon {
        let linkIndex: Int
        let sourceName: String
        let targetName: String
        let startX: CGFloat
        let startYTop: CGFloat
        let startYBottom: CGFloat
        let endX: CGFloat
        let endYTop: CGFloat
        let endYBottom: CGFloat
        let sourceColor: Color
        let targetColor: Color

        func path() -> Path {
            let midX = (startX + endX) / 2
            var path = Path()
            path.move(to: CGPoint(x: startX, y: startYTop))
            path.addCurve(
                to: CGPoint(x: endX, y: endYTop),
                control1: CGPoint(x: midX, y: startYTop),
                control2: CGPoint(x: midX, y: endYTop)
            )
            path.addLine(to: CGPoint(x: endX, y: endYBottom))
            path.addCurve(
                to: CGPoint(x: startX, y: startYBottom),
                control1: CGPoint(x: midX, y: endYBottom),
                control2: CGPoint(x: midX, y: startYBottom)
            )
            path.closeSubpath()
            return path
        }
    }

    var columns: [[Node]]
    var ribbons: [Ribbon]
}

/// 渲染时缓存的最近一次布局（命中测试用；类属性变更不触发观察）。
/// 布局与色带 Path 按（尺寸 + 数据）缓存：点色带只重填已缓存的 Path，不再整幅重算 / 重建贝塞尔。
private final class FundFlowLayoutBox {
    struct CacheKey: Equatable {
        let width: CGFloat
        let height: CGFloat
        let flow: FundFlowResponse
    }

    var key: CacheKey?
    var layout: FundFlowLayout?
    /// 与 layout.ribbons 一一对应的预建 Path
    var ribbonPaths: [Path] = []
}

@MainActor struct FundFlowView: View {
    let flow: FundFlowResponse
    let year: Int

    @State private var selectedLinkIndex: Int?
    @State private var layoutBox = FundFlowLayoutBox()

    private let nodeWidth: CGFloat = 8
    private let nodeGap: CGFloat = 10
    private let headerHeight: CGFloat = 22
    private let canvasHeight: CGFloat = 296
    private let columnTitles = ["收入", "账户", "支出"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            canvas
            if let index = selectedLinkIndex, flow.links.indices.contains(index) {
                selectedLine(flow.links[index])
            } else {
                Text("点按任意流向色带查看金额详情")
                    .font(.caption2)
                    .foregroundColor(Theme.textMuted)
            }
        }
        .onChange(of: flow) { _, _ in
            selectedLinkIndex = nil
        }
        .sensoryFeedback(.selection, trigger: selectedLinkIndex)
    }

    // MARK: - 画布

    private var canvas: some View {
        Canvas { context, size in
            let layout = cachedLayout(width: size.width, height: size.height)

            // 顶部三列小标题（对齐节点列中心）
            for (index, title) in columnTitles.enumerated() where columnXs.indices.contains(index) {
                let titleText = Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundColor(Theme.textMuted)
                context.draw(
                    titleText,
                    at: CGPoint(x: size.width * columnXs[index], y: headerHeight / 2),
                    anchor: .center
                )
            }

            let activeRibbon = selectedLinkIndex.flatMap { selected in
                layout.ribbons.first(where: { $0.linkIndex == selected })
            }

            // 渐变贝塞尔色带（来源列颜色平滑过渡到目标列颜色）
            for (index, ribbon) in layout.ribbons.enumerated() {
                let alpha: CGFloat
                if let selected = selectedLinkIndex {
                    alpha = ribbon.linkIndex == selected ? 0.65 : 0.08
                } else {
                    alpha = 0.26
                }
                let gradient = Gradient(colors: [
                    ribbon.sourceColor.opacity(alpha),
                    ribbon.targetColor.opacity(alpha),
                ])
                let shading = GraphicsContext.Shading.linearGradient(
                    gradient,
                    startPoint: CGPoint(x: ribbon.startX, y: 0),
                    endPoint: CGPoint(x: ribbon.endX, y: 0)
                )
                context.fill(layoutBox.ribbonPaths[index], with: shading)
            }

            // 胶囊节点 + 标签
            for column in layout.columns {
                for node in column {
                    let isConnected = activeRibbon == nil
                        || activeRibbon?.sourceName == node.name
                        || activeRibbon?.targetName == node.name
                    let nodeAlpha: CGFloat = isConnected ? 1.0 : 0.36
                    let rect = CGRect(
                        x: node.x - nodeWidth / 2,
                        y: node.top,
                        width: nodeWidth,
                        height: max(node.height, 4)
                    )
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: nodeWidth / 2),
                        with: .color(node.color.opacity(nodeAlpha))
                    )
                    // 注意：这里必须保持 Text 类型（context.draw 只收 Text）；
                    // iOS 27 SDK 移除了 Text.lineLimit，不能加截断——超长标签先截断字符串
                    let labelColor = isConnected
                        ? (activeRibbon != nil ? Theme.textHeading : Theme.textSecondary)
                        : Theme.textMuted.opacity(0.6)
                    // 窄屏下中列标签向左延伸，超长会压到收入列标签：限 6 字
                    let maxCharacters = size.width < 340 ? 6 : 0
                    let label = maxCharacters > 0 && node.labelLeading && node.name.count > maxCharacters
                        ? String(node.name.prefix(maxCharacters)) + "…"
                        : node.name
                    let text = Text(label)
                        .font(activeRibbon != nil && isConnected ? .caption2.weight(.semibold) : .caption2)
                        .foregroundColor(labelColor)
                    let point: CGPoint
                    let anchor: UnitPoint
                    if node.labelLeading {
                        anchor = UnitPoint(x: 1, y: 0.5)
                        point = CGPoint(x: node.x - nodeWidth / 2 - 5, y: node.top + node.height / 2)
                    } else {
                        anchor = UnitPoint(x: 0, y: 0.5)
                        point = CGPoint(x: node.x + nodeWidth / 2 + 5, y: node.top + node.height / 2)
                    }
                    context.draw(text, at: point, anchor: anchor)
                }
            }
        }
        .frame(height: canvasHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture().onEnded { value in
                hitTest(value.location)
            }
        )
        // 读屏元素挂在画布本体：外层不再整体 ignore，选中色带的金额详情保持可聚焦
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(year) + " 年资金流向图：收入分类流向账户，账户流向支出分类")
    }

    private func selectedLine(_ link: FundFlowLink) -> some View {
        let sourceTotal = flow.links
            .filter { $0.source == link.source }
            .reduce(Decimal(0)) { $0 + $1.value }
        let share = sourceTotal > 0
            ? Int(((link.value / sourceTotal) * 100).rounded(toPlaces: 0).doubleValue)
            : 0

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(link.source) → \(link.target)")
                .font(.caption.weight(.medium))
                .foregroundColor(Theme.textHeading)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            Text("¥" + Money.format(link.value))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundColor(Theme.primary)
                .privacyRedacted()
            if share > 0 {
                Text("\(String(share))%")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(Theme.textMuted)
                    .privacyRedacted()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius, style: .continuous)
                .fill(Theme.insetBackground)
        )
    }

    // MARK: - 布局计算

    /// 同一（尺寸 + 数据）复用缓存布局与色带 Path；只有真的变了才重算
    private func cachedLayout(width: CGFloat, height: CGFloat) -> FundFlowLayout {
        let key = FundFlowLayoutBox.CacheKey(width: width, height: height, flow: flow)
        if layoutBox.key == key, let layout = layoutBox.layout {
            return layout
        }
        let layout = makeLayout(width: width, height: height)
        layoutBox.key = key
        layoutBox.layout = layout
        layoutBox.ribbonPaths = layout.ribbons.map { $0.path() }
        return layout
    }

    /// 三列横向占比（收入 / 账户 / 支出）；左右列收进 22% / 78%，中文标签不再被画布边缘裁切
    private let columnXs: [CGFloat] = [0.22, 0.5, 0.78]

    private func makeLayout(width: CGFloat, height: CGFloat) -> FundFlowLayout {
        let plotTop = headerHeight + 4
        let usableHeight = Swift.max(height - plotTop - nodeGap, 40)
        let incomeNodes = flow.incomeNodes
        let accountNodes = flow.accountNodes
        let expenseNodes = flow.expenseNodes

        // 节点流入 / 流出一次 O(L) 遍历算好
        var nodeInflow: [String: Decimal] = [:]
        var nodeOutflow: [String: Decimal] = [:]
        for link in flow.links {
            nodeOutflow[link.source, default: 0] += link.value
            nodeInflow[link.target, default: 0] += link.value
        }
        func nodeValue(_ name: String) -> Decimal {
            let inflow = nodeInflow[name] ?? 0
            let outflow = nodeOutflow[name] ?? 0
            return inflow > outflow ? inflow : outflow
        }

        func columnTotal(_ names: [String]) -> Decimal {
            names.reduce(Decimal(0)) { $0 + nodeValue($1) }
        }

        func buildColumn(_ names: [String], xFraction: CGFloat, color: Color,
                         labelLeading: Bool) -> [FundFlowLayout.Node] {
            guard !names.isEmpty else { return [] }
            let total = columnTotal(names)
            guard total > 0 else { return [] }
            let count = CGFloat(names.count)
            // 节点过多时间隙收缩，保证「4pt 最小节点 + 间隙」也放得下，末尾节点不被挤出画布
            var gap = nodeGap
            if count > 1 {
                let maxGap = Swift.max((usableHeight - count * 4) / (count - 1), 2)
                gap = Swift.min(nodeGap, maxGap)
            }
            let gaps = gap * (count - 1)
            let available = Swift.max(usableHeight - gaps, 20)
            // 先按占比分配，再整体缩放抵消「最小 4pt」逐个抬底带来的累加溢出
            let rawHeights = names.map { name in
                max(CGFloat((nodeValue(name) / total).doubleValue) * available, 4)
            }
            let rawSum = rawHeights.reduce(0, +)
            let scale = rawSum > available && rawSum > 0 ? available / rawSum : 1
            let x = width * xFraction
            var cursor = plotTop
            var result: [FundFlowLayout.Node] = []
            for (index, name) in names.enumerated() {
                // 最后再夹一次剩余空间：任何极端数据下列底边都不越过画布
                let nodeHeight = min(
                    Swift.max(rawHeights[index] * scale, 3),
                    Swift.max(plotTop + usableHeight - cursor, 3)
                )
                result.append(FundFlowLayout.Node(
                    name: name,
                    value: nodeValue(name),
                    x: x,
                    top: cursor,
                    height: nodeHeight,
                    color: color,
                    labelLeading: labelLeading
                ))
                cursor += nodeHeight + (index < names.count - 1 ? gap : 0)
            }
            return result
        }

        let incomeColumn = buildColumn(incomeNodes, xFraction: columnXs[0],
                                       color: Theme.income, labelLeading: true)
        let accountColumn = buildColumn(accountNodes, xFraction: columnXs[1],
                                        color: Theme.primaryDark, labelLeading: width < 340)
        let expenseColumn = buildColumn(expenseNodes, xFraction: columnXs[2],
                                        color: Theme.primary, labelLeading: false)

        var nodeTop: [String: CGFloat] = [:]
        var nodeHeight: [String: CGFloat] = [:]
        var nodeX: [String: CGFloat] = [:]
        var nodeColor: [String: Color] = [:]
        for (columnIndex, column) in [incomeColumn, accountColumn, expenseColumn].enumerated() {
            for node in column {
                nodeTop[node.name] = node.top
                nodeHeight[node.name] = node.height
                nodeX[node.name] = node.x
                nodeColor[node.name] = columnColor(columnIndex)
            }
        }

        var slotsOut: [String: CGFloat] = [:]
        var slotsIn: [String: CGFloat] = [:]
        var ribbons: [FundFlowLayout.Ribbon] = []
        for (index, link) in flow.links.enumerated() {
            guard let sourceTop = nodeTop[link.source], let sourceHeight = nodeHeight[link.source],
                  let sourceX = nodeX[link.source],
                  let targetTop = nodeTop[link.target], let targetHeight = nodeHeight[link.target],
                  let targetX = nodeX[link.target],
                  let sourceColor = nodeColor[link.source],
                  let targetColor = nodeColor[link.target] else { continue }
            let sourceValue = nodeValue(link.source)
            let targetValue = nodeValue(link.target)
            guard sourceValue > 0, targetValue > 0 else { continue }
            let thicknessSource = CGFloat((link.value / sourceValue).doubleValue) * sourceHeight
            let thicknessTarget = CGFloat((link.value / targetValue).doubleValue) * targetHeight
            let sourceOffset = slotsOut[link.source] ?? 0
            let targetOffset = slotsIn[link.target] ?? 0
            ribbons.append(FundFlowLayout.Ribbon(
                linkIndex: index,
                sourceName: link.source,
                targetName: link.target,
                startX: sourceX + nodeWidth / 2,
                startYTop: sourceTop + sourceOffset,
                startYBottom: sourceTop + sourceOffset + thicknessSource,
                endX: targetX - nodeWidth / 2,
                endYTop: targetTop + targetOffset,
                endYBottom: targetTop + targetOffset + thicknessTarget,
                sourceColor: sourceColor,
                targetColor: targetColor
            ))
            slotsOut[link.source] = sourceOffset + thicknessSource
            slotsIn[link.target] = targetOffset + thicknessTarget
        }
        return FundFlowLayout(columns: [incomeColumn, accountColumn, expenseColumn], ribbons: ribbons)
    }

    /// 列序号 → 颜色（0 收入 / 1 账户 / 2 支出）
    private func columnColor(_ column: Int) -> Color {
        switch column {
        case 0: return Theme.income
        case 1: return Theme.primaryDark
        default: return Theme.primary
        }
    }

    // MARK: - 命中测试

    private func hitTest(_ location: CGPoint) {
        guard let layout = layoutBox.layout, !layout.ribbons.isEmpty else {
            selectedLinkIndex = nil
            return
        }
        // 细色带直接点常脱靶：精确命中失败后按 ±3/6/9pt 邻近采样兜底
        let offsets: [(CGFloat, CGFloat)] = [
            (0, 0), (0, -3), (0, 3), (-3, 0), (3, 0),
            (0, -6), (0, 6), (-6, 0), (6, 0),
            (0, -9), (0, 9), (-9, 0), (9, 0),
        ]
        var found: Int?
        for (dy, dx) in offsets {
            let probe = CGPoint(x: location.x + dx, y: location.y + dy)
            for (index, ribbon) in layout.ribbons.enumerated() {
                if layoutBox.ribbonPaths.indices.contains(index),
                   layoutBox.ribbonPaths[index].contains(probe) {
                    found = ribbon.linkIndex
                    break
                }
            }
            if found != nil { break }
        }
        selectedLinkIndex = found == selectedLinkIndex ? nil : found
    }
}
