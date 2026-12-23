import Foundation
import Testing
@testable import FamilyBills

/// 年度预算卡的百分比（FamilyBills/Features/Budget/BudgetYearlyCard.swift）
@Suite("年度预算卡的百分比")
struct BudgetYearlyCardTests {
    @Test("还没用完时封顶 99：99.5% 不会先舍入成 100 而和红绿判断矛盾")
    func capsBelowBudget() {
        #expect(BudgetYearlyCard.displayPercent(spent: 0, total: 120_000) == 0)
        #expect(BudgetYearlyCard.displayPercent(spent: 60_000, total: 120_000) == 50)
        #expect(BudgetYearlyCard.displayPercent(spent: 119_400, total: 120_000) == 99)
        #expect(BudgetYearlyCard.displayPercent(spent: 119_990, total: 120_000) == 99)
    }

    @Test("超支后显示真实百分比，和统计页、Web 端一致")
    func showsRealPercentageOnceOver() {
        #expect(BudgetYearlyCard.displayPercent(spent: 120_000, total: 120_000) == 100)
        #expect(BudgetYearlyCard.displayPercent(spent: 176_400, total: 120_000) == 147)
        #expect(BudgetYearlyCard.displayPercent(spent: 500_000, total: 120_000) == 417)
    }

    @Test("预算不是正数、或比值溢出时不显示")
    func hidesWhenMeaningless() {
        #expect(BudgetYearlyCard.displayPercent(spent: 10, total: 0) == nil)
        #expect(BudgetYearlyCard.displayPercent(spent: 10, total: -5) == nil)
        #expect(BudgetYearlyCard.displayPercent(spent: Decimal.greatestFiniteMagnitude,
                                               total: Decimal.leastNonzeroMagnitude) == nil)
    }
}
