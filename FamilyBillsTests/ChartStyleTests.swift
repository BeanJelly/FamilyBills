import Foundation
import Testing
@testable import FamilyBills

/// 图表底座工具测试（FamilyBills/DesignSystem/Components/ChartStyle.swift）
@Suite("图表坐标与刻度")
struct ChartStyleTests {
    @Test("紧凑中文金额刻度：零、百、千、万与边界进位")
    func compactAxisAmountFormatting() {
        #expect(ChartStyle.compactAxisAmount(0) == "0")
        #expect(ChartStyle.compactAxisAmount(0.4) == "0")
        #expect(ChartStyle.compactAxisAmount(-0.3) == "0")
        #expect(ChartStyle.compactAxisAmount(500) == "500")
        #expect(ChartStyle.compactAxisAmount(1_000) == "1千")
        #expect(ChartStyle.compactAxisAmount(1_500) == "1.5千")
        #expect(ChartStyle.compactAxisAmount(5_000) == "5千")
        #expect(ChartStyle.compactAxisAmount(9_980) == "1万")
        #expect(ChartStyle.compactAxisAmount(10_000) == "1万")
        #expect(ChartStyle.compactAxisAmount(15_000) == "1.5万")
        #expect(ChartStyle.compactAxisAmount(40_000) == "4万")
        #expect(ChartStyle.compactAxisAmount(-15_000) == "−1.5万")
        #expect(ChartStyle.compactAxisAmount(.nan) == "0")
        #expect(ChartStyle.compactAxisAmount(.infinity) == "0")
    }

    @Test("金额 Y 轴自适应刻度：步长随量级放大，最多 maxIntervals + 1 个")
    func amountTicksAdaptToMagnitude() {
        // 分类走势折线：峰值 ¥9,980 时 5 个刻度（以前误用体重的 niceRangeTicks，会算出 107 个）
        #expect(ChartStyle.amountTicks(min: 80, max: 9_980, baselineAtZero: false) == [0, 3_000, 6_000, 9_000, 12_000])
        // 柱状图从 0 起
        #expect(ChartStyle.amountTicks(min: 0, max: 8_000, baselineAtZero: true) == [0, 2_000, 4_000, 6_000, 8_000])
        #expect(ChartStyle.amountTicks(min: 0, max: 12_000, baselineAtZero: true) == [0, 3_000, 6_000, 9_000, 12_000])
        #expect(ChartStyle.amountTicks(min: 0, max: 32_679.69, baselineAtZero: true) == [0, 10_000, 20_000, 30_000, 40_000])
        #expect(ChartStyle.amountTicks(min: 0, max: 85, baselineAtZero: true) == [0, 30, 60, 90])
        #expect(ChartStyle.amountTicks(min: 0, max: 1_234_567, baselineAtZero: true) == [0, 400_000, 800_000, 1_200_000, 1_600_000])
        // 几乎不波动：贴着数据留白，不从 0 起
        #expect(ChartStyle.amountTicks(min: 3_000, max: 3_100, baselineAtZero: false) == [2_900, 3_000, 3_100, 3_200])
        // 有负值：下探到 0 以下
        #expect(ChartStyle.amountTicks(min: -1_200, max: 3_080, baselineAtZero: false) == [-2_000, 0, 2_000, 4_000])
        // 退化输入
        #expect(ChartStyle.amountTicks(min: 0, max: 0, baselineAtZero: true) == [0, 1])
        #expect(ChartStyle.amountTicks(min: .nan, max: 1, baselineAtZero: true) == [0])
    }

    @Test("Y 轴刻度文字：步长细时补足精度，相邻刻度不重复")
    func axisAmountLabelFollowsStep() {
        #expect(ChartStyle.axisAmountLabel(15_000, step: 5_000) == "1.5万")
        #expect(ChartStyle.axisAmountLabel(10_000, step: 200) == "1万")
        #expect(ChartStyle.axisAmountLabel(10_200, step: 200) == "1.02万")
        #expect(ChartStyle.axisAmountLabel(1_050, step: 50) == "1050")
        #expect(ChartStyle.axisAmountLabel(1_100, step: 100) == "1.1千")
        #expect(ChartStyle.axisAmountLabel(-2_000, step: 2_000) == "−2千")
        #expect(ChartStyle.axisAmountLabel(0, step: 1) == "0")
        // 3 / 4 倍的步长，刻度文字也是准的
        #expect(ChartStyle.axisAmountLabel(9_000, step: 3_000) == "9千")
        #expect(ChartStyle.axisAmountLabel(12_000, step: 3_000) == "1.2万")
        #expect(ChartStyle.axisAmountLabel(16_000, step: 4_000) == "1.6万")
    }

    @Test("非零基线自适应刻度：紧贴体重波动区间、不从 0 起步")
    func niceRangeTicksAdaptToWeightSpan() {
        // 小波动（68.2–68.7 kg）：0.5 kg 步长
        #expect(ChartStyle.niceRangeTicks(min: 68.2, max: 68.7) == [67.5, 68, 68.5, 69])
        // 中等波动（68.1–69.4 kg）：1 kg 步长
        #expect(ChartStyle.niceRangeTicks(min: 68.1, max: 69.4) == [67, 68, 69, 70])
        // 较大波动（62.0–66.0 kg）：2 kg 步长
        #expect(ChartStyle.niceRangeTicks(min: 62.0, max: 66.0) == [60, 62, 64, 66, 68])
        // 多成员大跨度（52–78 kg）：10 kg 步长，不会从 0 开始
        #expect(ChartStyle.niceRangeTicks(min: 52, max: 78) == [50, 60, 70, 80])
        // 零波动（全程 65.0 kg）：上下各留 1 kg，不塌缩
        #expect(ChartStyle.niceRangeTicks(min: 65, max: 65) == [64, 65, 66])
        // 小数紧凑显示
        #expect(ChartStyle.compactDecimalValue(68.0) == "68")
        #expect(ChartStyle.compactDecimalValue(68.5) == "68.5")
        #expect(ChartStyle.compactDecimalValue(68.2) == "68.2")
    }

    @Test("金额刻度小量级：数据区间不足 1 元时用小数步长，不整条压平")
    func amountTicksBelowOneYuan() {
        // 0–0.8 元：0.2 元步长、5 个刻度（浮点乘加的尾巴不做字面量相等比较，按结构断言）
        let baseline = ChartStyle.amountTicks(min: 0, max: 0.8, baselineAtZero: true)
        #expect(baseline.count == 5)
        #expect(baseline.first == 0)
        #expect(baseline.count > 1 && baseline[1] == 0.2)
        if let last = baseline.last {
            #expect(last >= 0.8)
        }

        // 折线图留白后同样落到小数步长：首刻度 ≤ 数据下界，末刻度 ≥ 数据上界
        let lineTicks = ChartStyle.amountTicks(min: 0.2, max: 0.9, baselineAtZero: false)
        #expect(lineTicks.count == 5)
        if let first = lineTicks.first, let last = lineTicks.last {
            #expect(first <= 0.2)
            #expect(last >= 0.9)
        }
    }

    @Test("Y 轴刻度文字：小数步长（step < 1）补足精度")
    func axisAmountLabelWithFractionalStep() {
        #expect(ChartStyle.axisAmountLabel(0.05, step: 0.01) == "0.05")
        #expect(ChartStyle.axisAmountLabel(1.05, step: 0.01) == "1.05")
        #expect(ChartStyle.axisAmountLabel(2.5, step: 0.5) == "2.5")
        #expect(ChartStyle.axisAmountLabel(0.3, step: 0.1) == "0.3")
        #expect(ChartStyle.axisAmountLabel(-1.2, step: 0.5) == "−1.2")
    }

    @Test("极端量级（1e15 及以上）不崩溃，兜底成可读的描述")
    func extremeMagnitudesStaySafe() {
        // 步长在 3×10¹⁴ 收敛：5 个刻度正好盖住 1e15（这些值都是可精确表示的 Double，可逐值比较）
        #expect(ChartStyle.amountTicks(min: 0, max: 1e15, baselineAtZero: true)
            == [0, 3e14, 6e14, 9e14, 1.2e15])
        // 亿级紧凑写法走完整分支：不崩、不出现科学计数法
        #expect(ChartStyle.compactAxisAmount(999.6) == "1千")
        #expect(ChartStyle.compactAxisAmount(1e15) == "10000000亿")
        #expect(ChartStyle.axisAmountLabel(1e15, step: 1000) == "10000000亿")
        #expect(ChartStyle.compactAxisAmount(1e20) != "")
        #expect(ChartStyle.compactDecimalValue(1e20) != "")
    }

    @Test("niceRangeTicks 数据在零下时 floorAtZero 不硬钳到 0")
    func niceRangeTicksWithNegativeDataAndFloorAtZero() {
        // 全负区间：柱状图的 floorAtZero 口径不把负数据钳平
        #expect(ChartStyle.niceRangeTicks(min: -3.2, max: -1.1) == [-4, -3, -2, -1, 0])
        // 跨零区间：下界按数据延伸，不从 0 起步
        #expect(ChartStyle.niceRangeTicks(min: -0.8, max: 2.4) == [-2, 0, 2, 4])
        // 单点负值：以该值为中心上下各留 1
        #expect(ChartStyle.niceRangeTicks(min: -65, max: -65) == [-66, -65, -64])
    }
}
