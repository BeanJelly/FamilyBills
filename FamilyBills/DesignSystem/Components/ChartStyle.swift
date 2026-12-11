import Foundation
import SwiftUI

// iOS 风格图表底座规范（Apple 健康风摘要卡）：
// 统一柱顶圆角、2pt 表面缝隙、极浅横网格、紧凑中文金额刻度（0 / 5千 / 2万）、
// 品牌绿垂直渐变与轴胶囊焦点，供趋势柱图、堆叠结构图、分类折线、热力图与年预算小柱复用。

enum ChartStyle {
    // —— 几何与描边 ——
    static let barCornerRadius: CGFloat = 3.5
    static let stackedSegmentCornerRadius: CGFloat = 1.5
    static let stackedTopCornerRadius: CGFloat = 3.5
    static let stackedSegmentGap: CGFloat = 2
    static let gridLineWidth: CGFloat = 0.5
    static let lineWidth: CGFloat = 2.2

    /// 均值 / 参考虚线样式（计算属性，避免 Swift 6 严格并发全局非 Sendable 存储告警）
    static var referenceLineStyle: StrokeStyle {
        StrokeStyle(lineWidth: 1.25, dash: [4, 3])
    }

    /// 选中垂线样式
    static var selectionLineStyle: StrokeStyle {
        StrokeStyle(lineWidth: 1)
    }

    /// 支出主系列柱状垂直渐变
    static func primaryBarGradient(opacity: Double = 1) -> LinearGradient {
        LinearGradient(
            colors: [
                Theme.chartPrimaryTop.opacity(opacity),
                Theme.chartPrimaryBottom.opacity(opacity),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// 折线图下方轻渐变面积
    static func areaGradient(tint: Color) -> LinearGradient {
        LinearGradient(
            colors: [tint.opacity(0.22), tint.opacity(0.01)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // MARK: - 紧凑中文坐标刻度

    /// 坐标轴金额紧凑写法：0 → "0"；5000 → "5千"；15000 → "1.5万"；40000 → "4万"
    static func compactAxisAmount(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let magnitude = abs(value)
        if magnitude < 0.5 { return "0" }
        let sign = value < 0 ? "−" : ""
        if magnitude >= 10_000 {
            let wan = (magnitude / 10_000 * 10).rounded() / 10
            return sign + compactDecimal(wan) + "万"
        }
        if magnitude >= 1_000 {
            let qian = (magnitude / 1_000 * 10).rounded() / 10
            if qian >= 10 {
                return sign + "1万"
            }
            return sign + compactDecimal(qian) + "千"
        }
        return sign + String(Int(magnitude.rounded()))
    }

    /// 去掉整数末尾的 ".0"（1.0 → "1"；1.5 → "1.5"）
    private static func compactDecimal(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        let whole = tenths / 10
        let frac = tenths % 10
        if frac == 0 {
            return String(whole)
        }
        return String(whole) + "." + String(frac)
    }

    /// 为非负柱图 / 折线图生成均匀且易读的 Y 轴刻度（如 [0, 20000, 40000]）
    /// intervals 默认 2（3 条横线：0 / 中位 / 顶位），视觉克制不拥挤
    static func niceAxisTicks(max maxValue: Double, intervals: Int = 2) -> [Double] {
        let count = Swift.max(intervals, 1)
        guard maxValue.isFinite, maxValue > 0 else { return [0] }
        let rawStep = maxValue / Double(count)
        let exponent = floor(log10(rawStep))
        let base = pow(10, exponent)
        let normalized = rawStep / base
        let niceNormalized: Double
        if normalized <= 1 {
            niceNormalized = 1
        } else if normalized <= 1.5 {
            niceNormalized = 1.5
        } else if normalized <= 2 {
            niceNormalized = 2
        } else if normalized <= 2.5 {
            niceNormalized = 2.5
        } else if normalized <= 5 {
            niceNormalized = 5
        } else {
            niceNormalized = 10
        }
        let step = niceNormalized * base
        return (0...count).map { Double($0) * step }
    }
}

// MARK: - 共享图表小部件

/// 图例圆点 + 文本（文本一律走文字令牌，不借系列色着色）
@MainActor struct ChartLegendDot: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
        }
        .fixedSize()
    }
}

/// 均值参考虚线图例
@MainActor struct ChartLegendDashed: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in
                    Rectangle()
                        .fill(color)
                        .frame(width: 3, height: 1.5)
                }
            }
            Text(label)
                .font(.caption2)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
        }
        .fixedSize()
    }
}

/// X 轴选中月份高对比胶囊（紧凑纯数字，避免 12 月在窄屏边缘裁切）
@MainActor struct ChartMonthCapsule: View {
    let month: Int

    var body: some View {
        Text(String(month))
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundColor(Theme.chartCapsuleForeground)
            .frame(minWidth: 18, minHeight: 16)
            .padding(.horizontal, 3)
            .background(
                Capsule().fill(Theme.chartCapsuleBackground)
            )
    }
}

/// 图表内嵌参考线注释小胶囊（轻底衬托，压在柱体上仍清晰）
@MainActor struct ChartReferenceTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .monospacedDigit()
            .foregroundColor(Theme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Theme.panel.opacity(0.9))
            )
    }
}
