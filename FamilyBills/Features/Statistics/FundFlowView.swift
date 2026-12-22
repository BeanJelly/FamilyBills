import SwiftUI

// 任务 B4 · 资金流向桑基图（Canvas 自绘：列标题 + 胶囊节点 + 来源→目标渐变贝塞尔色带）。
// 收入列 → 账户列 → 支出列；选中色带时高亮相连节点并淡化其余路径，支持复点取消与触觉反馈。

/// 桑基列：节点几何一律按（列，名称）寻址——收入与支出可能存在同名分类（如「其他」），
/// 平面 String 键会让两列互相覆盖高度 / 槽位，画出倒卷色带
private enum SankeyColumn: Hashable {
    case income
    case account
    case expense
}

/// （列，名称）节点键
private struct SankeyNodeKey: Hashable {
    let column: SankeyColumn
    let name: String
}

/// 桑基布局：节点列与色带（Canvas 渲染与命中测试共用）
struct FundFlowLayout {
    struct Node {
        let name: String
        fileprivate let column: SankeyColumn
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
        fileprivate let sourceColumn: SankeyColumn
        fileprivate let targetColumn: SankeyColumn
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
    /// 常规画布高度；节点过多时按需加高（见 adaptiveCanvasHeight），末尾节点不再被挤出画布底边
    private let canvasHeight: CGFloat = 296
    private let columnTitles = ["收入", "账户", "支出"]

    /// 节点过多时加高画布：布局里每个节点至少 4pt + 10pt 间隙，296pt 刚好放下约 24 个节点一列，
    /// 更多节点（全年大分类数）按需增长，画布底边不再溢出
    private var adaptiveCanvasHeight: CGFloat {
        let maxCount = Swift.max(flow.incomeNodes.count, flow.accountNodes.count, flow.expenseNodes.count)
        let needed = headerHeight + 4
            + CGFloat(maxCount) * 4
            + CGFloat(Swift.max(maxCount - 1, 0)) * nodeGap
            + nodeGap
        return Swift.max(canvasHeight, needed)
    }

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
                        || (activeRibbon?.sourceName == node.name && activeRibbon?.sourceColumn == node.column)
                        || (activeRibbon?.targetName == node.name && activeRibbon?.targetColumn == node.column)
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
                    // 窄屏下中列标签向左延伸，超长会压到相邻列的色带：限 6 字
                    let maxCharacters = size.width < 430 ? 6 : 0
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
        .frame(height: adaptiveCanvasHeight)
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
        // 来源合计按「列」区分并只计正数链路（与布局同口径）：同名分类同时出现在收入列与账户列
        //（如「其他」）时两列链路不再并成一个总数；负值链路不进布局，也不进占比分母
        let incomeSet: Set<String> = Set(flow.incomeNodes)
        let sourceInIncome = incomeSet.contains(link.source)
        let sourceTotal = flow.links
            .filter { $0.source == link.source && incomeSet.contains($0.source) == sourceInIncome && $0.value > 0 }
            .reduce(Decimal(0)) { $0 + $1.value }
        let shareDouble = sourceTotal > 0 ? (link.value / sourceTotal * 100).doubleValue : 0
        let share = shareDouble.isFinite && shareDouble.magnitude <= 2_000_000_000
            ? Int(shareDouble.rounded())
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
        let incomeSet = Set(incomeNodes)
        let expenseSet = Set(expenseNodes)

        // 链路端点定列：起点只在收入 / 账户两列，终点只在账户 / 支出两列。
        // 名称同时出现在收入与支出（如「其他」）时按所在列拆开，几何互不覆盖
        func sourceKey(_ name: String) -> SankeyNodeKey {
            SankeyNodeKey(column: incomeSet.contains(name) ? .income : .account, name: name)
        }
        func targetKey(_ name: String) -> SankeyNodeKey {
            SankeyNodeKey(column: expenseSet.contains(name) ? .expense : .account, name: name)
        }

        // 节点流入 / 流出一次 O(L) 遍历算好（负值链路不计入，厚度按 0 处理）
        var nodeInflow: [SankeyNodeKey: Decimal] = [:]
        var nodeOutflow: [SankeyNodeKey: Decimal] = [:]
        for link in flow.links where link.value > 0 {
            nodeOutflow[sourceKey(link.source), default: 0] += link.value
            nodeInflow[targetKey(link.target), default: 0] += link.value
        }
        func nodeValue(_ key: SankeyNodeKey) -> Decimal {
            let inflow = nodeInflow[key] ?? 0
            let outflow = nodeOutflow[key] ?? 0
            return inflow > outflow ? inflow : outflow
        }

        func columnTotal(_ names: [String], _ column: SankeyColumn) -> Decimal {
            names.reduce(Decimal(0)) { $0 + nodeValue(SankeyNodeKey(column: column, name: $1)) }
        }

        func buildColumn(_ names: [String], _ column: SankeyColumn, xFraction: CGFloat,
                         color: Color, labelLeading: Bool) -> [FundFlowLayout.Node] {
            guard !names.isEmpty else { return [] }
            let total = columnTotal(names, column)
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
                let value = nodeValue(SankeyNodeKey(column: column, name: name))
                return max(CGFloat((value / total).doubleValue) * available, 4)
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
                    column: column,
                    value: nodeValue(SankeyNodeKey(column: column, name: name)),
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

        let incomeColumn = buildColumn(incomeNodes, .income, xFraction: columnXs[0],
                                       color: Theme.income, labelLeading: true)
        // 中列标签向左延伸（与收入列同侧，远离右侧支出色带走廊），430pt 以下都如此排
        let accountColumn = buildColumn(accountNodes, .account, xFraction: columnXs[1],
                                        color: Theme.primaryDark, labelLeading: width < 430)
        let expenseColumn = buildColumn(expenseNodes, .expense, xFraction: columnXs[2],
                                        color: Theme.primary, labelLeading: false)

        var nodeTop: [SankeyNodeKey: CGFloat] = [:]
        var nodeHeight: [SankeyNodeKey: CGFloat] = [:]
        var nodeX: [SankeyNodeKey: CGFloat] = [:]
        for node in incomeColumn + accountColumn + expenseColumn {
            let key = SankeyNodeKey(column: node.column, name: node.name)
            nodeTop[key] = node.top
            nodeHeight[key] = node.height
            nodeX[key] = node.x
        }

        var slotsOut: [SankeyNodeKey: CGFloat] = [:]
        var slotsIn: [SankeyNodeKey: CGFloat] = [:]
        var ribbons: [FundFlowLayout.Ribbon] = []
        for (index, link) in flow.links.enumerated() {
            guard link.value > 0 else { continue }
            let sourceNode = sourceKey(link.source)
            let targetNode = targetKey(link.target)
            guard let sourceTop = nodeTop[sourceNode], let sourceHeight = nodeHeight[sourceNode],
                  let sourceX = nodeX[sourceNode],
                  let targetTop = nodeTop[targetNode], let targetHeight = nodeHeight[targetNode],
                  let targetX = nodeX[targetNode] else { continue }
            let sourceValue = nodeValue(sourceNode)
            let targetValue = nodeValue(targetNode)
            guard sourceValue > 0, targetValue > 0 else { continue }
            let thicknessSource = CGFloat((link.value / sourceValue).doubleValue) * sourceHeight
            let thicknessTarget = CGFloat((link.value / targetValue).doubleValue) * targetHeight
            let sourceOffset = slotsOut[sourceNode] ?? 0
            let targetOffset = slotsIn[targetNode] ?? 0
            ribbons.append(FundFlowLayout.Ribbon(
                linkIndex: index,
                sourceName: link.source,
                targetName: link.target,
                sourceColumn: sourceNode.column,
                targetColumn: targetNode.column,
                startX: sourceX + nodeWidth / 2,
                startYTop: sourceTop + sourceOffset,
                startYBottom: sourceTop + sourceOffset + thicknessSource,
                endX: targetX - nodeWidth / 2,
                endYTop: targetTop + targetOffset,
                endYBottom: targetTop + targetOffset + thicknessTarget,
                sourceColor: sourceNode.column == .income ? Theme.income : Theme.primaryDark,
                targetColor: targetNode.column == .expense ? Theme.primary : Theme.primaryDark
            ))
            slotsOut[sourceNode] = sourceOffset + thicknessSource
            slotsIn[targetNode] = targetOffset + thicknessTarget
        }
        return FundFlowLayout(columns: [incomeColumn, accountColumn, expenseColumn], ribbons: ribbons)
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
        for (dx, dy) in offsets {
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
