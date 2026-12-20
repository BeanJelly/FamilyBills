import Testing
@testable import FamilyBills

@Suite("主屏快捷功能", .serialized)
struct QuickActionTests {
    @Test("4 个 shortcutType 与 QuickAction 枚举一一对应")
    func shortcutTypesMatchAllCases() {
        let expected: [(QuickAction, String)] = [
            (.addEntry, "net.wangmazi.familybills.quick.addEntry"),
            (.recordWeight, "net.wangmazi.familybills.quick.recordWeight"),
            (.openChat, "net.wangmazi.familybills.quick.openChat"),
            (.openStatistics, "net.wangmazi.familybills.quick.openStatistics")
        ]

        #expect(QuickAction.allCases.count == expected.count)
        for (action, rawType) in expected {
            #expect(action.rawValue == rawType)
            #expect(QuickAction(shortcutType: rawType) == action)
            #expect(QuickAction.allCases.contains(action))
        }
    }

    @Test("未知 shortcutType 返回 nil")
    func unknownShortcutTypeReturnsNil() {
        #expect(QuickAction(shortcutType: "") == nil)
        #expect(QuickAction(shortcutType: "unknown") == nil)
        #expect(QuickAction(shortcutType: "net.wangmazi.familybills.quick.unknown") == nil)
    }

    @MainActor
    @Test("QuickActionBridge 入队、取出一次性消费与清空")
    func bridgeEnqueueTakeAndClear() {
        let bridge = QuickActionBridge.shared
        // 断言中途失败也不能把 shared 的待执行动作泄漏给后续用例
        defer { bridge.clear() }
        bridge.clear()
        #expect(bridge.pending == nil)

        bridge.enqueue(.addEntry)
        #expect(bridge.pending == .addEntry)

        // 新动作覆盖旧的待执行动作
        bridge.enqueue(.openChat)
        #expect(bridge.pending == .openChat)

        // takePending() 取出后自动置 nil，不重复消费
        let taken = bridge.takePending()
        #expect(taken == .openChat)
        #expect(bridge.pending == nil)
        #expect(bridge.takePending() == nil)

        // clear() 清空待执行动作
        bridge.enqueue(.recordWeight)
        #expect(bridge.pending == .recordWeight)
        bridge.clear()
        #expect(bridge.pending == nil)
    }
}
