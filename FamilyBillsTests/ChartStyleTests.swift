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

    @Test("Y 轴美观刻度：覆盖峰值且均匀递增")
    func niceAxisTicksScaleCleanly() {
        #expect(ChartStyle.niceAxisTicks(max: 0) == [0])
        #expect(ChartStyle.niceAxisTicks(max: -100) == [0])
        #expect(ChartStyle.niceAxisTicks(max: .nan) == [0])
        #expect(ChartStyle.niceAxisTicks(max: 32_679.69, intervals: 2) == [0, 20_000, 40_000])
        #expect(ChartStyle.niceAxisTicks(max: 9_200, intervals: 2) == [0, 5_000, 10_000])
        #expect(ChartStyle.niceAxisTicks(max: 2_400, intervals: 2) == [0, 1_500, 3_000])
        #expect(ChartStyle.niceAxisTicks(max: 4_800, intervals: 2) == [0, 2_500, 5_000])
        #expect(ChartStyle.niceAxisTicks(max: 12_000, intervals: 2) == [0, 10_000, 20_000])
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
}
