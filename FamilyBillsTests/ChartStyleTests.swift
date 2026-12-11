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
}
