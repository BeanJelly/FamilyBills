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

    @Test("周频的下期扣款日落在规则指定的周几上（与 Web 的 nextRecurringDue 同口径）")
    func weeklyNextDueLandsOnWantedWeekday() {
        // 2026-06-01 是周一、06-02 是周二
        let monday = makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 1)
        // 周二看「每周一」：下一次是 6 天后的周一，不是 7 天后的周二
        #expect(RecurringMath.nextDue(monday, today: "2026-06-02") == "2026-06-08")
        #expect(RecurringMath.daysUntilNextDue(monday, today: "2026-06-02") == 6)
        // 今天就是周一：下一期是下周一
        #expect(RecurringMath.nextDue(monday, today: "2026-06-01") == "2026-06-08")
        #expect(RecurringMath.daysUntilNextDue(monday, today: "2026-06-01") == 7)
        // 明天就是周三：下一期是明天
        let wednesday = makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 3)
        #expect(RecurringMath.nextDue(wednesday, today: "2026-06-02") == "2026-06-03")
        // 周日（7）的规则从周一算：6 天后的周日
        let sunday = makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 7)
        #expect(RecurringMath.nextDue(sunday, today: "2026-06-01") == "2026-06-07")
        // 越界的周几（0 / 9）按周一算，和 frequencyLabel 的收敛一致
        let tooSmall = makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 0)
        #expect(RecurringMath.nextDue(tooSmall, today: "2026-06-02") == "2026-06-08")
        let tooLarge = makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 9)
        #expect(RecurringMath.nextDue(tooLarge, today: "2026-06-02") == "2026-06-08")
    }

    @Test("扣款日 29–31 在短月收敛到月末（平年 2 月 28 天、闰年 29 天）")
    func monthEndDayClamping() {
        let day31 = makeRule(frequency: APIConstants.frequencyMonthly, dayOfMonth: 31)
        // 4 月只有 30 天：日历里 31 号收敛到 4-30；nextDue 同口径
        #expect(RecurringMath.recurringDues(for: day31, in: "2026-04", today: "2026-03-01") == ["2026-04-30"])
        #expect(RecurringMath.nextDue(day31, today: "2026-04-01") == "2026-04-30")
        // 平年 2 月收敛到 28，闰年（2024）收敛到 29
        let day29 = makeRule(frequency: APIConstants.frequencyMonthly, dayOfMonth: 29)
        #expect(RecurringMath.recurringDues(for: day29, in: "2026-02", today: "2026-01-01") == ["2026-02-28"])
        #expect(RecurringMath.recurringDues(for: day29, in: "2024-02", today: "2024-01-01") == ["2024-02-29"])
        // 年频的 2 月 29 日在平年收敛到 2-28
        let yearlyLeapDay = makeRule(frequency: APIConstants.frequencyYearly, dayOfMonth: 29, monthOfYear: 2)
        #expect(RecurringMath.recurringDues(for: yearlyLeapDay, in: "2026-02", today: "2026-01-01") == ["2026-02-28"])
        #expect(RecurringMath.recurringDues(for: yearlyLeapDay, in: "2024-02", today: "2024-01-01") == ["2024-02-29"])
    }

    @Test("includeToday：今天这期按需计入（严格晚于今天 vs 含今天）")
    func recurringDuesIncludeToday() {
        let rule = makeRule(frequency: APIConstants.frequencyMonthly, dayOfMonth: 15)
        // 默认严格晚于今天：恰好在扣款日当天的这期不算
        #expect(RecurringMath.recurringDues(for: rule, in: "2026-05", today: "2026-05-15").isEmpty)
        // includeToday = true：今天这期收进来（财务日历与「即将扣款」同口径）
        #expect(RecurringMath.recurringDues(for: rule, in: "2026-05", today: "2026-05-15", includeToday: true) == ["2026-05-15"])
        // 已经过去的日子两种口径都不算
        #expect(RecurringMath.recurringDues(for: rule, in: "2026-05", today: "2026-05-16", includeToday: true).isEmpty)
    }

    @Test("空串起始 / 截止按「没有配置」处理：日历照常列出，状态是生效中")
    func emptyStartAndEndDatesAreUnbounded() {
        let rule = makeRule(frequency: APIConstants.frequencyMonthly, dayOfMonth: 15,
                            startDate: "", endDate: "")
        #expect(RecurringMath.recurringDues(for: rule, in: "2026-05", today: "2026-05-01") == ["2026-05-15"])
        #expect(RecurringMath.status(rule, today: "2026-05-10") == .active)
        #expect(RecurringMath.nextDue(rule, today: "2026-05-16") == "2026-06-15")
    }

    @Test("frequencyLabel 的越界与畸形参数收敛到合法展示")
    func frequencyLabelClamping() {
        // 间隔天数 0 / 负数按 1 天兜底，缺省（nil）显示「每 2 天」（与旧契约一致）
        #expect(RecurringMath.frequencyLabel(makeRule(frequency: APIConstants.frequencyInterval, intervalDays: 0)) == "每 1 天")
        #expect(RecurringMath.frequencyLabel(makeRule(frequency: APIConstants.frequencyInterval, intervalDays: -5)) == "每 1 天")
        #expect(RecurringMath.frequencyLabel(makeRule(frequency: APIConstants.frequencyInterval)) == "每 2 天")
        // 周几越界（0 / 8）落到「每周一」，不数组越界
        #expect(RecurringMath.frequencyLabel(makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 0)) == "每周一")
        #expect(RecurringMath.frequencyLabel(makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 9)) == "每周一")
        #expect(RecurringMath.frequencyLabel(makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 3)) == "每周三")
    }

    @Test("remainingDuration：1–2 周按周说，不足 1 个月不出「约 0 个月」")
    func remainingDurationForShortPeriods() {
        let weekly = makeRule(frequency: APIConstants.frequencyWeekly, dayOfWeek: 1)
        // 1 期 × 7 天 / 30.4 = 0.23 个月 → 0 个月 →「约 1 周」
        #expect(RecurringMath.remainingDuration(weekly, remainingPeriods: 1) == "约 1 周")
        #expect(RecurringMath.remainingDuration(weekly, remainingPeriods: 2) == "约 2 周")
        // 4 期 × 7 / 30.4 = 0.92 → 1 个月 →「约 1 个月」
        #expect(RecurringMath.remainingDuration(weekly, remainingPeriods: 4) == "约 1 个月")
        // 月频剩余 1 期就是「约 1 个月」；0 期「不足 1 个月」
        let monthly = makeRule(frequency: APIConstants.frequencyMonthly, dayOfMonth: 1)
        #expect(RecurringMath.remainingDuration(monthly, remainingPeriods: 1) == "约 1 个月")
        #expect(RecurringMath.remainingDuration(monthly, remainingPeriods: 0) == "不足 1 个月")
        // 年频与间隔频各自的折算
        let yearly = makeRule(frequency: APIConstants.frequencyYearly, dayOfMonth: 1, monthOfYear: 1)
        #expect(RecurringMath.remainingDuration(yearly, remainingPeriods: 1) == "约 1 年")
        let interval = makeRule(frequency: APIConstants.frequencyInterval, intervalDays: 5)
        #expect(RecurringMath.remainingDuration(interval, remainingPeriods: 2) == "约 10 天")
    }
}
