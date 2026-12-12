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

    /// 紧凑小数刻度（体重 / 指标等非金额轴）：68.0 → "68"；68.5 → "68.5"；68.25 → "68.2"
    static func compactDecimalValue(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if abs(value) < 0.05 { return "0" }
        let sign = value < 0 ? "−" : ""
        return sign + compactDecimal(abs(value))
    }

    /// 为非零基线折线图（如体重趋势）生成紧贴实际数据区间的均匀 Y 轴刻度。
    /// 自动按跨度挑选整洁步长（0.2 / 0.5 / 1 / 2 / 5 / 10…），并预留上下呼吸边距，
    /// 避免曲线被 0 基线压成一条直线，也避免极值紧贴上下边缘。
    static func niceRangeTicks(min minValue: Double, max maxValue: Double,
                               maxIntervals: Int = 4, floorAtZero: Bool = true) -> [Double] {
        guard minValue.isFinite, maxValue.isFinite else { return [0, 1] }
        let lo = Swift.min(minValue, maxValue)
        let hi = Swift.max(minValue, maxValue)
        let span = hi - lo

        // 单点或全程无波动：以该值为中心上下各留 1 单位，避免 Y 轴塌缩
        if span < 0.01 {
            let center = (lo * 2).rounded() / 2
            let lower = floorAtZero ? Swift.max(center - 1, 0) : center - 1
            return [cleanFloat(lower), cleanFloat(lower + 1), cleanFloat(lower + 2)]
        }

        let pad = Swift.max(span * 0.06, 0.25)
        let paddedLo = floorAtZero ? Swift.max(lo - pad, 0) : lo - pad
        let paddedHi = hi + pad
        let limit = Swift.max(maxIntervals, 2)

        let steps: [Double] = [0.2, 0.5, 1, 2, 5, 10, 20, 50, 100]
        var chosenStep = steps[steps.count - 1]
        var lower = floor(paddedLo / chosenStep + 1e-9) * chosenStep
        var upper = ceil(paddedHi / chosenStep - 1e-9) * chosenStep

        for step in steps {
            let candidateLower = floor(paddedLo / step + 1e-9) * step
            let candidateUpper = ceil(paddedHi / step - 1e-9) * step
            let intervals = Int(((candidateUpper - candidateLower) / step).rounded())
            if intervals >= 2 && intervals <= limit {
                chosenStep = step
                lower = candidateLower
                upper = candidateUpper
                break
            }
        }

        let count = Swift.max(Int(((upper - lower) / chosenStep).rounded()), 2)
        return (0...count).map { cleanFloat(lower + Double($0) * chosenStep) }
    }

    private static func cleanFloat(_ value: Double) -> Double {
        (value * 1_000).rounded() / 1_000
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
            // 标签内容是金额（「月均 1.2万」）：仅统计图内使用，不走 ImageRenderer，可安全打码
            .privacyRedacted()
    }
}
