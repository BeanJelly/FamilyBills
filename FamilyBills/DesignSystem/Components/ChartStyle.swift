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
    /// X 轴标签挂在透明标线的底部注释上（做法见 ChartMonthLabel 的说明）：注释与绘图区底边的间距
    static let xLabelSpacing: CGFloat = 9
    /// 标签行在图表内占的高度（间距 + 16pt 高的选中月胶囊），用 chartPlotStyle 的底部留白留出来
    static let xLabelAreaHeight: CGFloat = 25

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

    /// 坐标轴金额紧凑写法：0 → "0"；5000 → "5千"；15000 → "1.5万"；40000 → "4万"。
    /// 量级阈值先按整数四舍五入再判断：999.6 是「1千」，不是 "1000"；9,999.6 是「1万」
    static func compactAxisAmount(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let magnitude = abs(value).rounded()
        if magnitude < 0.5 { return "0" }
        let sign = value < 0 ? "−" : ""
        if magnitude >= 100_000_000 {
            // 亿：0.1 亿步进的写法仍读得顺；更长的小数由 compactDecimal 收敛到一位
            let yi = (magnitude / 100_000_000 * 10).rounded() / 10
            return sign + compactDecimal(yi) + "亿"
        }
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
        return sign + String(safeInt(magnitude, fallback: 0))
    }

    /// 去掉整数末尾的 ".0"（1.0 → "1"；1.5 → "1.5"）
    private static func compactDecimal(_ value: Double) -> String {
        let tenthsValue = (value * 10).rounded()
        // Int(Double) 越界会直接崩溃：异常大值降级为 Double 描述串，绝不 trap
        guard tenthsValue.isFinite, tenthsValue.magnitude < 9_000_000_000_000_000 else {
            return String(value)
        }
        let tenths = Int(tenthsValue)
        let whole = tenths / 10
        let frac = tenths % 10
        if frac == 0 {
            return String(whole)
        }
        return String(whole) + "." + String(frac)
    }

    /// Double → Int 的安全转换（越界 / NaN 返回 fallback）：Int(Double) 超出可表示范围直接崩溃
    private static func safeInt(_ value: Double, fallback: Int) -> Int {
        guard value.isFinite, value >= -9_000_000_000_000_000, value <= 9_000_000_000_000_000 else {
            return fallback
        }
        return Int(value)
    }

    /// 紧凑小数刻度（体重 / 指标等非金额轴）：68.0 → "68"；68.5 → "68.5"；68.25 → "68.2"
    static func compactDecimalValue(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if abs(value) < 0.05 { return "0" }
        let sign = value < 0 ? "−" : ""
        return sign + compactDecimal(abs(value))
    }

    /// 为非零基线折线图（体重趋势）生成紧贴实际数据区间的均匀 Y 轴刻度。
    /// **只给体重这类小量级用**：步长表最大到 100，金额图表一律用 `amountTicks`
    ///（分类走势曾误用它，月峰值近万元时算出 107 个刻度，真机上糊成一团）。
    /// 自动按跨度挑选整洁步长（0.2 / 0.5 / 1 / 2 / 5 / 10…），并预留上下呼吸边距，
    /// 避免曲线被 0 基线压成一条直线，也避免极值紧贴上下边缘。
    static func niceRangeTicks(min minValue: Double, max maxValue: Double,
                               maxIntervals: Int = 4, floorAtZero: Bool = true) -> [Double] {
        guard minValue.isFinite, maxValue.isFinite else { return [0, 1] }
        let lo = Swift.min(minValue, maxValue)
        let hi = Swift.max(minValue, maxValue)
        let span = hi - lo

        // 单点或全程无波动：以该值为中心上下各留 1 单位，避免 Y 轴塌缩。
        // floorAtZero 只压非负数据：数据本身在零下（floorAtZero 是柱状图的口径，不是硬钳到 0）时
        // 再钳 0 会把曲线压出显示区
        if span < 0.01 {
            let center = (lo * 2).rounded() / 2
            let lower = floorAtZero && lo >= 0 ? Swift.max(center - 1, 0) : center - 1
            return [cleanFloat(lower), cleanFloat(lower + 1), cleanFloat(lower + 2)]
        }

        let pad = Swift.max(span * 0.06, 0.25)
        let paddedLo = floorAtZero && lo >= 0 ? Swift.max(lo - pad, 0) : lo - pad
        let paddedHi = hi + pad
        let limit = Swift.max(maxIntervals, 2)

        let steps: [Double] = [0.2, 0.5, 1, 2, 5, 10, 20, 50, 100]
        var chosenStep = steps[steps.count - 1]
        var lower = floor(paddedLo / chosenStep + 1e-9) * chosenStep
        var upper = ceil(paddedHi / chosenStep - 1e-9) * chosenStep

        for step in steps {
            let candidateLower = floor(paddedLo / step + 1e-9) * step
            let candidateUpper = ceil(paddedHi / step - 1e-9) * step
            let intervals = safeInt(((candidateUpper - candidateLower) / step).rounded(), fallback: limit + 1)
            if intervals >= 2 && intervals <= limit {
                chosenStep = step
                lower = candidateLower
                upper = candidateUpper
                break
            }
        }

        // 步长表选不出更粗步长而数据跨度异常大时兜底：刻度最多 24 个，
        // 否则几百个标签会糊满整张图表（ Int(Double) 越界还要先经 safeInt 防崩）
        let count = Swift.max(safeInt(((upper - lower) / chosenStep).rounded(), fallback: maxNiceTicks), 2)
        let capped = Swift.min(count, maxNiceTicks)
        return (0...capped).map { cleanFloat(lower + Double($0) * chosenStep) }
    }

    /// niceRangeTicks 的刻度数硬上限（体重轴正常 3–5 个，24 已远超任何合理场景）
    private static let maxNiceTicks = 24

    private static func cleanFloat(_ value: Double) -> Double {
        (value * 1_000).rounded() / 1_000
    }

    // MARK: - 自适应 Y 轴（金额）

    /// 金额类图表的 Y 轴刻度：步长在 1 / 2 / 3 / 4 / 5 × 10ⁿ 里选「上下界之间放得进 maxIntervals 格的最小一个」，
    /// 从几元到几百万元都适用，刻度最多 maxIntervals + 1 个。趋势柱图、堆叠结构图、分类走势折线共用。
    /// - baselineAtZero：true = 柱状图，区间一定含 0（数据没有负值时从 0 起）；
    ///   false = 折线图，贴着数据区间上下留白，数据没有负值时不低于 0。
    static func amountTicks(min minValue: Double, max maxValue: Double,
                            baselineAtZero: Bool, maxIntervals: Int = 4) -> [Double] {
        guard minValue.isFinite, maxValue.isFinite else { return [0] }
        let lo = Swift.min(minValue, maxValue)
        let hi = Swift.max(minValue, maxValue)
        let hasNegative = lo < -0.005
        let limit = Swift.max(maxIntervals, 1)

        var rangeLo = lo
        var rangeHi = hi
        if baselineAtZero {
            rangeLo = Swift.min(0, lo)
            rangeHi = Swift.max(0, hi)
        } else {
            // 留白取数据幅度的 6%；数据几乎不波动时按量级留 2%，避免区间塌缩
            let pad = Swift.max((hi - lo) * 0.06, Swift.max(abs(lo), abs(hi)) * 0.02)
            rangeLo = hasNegative ? lo - pad : Swift.max(lo - pad, 0)
            rangeHi = hi + pad
        }

        // 步长从 1 元起按 1 → 2 → 3 → 4 → 5 → 10 → 20 → 30 → 40 → 50 … 逐级放大，直到上下界之间放得下。
        // 3 和 4 也算整洁步长（刻度文字 3千 / 9千 / 1.2万 都读得顺）：只有 1 / 2 / 5 时，峰值落在两档之间
        // 会让图上方空出三分之一（2026-12-21 看截图后加的）。
        // 数据区间整体不足 1 元时从 0.01 元起步（0.01 → 0.05 → 0.1 → 0.5 → 1 …）：
        // 几毛钱的波动按 1 元步长会整条压平
        var power = (rangeHi - rangeLo) > 0 && (rangeHi - rangeLo) < 1 ? 0.01 : 1.0
        var factor = 1.0
        var step = 1.0
        var lower = 0.0
        var upper = 0.0
        var intervals = 0.0
        while true {
            step = factor * power
            lower = (rangeLo / step).rounded(.down) * step
            upper = (rangeHi / step).rounded(.up) * step
            intervals = ((upper - lower) / step).rounded()
            // 放得下就停；区间异常溢出成 ±inf / NaN 也停（再放大只会产出 inf 步长）。
            // 不再给 power 设 10¹⁵ 上限后硬截断：截断时 upper 远低于数据峰值，图顶直接溢出
            if !intervals.isFinite || !upper.isFinite || intervals <= Double(limit) { break }
            if factor < 5 {
                factor += 1
            } else {
                factor = 1
                power *= 10
                // 步长再往上就盖不住 Double 量级的异常数据了：按当前步长收敛，不再放大
                if power.isInfinite { break }
            }
        }
        // Swift.min(NaN, limit) 会原样返回 NaN，Int(NaN) 直接崩溃：先做有限性防御
        let fitted = intervals.isFinite ? Swift.min(intervals, Double(limit)) : Double(limit)
        let safeCount = Swift.max(Int(fitted), 1)
        let count = Swift.min(safeCount, limit)
        guard lower.isFinite, step.isFinite else { return [0] }
        return (0...count).map { lower + Double($0) * step }
    }

    /// 刻度间距（不足 2 个刻度时为 0）；配 axisAmountLabel(_:step:) 用
    static func tickStep(_ ticks: [Double]) -> Double {
        guard ticks.count > 1 else { return 0 }
        return ticks[1] - ticks[0]
    }

    /// Y 轴刻度的金额文字：在 compactAxisAmount 的基础上按步长补足精度，相邻刻度不会显示成同一个数
    ///（步长 200 时 10,200 → "1.02万"，不会和 10,000 一样显示成 "1万"；步长 50 时 1,050 → "1050"，不会压成 "1千"）。
    /// 步长不足 1 元（amountTicks 在数据区间 < 1 时生成 0.01…0.5 步长）按步长位数显示 1–2 位小数，
    /// 否则 0.4 / 0.6 会被 compactAxisAmount 一起压成 "0"。
    /// 图里的注释胶囊（「月均 4千」）要的是约数，仍用 compactAxisAmount。
    static func axisAmountLabel(_ value: Double, step: Double) -> String {
        guard value.isFinite, step.isFinite, step > 0 else { return compactAxisAmount(value) }
        let magnitude = abs(value)
        let sign = value < 0 ? "−" : ""
        if step < 1 {
            // 小数步长：0.01–0.05 两位小数、0.1–0.5 一位小数；整数部分按步长位数取整
            let decimals = step < 0.1 ? 2 : 1
            let multiplier = decimals == 1 ? 10.0 : 100.0
            let units = (magnitude * multiplier).rounded()
            guard units.isFinite, units < 9_000_000_000_000_000 else { return compactAxisAmount(value) }
            let whole = Int(units) / Int(multiplier)
            let rest = Int(units) % Int(multiplier)
            if rest == 0 { return sign + String(whole) }
            var fraction = String(rest)
            if decimals == 2, rest < 10 { fraction = "0" + fraction }
            while fraction.count > 1, fraction.hasSuffix("0") {
                fraction = String(fraction.dropLast())
            }
            return sign + String(whole) + "." + fraction
        }
        if magnitude >= 10_000, step < 100 {
            // 万位但步长不到 100：两位小数的「万」仍会撞车（步长 25 时 10,000 与 10,025
            // 都显示成 "1万"），直接写整数保证相邻刻度不重标签
            let roundedMagnitude = magnitude.rounded()
            guard roundedMagnitude < 9_000_000_000_000_000 else { return compactAxisAmount(value) }
            return sign + String(Int(roundedMagnitude))
        }
        if magnitude >= 10_000, step < 1_000 {
            // 万位、步长不到 1 千：补到 2 位小数
            let hundredths = (magnitude / 10_000 * 100).rounded()
            guard hundredths < 9_000_000_000_000_000 else { return compactAxisAmount(value) }
            let whole = Int(hundredths) / 100
            let rest = Int(hundredths) % 100
            if rest == 0 {
                return sign + String(whole) + "万"
            }
            if rest % 10 == 0 {
                return sign + String(whole) + "." + String(rest / 10) + "万"
            }
            let paddedRest = rest < 10 ? "0" + String(rest) : String(rest)
            return sign + String(whole) + "." + paddedRest + "万"
        }
        if magnitude >= 1_000, step < 100 {
            // 千位、步长不到 100（如 1,050）：直接写整数，不压成「1千」
            return sign + String(Int(magnitude.rounded()))
        }
        return compactAxisAmount(value)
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

/// X 轴月份标签：选中月是高对比胶囊，其余是灰色数字（统计页月度趋势、分类走势抽屉共用）
///
/// 不走系统轴的 `AxisValueLabel`：数值轴的系统标签是从刻度处起向右排的——左缘在刻度右侧约 5pt，
/// 换多长的文字都不变，`anchor: .top` 不起作用（运行 #71 / #72 的截图逐像素相同）；域右边界容不下
/// 的最后一个标签整条不显示（分类走势抽屉因此没有「12」）。现在每个刻度画一条透明的 `RuleMark(x:)`，
/// 标签挂它的 `.annotation(position: .bottom, alignment: .center)` 上：注释按标线水平居中，正好对准
/// 数据点。系统轴用 `.chartXAxis(.hidden)` 收掉，标签行的高度用 `chartPlotStyle` 的底部留白留出
///（`ChartStyle.xLabelSpacing` / `xLabelAreaHeight`）。注释要写 `overflowResolution: .init(x: .disabled,
/// y: .disabled)`：默认的自动处理会把超出绘图区的注释挪回绘图区里。
@MainActor struct ChartMonthLabel: View {
    let month: Int
    let isActive: Bool

    var body: some View {
        if isActive {
            ChartMonthCapsule(month: month)
        } else {
            Text(String(month))
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(Theme.textMuted)
        }
    }
}

/// 图表内嵌参考线注释小胶囊（实底衬托：压在曲线 / 柱体上文字仍清楚，半透明底会让曲线从字后面透出来）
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
                    .fill(Theme.panel)
            )
            // 标签内容是金额（「月均 1.2万」）：仅统计图内使用，不走 ImageRenderer，可安全打码
            .privacyRedacted()
    }
}
