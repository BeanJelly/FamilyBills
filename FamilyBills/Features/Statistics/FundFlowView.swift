import SwiftUI

// 任务 B4 · 资金流向桑基图（Canvas 自绘：三列节点 + Path 贝塞尔色带）。
// 收入列 → 账户列 → 支出列；色带按来源列着色（收入 income / 账户 primaryDark / 支出 primary），
// 0.3 透明度；点色带显示「来源 → 目标：¥x」。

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
        let startX: CGFloat
        let startYTop: CGFloat
        let startYBottom: CGFloat
        let endX: CGFloat
        let endYTop: CGFloat
        let endYBottom: CGFloat
        let color: Color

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

    private let nodeWidth: CGFloat = 10
    private let nodeGap: CGFloat = 10
    private let canvasHeight: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            canvas
            if let index = selectedLinkIndex, flow.links.indices.contains(index) {
                selectedLine(flow.links[index])
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(String(year)) 年资金流向图：收入分类流向账户，账户流向支出分类")
    }

    // MARK: - 画布

    private var canvas: some View {
        Canvas { context, size in
            let layout = cachedLayout(width: size.width, height: size.height)
            for (index, ribbon) in layout.ribbons.enumerated() {
                // 选中色带高亮，其余降暗；未选择时统一中等透明度
                let alpha: CGFloat
                if let selected = selectedLinkIndex {
                    alpha = ribbon.linkIndex == selected ? 0.62 : 0.18
                } else {
                    alpha = 0.32
                }
                context.fill(layoutBox.ribbonPaths[index], with: .color(ribbon.color.opacity(alpha)))
            }
            for column in layout.columns {
                for node in column {
                    let rect = CGRect(x: node.x - nodeWidth / 2, y: node.top,
                                      width: nodeWidth, height: max(node.height, 2))
                    context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(node.color))
                    // 注意：这里必须保持 Text 类型（context.draw 只收 Text）；
                    // iOS 27 SDK 移除了 Text.lineLimit，不能加截断
                    let text = Text(node.name)
                        .font(.caption2)
                        .foregroundColor(Theme.textSecondary)
                    let point: CGPoint
                    let anchor: UnitPoint
                    if node.labelLeading {
                        anchor = UnitPoint(x: 1, y: 0.5)
                        point = CGPoint(x: node.x - nodeWidth / 2 - 4, y: node.top + node.height / 2)
                    } else {
                        anchor = UnitPoint(x: 0, y: 0.5)
                        point = CGPoint(x: node.x + nodeWidth / 2 + 4, y: node.top + node.height / 2)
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
    }

    private func selectedLine(_ link: FundFlowLink) -> some View {
        Text("\(link.source) → \(link.target)：¥" + Money.format(link.value))
            .font(.caption)
            .monospacedDigit()
            .foregroundColor(Theme.textSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            .privacyRedacted()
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
        let usableHeight = height - nodeGap * 2
        let incomeNodes = flow.incomeNodes
        let accountNodes = flow.accountNodes
        let expenseNodes = flow.expenseNodes

        // 节点流入 / 流出一次 O(L) 遍历算好（原来是每个节点两次全量 filter → O(L²)）
        var nodeInflow: [String: Decimal] = [:]
        var nodeOutflow: [String: Decimal] = [:]
        for link in flow.links {
            nodeOutflow[link.source, default: 0] += link.value
            nodeInflow[link.target, default: 0] += link.value
        }
        // 节点流量 = 吞吐量（流入 / 流出取大者；账户列流入 ≈ 流出，列间高度可比）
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
            let gaps = CGFloat(names.count - 1) * nodeGap
            let available = usableHeight - gaps
            let x = width * xFraction
            var cursor = nodeGap
            var result: [FundFlowLayout.Node] = []
            for name in names {
                let value = nodeValue(name)
                let nodeHeight = max(CGFloat((value / total).doubleValue) * available, 4)
                result.append(FundFlowLayout.Node(
                    name: name,
                    value: value,
                    x: x,
                    top: cursor,
                    height: nodeHeight,
                    color: color,
                    labelLeading: labelLeading
                ))
                cursor += nodeHeight + nodeGap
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

        // 色带：在来源 / 目标节点内按出现顺序自上而下分配槽位
        var slotsOut: [String: CGFloat] = [:]
        var slotsIn: [String: CGFloat] = [:]
        var ribbons: [FundFlowLayout.Ribbon] = []
        for (index, link) in flow.links.enumerated() {
            guard let sourceTop = nodeTop[link.source], let sourceHeight = nodeHeight[link.source],
                  let sourceX = nodeX[link.source],
                  let targetTop = nodeTop[link.target], let targetHeight = nodeHeight[link.target],
                  let targetX = nodeX[link.target],
                  let sourceColor = nodeColor[link.source] else { continue }
            // 节点自身的流量做分母（色带厚度按占节点高度比例）
            let sourceValue = nodeValue(link.source)
            let targetValue = nodeValue(link.target)
            guard sourceValue > 0, targetValue > 0 else { continue }
            let thicknessSource = CGFloat((link.value / sourceValue).doubleValue) * sourceHeight
            let thicknessTarget = CGFloat((link.value / targetValue).doubleValue) * targetHeight
            let sourceOffset = slotsOut[link.source] ?? 0
            let targetOffset = slotsIn[link.target] ?? 0
            ribbons.append(FundFlowLayout.Ribbon(
                linkIndex: index,
                startX: sourceX,
                startYTop: sourceTop + sourceOffset,
                startYBottom: sourceTop + sourceOffset + thicknessSource,
                endX: targetX,
                endYTop: targetTop + targetOffset,
                endYBottom: targetTop + targetOffset + thicknessTarget,
                color: sourceColor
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
        guard let layout = layoutBox.layout else {
            selectedLinkIndex = nil
            return
        }
        // 复用预建 Path（与 ribbons 一一对应），点选不再重建贝塞尔曲线
        var found: Int?
        for (index, ribbon) in layout.ribbons.enumerated() {
            if layoutBox.ribbonPaths.indices.contains(index),
               layoutBox.ribbonPaths[index].contains(location) {
                found = ribbon.linkIndex
                break
            }
        }
        selectedLinkIndex = found
    }
}
