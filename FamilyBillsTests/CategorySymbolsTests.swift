import Testing
import UIKit
@testable import FamilyBills

/// 分类 / 账户图标的映射（FamilyBills/DesignSystem/Components/CategoryIconView.swift）
@Suite("分类图标映射")
struct CategorySymbolsTests {
    @Test("映射到的 SF Symbol 在当前 SDK 里都存在")
    func everyMappedSymbolExists() {
        // SF Symbol 的名字写错不会报编译错，只在运行时显示成空白：这里逐个核对
        let missing = CategorySymbols.allSymbols.filter { UIImage(systemName: $0) == nil }
        let names = missing.joined(separator: "、")
        #expect(missing.isEmpty, "找不到这些 SF Symbol：\(names)")
    }

    @Test("后端种子分类用到的图标都有映射，不回退成通用方块")
    func settlementIconsAreMapped() {
        let fallback = CategorySymbols.symbol(for: "not-an-icon")
        #expect(fallback == "square.grid.2x2")
        // 报销回款（receipt）、代垫收回（hand-coins）是后端的全局种子分类，以前没有映射
        for icon in ["receipt", "hand-coins", "rotate-ccw", "briefcase", "trending-up", "award", "book-open"] {
            #expect(CategorySymbols.symbol(for: icon) != fallback, "「\(icon)」没有映射")
        }
    }
}
