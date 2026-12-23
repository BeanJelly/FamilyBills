import SwiftUI

// 任务 APP-FIX · 流式布局（iOS 16 的 Layout 协议）
// 子视图按各自内容的宽度从左到右排，排不下就换到下一行。分类管理页的分类格子用它：
// 系统分类的名字有两个字的也有四个字的（「报销回款」「投资收益」），以前放进等宽的网格里，
// 四个字的名字被截成「报…」。
//
// 用法同内置容器：FlowLayout(spacing: 8) { ForEach(items) { chip($0) } }。
// 子视图按理想宽度排（.unspecified）；单个子视图比整行还宽时，按整行宽度排、由它自己换行。
// 注意：Layout 协议不是主线程隔离的，这个类型不要标 @MainActor（Swift 6 下协议见证会报错）。
// 嵌套的类型名不要用 Item / Row 这种常见的名字：静态检查脚本 check_types 的符号表是平的，
// 别处用 Item 当泛型参数名时会被它认成这里的私有类型。
struct FlowLayout: Layout {
    /// 同一行里相邻两个子视图的间距，也是行与行之间的间距
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews: subviews, width: proposal.width)
        let height = rows.reduce(CGFloat.zero) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        // 父视图给了有限的宽度就用满（和内置容器一样）；没给或无限大（问理想尺寸）就取最宽的一行
        let finiteWidth: CGFloat? = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let width = finiteWidth ?? rows.map(\.width).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var top = bounds.minY
        for row in arrange(subviews: subviews, width: bounds.width) {
            var leading = bounds.minX
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: leading, y: top), anchor: .topLeading,
                                           proposal: ProposedViewSize(item.size))
                leading += item.size.width + spacing
            }
            top += row.height + spacing
        }
    }

    /// 一个子视图排好之后的位置：在 subviews 里的下标和它的尺寸
    private struct PlacedItem {
        var index: Int
        var size: CGSize
    }

    private struct PlacedRow {
        var items: [PlacedItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// 把子视图排进行。可用宽度未知、无限大或为 0（父视图问理想 / 最小尺寸）时排成一行。
    private func arrange(subviews: Subviews, width available: CGFloat?) -> [PlacedRow] {
        var rows: [PlacedRow] = [PlacedRow()]
        let limit: CGFloat? = available.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        for index in subviews.indices {
            let subview = subviews[index]
            var size = subview.sizeThatFits(.unspecified)
            if let limit, size.width > limit {
                size = subview.sizeThatFits(ProposedViewSize(width: limit, height: nil))
            }
            var row = rows[rows.count - 1]
            if let limit, !row.items.isEmpty, row.width + spacing + size.width > limit {
                row = PlacedRow()
                rows.append(row)
            }
            let first = row.items.isEmpty
            row.items.append(PlacedItem(index: index, size: size))
            row.width += size.width + (first ? 0 : spacing)
            row.height = max(row.height, size.height)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
