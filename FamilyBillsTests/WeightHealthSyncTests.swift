import Foundation
import Testing
@testable import FamilyBills

/// Apple 健康导入规划（FamilyBills/Core/Services/HealthWeightService.swift 的 planImport 纯函数）
@Suite("健康体重导入规划")
struct WeightHealthSyncTests {
    /// 构造一条健康样本：hour 决定同日内「最新」的判定
    private func sample(_ kg: String, _ day: String, hour: Double, isFromSelf: Bool = false) -> HealthWeightSample {
        HealthWeightSample(
            weightKg: Decimal(string: kg, locale: nil) ?? 0,
            recordedOn: day,
            date: Date(timeIntervalSince1970: 1_800_000_000 + hour * 3_600),
            isFromSelf: isFromSelf
        )
    }

    private func item(id: Int, member: Int, day: String, kg: String) -> WeightItem {
        WeightItem(
            id: id,
            memberId: member,
            nickname: "成员" + String(member),
            recordedOn: day,
            weightKg: Decimal(string: kg, locale: nil) ?? 0,
            bodyFatPct: nil
        )
    }

    @Test("同日多条只保留最新一条")
    func sameDayKeepsLatest() {
        let planned = HealthWeightService.planImport(
            samples: [
                sample("72.5", "2026-12-10", hour: 8),
                sample("73.1", "2026-12-10", hour: 20),
                sample("71.8", "2026-12-11", hour: 9),
            ],
            existing: [],
            userID: 1
        )
        #expect(planned.count == 2)
        // 12-10 保留 20 点那条 73.1，丢弃 8 点的 72.5
        #expect(planned.first?.weightKg == Decimal(string: "73.1", locale: nil))
        #expect(planned.map(\.recordedOn) == ["2026-12-10", "2026-12-11"])
    }

    @Test("跳过本 App 自己写入的样本（isFromSelf == true）")
    func skipsSelfWrittenSamples() {
        let planned = HealthWeightService.planImport(
            samples: [
                sample("70.0", "2026-12-10", hour: 8, isFromSelf: true),
                sample("72.0", "2026-12-10", hour: 9),
            ],
            existing: [],
            userID: 1
        )
        // 自写样本被排除，只剩第三方来源那条
        #expect(planned.map(\.weightKg) == [Decimal(string: "72.0", locale: nil)])
        #expect(planned.map(\.isFromSelf) == [false])
    }

    @Test("跳过本人已有日期；其它成员同日不影响")
    func skipsExistingDaysForSameMemberOnly() {
        let planned = HealthWeightService.planImport(
            samples: [
                sample("72.0", "2026-12-10", hour: 8),
                sample("73.0", "2026-12-11", hour: 8),
            ],
            existing: [
                item(id: 1, member: 1, day: "2026-12-10", kg: "70.5"),
                item(id: 2, member: 2, day: "2026-12-11", kg: "55.0"),
            ],
            userID: 1
        )
        // 12-10 本人（成员 1）已有记录 → 跳过；12-11 只有成员 2 有 → 不受影响，照常导入
        #expect(planned.map(\.recordedOn) == ["2026-12-11"])
        #expect(planned.map(\.weightKg) == [Decimal(string: "73.0", locale: nil)])
    }

    @Test("输出按日期升序")
    func outputIsAscending() {
        let planned = HealthWeightService.planImport(
            samples: [
                sample("74.0", "2026-12-12", hour: 8),
                sample("72.0", "2026-12-10", hour: 8),
                sample("73.0", "2026-12-11", hour: 8),
            ],
            existing: [],
            userID: 1
        )
        #expect(planned.map(\.recordedOn) == ["2026-12-10", "2026-12-11", "2026-12-12"])
    }

    @Test("未来的体重样本不进导入计划（今天的照常导入）")
    func skipsFutureDatedSamples() {
        let today = LedgerDate.today()
        let yesterday = LedgerDate.shiftDays(today, -1)
        let tomorrow = LedgerDate.shiftDays(today, 1)
        let planned = HealthWeightService.planImport(
            samples: [
                sample("71.0", tomorrow, hour: 8),
                sample("72.0", today, hour: 8),
                sample("73.0", yesterday, hour: 8),
            ],
            existing: [],
            userID: 1
        )
        // 明天的样本被过滤（健康库可能预录了计划数据），今天和昨天的按日期升序保留
        #expect(planned.map(\.recordedOn) == [yesterday, today])
        #expect(planned.map(\.weightKg) == [
            Decimal(string: "73.0", locale: nil)!,
            Decimal(string: "72.0", locale: nil)!,
        ])
    }
}
