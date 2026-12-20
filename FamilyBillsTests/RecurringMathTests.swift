import Foundation
import Testing
@testable import FamilyBills

/// 周期账单数学与财务日历推算测试（FamilyBills/Core/Utilities/RecurringMath.swift）
@Suite("周期账单数学与日历")
struct RecurringMathTests {
    private func makeRule(
        frequency: String,
        dayOfMonth: Int? = nil,
        dayOfWeek: Int? = nil,
        monthOfYear: Int? = nil,
        intervalDays: Int? = nil,
        startDate: String? = nil,
        endDate: String? = nil,
        lastGeneratedOn: String? = nil,
        active: Bool = true
    ) -> Recurring {
        Recurring(
            id: 1,
            type: .expense,
            amount: 100,
            categoryId: 2,
            categoryName: "订阅",
            categoryIcon: "repeat",
            categoryColor: "#0E7A5E",
            memberId: 1,
            memberNickname: "我",
            frequency: frequency,
            dayOfMonth: dayOfMonth,
            dayOfWeek: dayOfWeek,
            monthOfYear: monthOfYear,
            intervalDays: intervalDays,
            note: nil,
            active: active,
            startDate: startDate,
            endDate: endDate,
            lastGeneratedOn: lastGeneratedOn
        )
    }

    @Test("INTERVAL 频率按整除对齐总期数与已还期数，不生成超过 endDate 的期次")
    func intervalProgressAndPlanNeverExceedEndDate() {
        let rule = makeRule(
            frequency: APIConstants.frequencyInterval,
            intervalDays: 5,
            startDate: "2026-01-01",
            endDate: "2026-01-09"
        )
        // 01-01 与 01-06 共 2 期（01-11 超过 endDate，绝不能四舍五入多算为 3 期）
        let progressAt4 = RecurringMath.progress(rule, today: "2026-01-04")
        #expect(progressAt4?.totalPeriods == 2)
        #expect(progressAt4?.paidPeriods == 1)
        #expect(progressAt4?.remainingPeriods == 1)

        let planAt4 = RecurringMath.plan(rule, today: "2026-01-04")
        #expect(planAt4?.total == 2)
        #expect(planAt4?.paid == 1)
        #expect(planAt4?.upcoming.map(\.due) == ["2026-01-06"])
        #expect(planAt4?.upcoming.allSatisfy { $0.due <= "2026-01-09" } == true)
    }

    @Test("INTERVAL 财务日历跨月快进不跳过恰好落在每月 1 号的扣款日")
    func intervalRecurringDuesIncludesFirstDayOfMonth() {
        let rule = makeRule(
            frequency: APIConstants.frequencyInterval,
            intervalDays: 3,
            startDate: "2026-01-01",
            endDate: "2026-03-31",
            lastGeneratedOn: "2026-01-26"
        )
        // today = 01-27 → 首次严格晚于今天为 01-29；+3 天 = 2026-02-01（恰好落在 2 月 1 号）
        let dues = RecurringMath.recurringDues(for: rule, in: "2026-02", today: "2026-01-27")
        #expect(dues.first == "2026-02-01")
        #expect(Array(dues.prefix(3)) == ["2026-02-01", "2026-02-04", "2026-02-07"])
    }

    @Test("无起止日期的长期月订阅正常参与财务日历")
    func unboundedMonthlySubscriptionAppearsInCalendar() {
        let rule = makeRule(
            frequency: APIConstants.frequencyMonthly,
            dayOfMonth: 15,
            startDate: nil,
            endDate: nil
        )
        let dues = RecurringMath.recurringDues(for: rule, in: "2026-05", today: "2026-05-01")
        #expect(dues == ["2026-05-15"])
    }

    @Test("INTERVAL 锚点恰为今天时 daysUntilNextDue 返回 0")
    func intervalAnchorTodayReturnsZeroDaysUntil() {
        let rule = makeRule(
            frequency: APIConstants.frequencyInterval,
            intervalDays: 7,
            startDate: "2026-06-10"
        )
        #expect(RecurringMath.nextDue(rule, today: "2026-06-10") == "2026-06-10")
        #expect(RecurringMath.daysUntilNextDue(rule, today: "2026-06-10") == 0)
    }

    @Test("INTERVAL intervalDays 配成 0 时按 1 天兜底：不除零、不原地踏步")
    func intervalZeroDaysClampedToOne() {
        let rule = makeRule(
            frequency: APIConstants.frequencyInterval,
            intervalDays: 0,
            startDate: "2026-06-01"
        )
        // 06-01 起每天一期：今天 06-10 的下一期就是今天（gap = 9），间隔一天
        #expect(RecurringMath.nextDue(rule, today: "2026-06-10") == "2026-06-10")
        #expect(RecurringMath.daysUntilNextDue(rule, today: "2026-06-10") == 0)
    }

    @Test("INTERVAL 今天已生成过（lastGeneratedOn == today）时下一期从 anchor + days 起")
    func intervalGeneratedTodaySkipsToNextPeriod() {
        let rule = makeRule(
            frequency: APIConstants.frequencyInterval,
            intervalDays: 7,
            startDate: "2026-06-01",
            lastGeneratedOn: "2026-06-10"
        )
        // 06-10 这一期已经生成：不再返回今天重复扣款
        #expect(RecurringMath.nextDue(rule, today: "2026-06-10") == "2026-06-17")
        #expect(RecurringMath.daysUntilNextDue(rule, today: "2026-06-10") == 7)
    }

    @Test("起始日在未来的规则显示「未开始」而不是「生效中」")
    func futureStartDateReportsPending() {
        let rule = makeRule(
            frequency: APIConstants.frequencyMonthly,
            dayOfMonth: 5,
            startDate: "2026-07-01",
            endDate: "2027-06-30"
        )
        #expect(RecurringMath.status(rule, today: "2026-06-20") == .pending)
        #expect(RecurringMath.status(rule, today: "2026-07-01") == .active)
    }

    @Test("财务日历锚点畸形（日期不存在）不输出垃圾日期也不死循环")
    func recurringDuesMalformedAnchorTerminates() {
        let rule = makeRule(
            frequency: APIConstants.frequencyInterval,
            intervalDays: 3,
            startDate: "2026-01-01",
            endDate: "2026-03-31",
            lastGeneratedOn: "2026-02-99"
        )
        #expect(RecurringMath.recurringDues(for: rule, in: "2026-02", today: "2026-01-27").isEmpty)
        #expect(RecurringMath.recurringDues(for: rule, in: "2026-03", today: "2026-01-27").isEmpty)
    }

    @Test("周频与年频的财务日历日期推算准确")
    func weeklyAndYearlyDues() {
        // 2026-06-01 是周一
        let weekly = makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 1)
        let weeklyDues = RecurringMath.recurringDues(for: weekly, in: "2026-06", today: "2026-05-31")
        #expect(weeklyDues == ["2026-06-01", "2026-06-08", "2026-06-15", "2026-06-22", "2026-06-29"])

        let yearly = makeRule(frequency: APIConstants.frequencyYearly, dayOfMonth: 20, monthOfYear: 8)
        #expect(RecurringMath.recurringDues(for: yearly, in: "2026-08", today: "2026-08-01") == ["2026-08-20"])
        #expect(RecurringMath.recurringDues(for: yearly, in: "2026-07", today: "2026-07-01").isEmpty)
    }
}
