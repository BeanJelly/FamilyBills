import Foundation
import Testing
@testable import FamilyBills

// 性能账本（W2）：列表渲染输入的预计算纯函数——
// LedgerModel.buildDayGroups（账单按日分组 + 日头文案预计算）与
// ChatMessageRowItem.buildRows（消息日期分隔 / 时刻预计算），
// 以及 LedgerModel 缓存 dayGroups 随 items / result / sort 变化重建的语义。

/// 测试夹具：最小字段的普通支出账目
private func fixtureEntry(_ id: Int, day: String) -> Entry {
    Entry(
        id: id,
        type: .expense,
        amount: 12,
        categoryId: 1,
        categoryName: "餐饮",
        categoryIcon: "utensils",
        categoryColor: "#dc8d65",
        memberId: 1,
        memberNickname: "我",
        beneficiary: "HOME",
        accountId: nil,
        accountName: nil,
        occurredOn: day,
        occurredTime: "12:30:00",
        note: nil,
        createdBy: 1,
        createdByNickname: "我",
        updatedBy: 1,
        updatedByNickname: "我",
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: 0),
        version: 1,
        businessKind: .normal,
        sourceEntryId: nil,
        discountAmount: nil,
        budgetNotice: nil,
        anomalyNotice: nil
    )
}

/// 测试夹具：一条已入库的聊天消息
private func fixtureMessage(_ seq: String, day: String) -> ChatMessage {
    ChatMessage(
        seq: seq,
        kind: nil,
        senderId: 1,
        clientMessageId: "c-" + seq,
        content: "你好",
        createdAt: LedgerDate.parse(day) ?? Date(timeIntervalSince1970: 0),
        attachments: nil
    )
}

/// 账单按日分组（纯函数部分）：顺序、聚合、服务端日小计、金额排序为空、日头文案预计算
@Suite("账单按日分组预计算")
struct LedgerDayGroupsTests {
    @Test("日期排序：按出现顺序聚合，重复日期进同一组")
    func groupsByDayInOrder() {
        let items = [
            fixtureEntry(1, day: "2026-06-15"),
            fixtureEntry(2, day: "2026-06-16"),
            fixtureEntry(3, day: "2026-06-15"),
        ]
        let groups = LedgerModel.buildDayGroups(items, days: [], amountSort: false)
        #expect(groups.map(\.date) == ["2026-06-15", "2026-06-16"])
        #expect(groups[0].items.map(\.id) == [1, 3])
        #expect(groups[1].items.map(\.id) == [2])
        // 没有服务端小计时 income / expense 保持 nil
        #expect(groups[0].income == nil && groups[0].expense == nil)
    }

    @Test("日小计映射服务端 days；该日无小计为 nil")
    func mapsServerDayTotals() {
        let items = [fixtureEntry(1, day: "2026-06-15"), fixtureEntry(2, day: "2026-06-16")]
        let days = [DayTotal(date: "2026-06-15", income: 8, expense: 30)]
        let groups = LedgerModel.buildDayGroups(items, days: days, amountSort: false)
        #expect(groups[0].income == 8)
        #expect(groups[0].expense == 30)
        #expect(groups[1].income == nil)
        #expect(groups[1].expense == nil)
    }

    @Test("金额排序返回空（列表平铺，不分组）")
    func amountSortReturnsEmpty() {
        let items = [fixtureEntry(1, day: "2026-06-15")]
        #expect(LedgerModel.buildDayGroups(items, days: [], amountSort: true).isEmpty)
    }

    @Test("dayLabel 在分组时预计算：今天 → 「今天」，其它日期与 LedgerDate.dayLabel 一致")
    func precomputesDayLabel() {
        let today = LedgerDate.today()
        let todayGroups = LedgerModel.buildDayGroups([fixtureEntry(1, day: today)],
                                                     days: [], amountSort: false)
        #expect(todayGroups.count == 1)
        #expect(todayGroups[0].dayLabel == "今天")

        let pastGroups = LedgerModel.buildDayGroups([fixtureEntry(1, day: "2026-06-15")],
                                                    days: [], amountSort: false)
        #expect(pastGroups[0].dayLabel == LedgerDate.dayLabel("2026-06-15"))
        #expect(pastGroups[0].dayLabel != "2026-06-15")
    }
}

/// LedgerModel 的缓存 dayGroups：items / result / sort 任一变化即重建（didSet）
@MainActor
@Suite("LedgerModel 分组缓存重建")
struct LedgerModelDayGroupsTests {
    @Test("items / result 变化即重建；金额排序清空，切回日期排序重建")
    func rebuildsCachedDayGroups() {
        let model = LedgerModel()
        // 初始（尚未加载）没有分组
        #expect(model.dayGroups.isEmpty)

        model.items = [
            fixtureEntry(1, day: "2026-06-15"),
            fixtureEntry(2, day: "2026-06-15"),
            fixtureEntry(3, day: "2026-06-16"),
        ]
        #expect(model.dayGroups.count == 2)
        #expect(model.dayGroups[0].items.count == 2)
        #expect(model.dayGroups[1].items.count == 1)

        // 服务端日小计随 result 到达
        let totals = Totals(income: 0, expense: 24, balance: -24, count: 2,
                            ordinaryIncome: nil, refundIncome: nil, discountTotal: nil)
        let page = EntriesPage(items: [], total: 3, page: 1, size: 20, totals: totals,
                               days: [DayTotal(date: "2026-06-15", income: 5, expense: 24)])
        model.result = page
        #expect(model.dayGroups[0].income == 5)
        #expect(model.dayGroups[0].expense == 24)
        #expect(model.dayGroups[1].income == nil)
        #expect(model.dayGroups[1].expense == nil)

        // 切金额排序：缓存清空（列表平铺）
        model.sort = .amountDesc
        #expect(model.dayGroups.isEmpty)

        // 切回日期排序：分组重建（顺序仍按数据出现顺序）
        model.sort = .dateAsc
        #expect(model.dayGroups.count == 2)
        #expect(model.dayGroups[0].date == "2026-06-15")
        #expect(model.dayGroups[0].income == 5)
    }
}

/// 聊天消息行的渲染输入预计算：首行必有日期分隔、跨日切换处分隔、非分隔行文案为空
@Suite("聊天消息行渲染输入预计算")
struct PerfChatMessageRowItemTests {
    @Test("首条必有日期分隔；同一天后续行不再分隔")
    func sameDayShowsDividerOnlyOnce() {
        let rows = ChatMessageRowItem.buildRows([
            fixtureMessage("1", day: "2026-06-15T09:00:00"),
            fixtureMessage("2", day: "2026-06-15T21:30:00"),
        ])
        #expect(rows.count == 2)
        #expect(rows[0].showsDayDivider)
        #expect(!rows[1].showsDayDivider)
        // 分隔行有日头文案；非分隔行文案为空
        #expect(rows[0].dayLabel == LedgerDate.dayLabel("2026-06-15"))
        #expect(rows[1].dayLabel.isEmpty)
        // 时刻在合并时已算好
        #expect(!rows[0].timeLabel.isEmpty && !rows[1].timeLabel.isEmpty)
        #expect(rows[1].id == "2")
    }

    @Test("跨日切换处分隔并带新一天文案")
    func crossDayAddsDivider() {
        let rows = ChatMessageRowItem.buildRows([
            fixtureMessage("1", day: "2026-06-15T23:00:00"),
            fixtureMessage("2", day: "2026-06-16T08:00:00"),
        ])
        #expect(rows[0].showsDayDivider)
        #expect(rows[1].showsDayDivider)
        #expect(rows[1].dayLabel == LedgerDate.dayLabel("2026-06-16"))
        #expect(LedgerDate.string(from: rows[1].message.createdAt) == "2026-06-16")
    }
}
