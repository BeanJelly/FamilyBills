import Foundation
import Testing
@testable import FamilyBills

private func makeStateTestEntry(
    id: Int,
    type: EntryType = .expense,
    amount: Decimal = 42,
    categoryID: Int = 1,
    occurredOn: String = "2026-06-15",
    note: String? = "午饭"
) -> Entry {
    Entry(
        id: id,
        type: type,
        amount: amount,
        categoryId: categoryID,
        categoryName: type == .income ? "工资" : "餐饮",
        categoryIcon: "utensils",
        categoryColor: "#dc8d65",
        memberId: 1,
        memberNickname: "小爱",
        beneficiary: APIConstants.beneficiaryHome,
        accountId: nil,
        accountName: nil,
        occurredOn: occurredOn,
        occurredTime: "12:30:00",
        note: note,
        createdBy: 1,
        createdByNickname: "小爱",
        updatedBy: 1,
        updatedByNickname: "小爱",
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

private func makeStateTestSession(userID: Int = 1, familyID: Int = 10) -> Session {
    Session(
        user: SessionUser(id: userID, username: "user\(String(userID))", nickname: "成员\(String(userID))", admin: false),
        family: Family(
            id: familyID,
            name: "测试小家",
            ownerId: userID,
            members: [
                Member(id: userID, username: "user\(String(userID))", nickname: "成员\(String(userID))"),
                Member(id: userID + 1, username: "partner", nickname: "伴侣"),
            ],
            fresh: false
        )
    )
}

/// LedgerModel 状态机测试（查询键、草稿校验、筛选复位、批量选择与预算口径）
@Suite("LedgerModel 状态机")
@MainActor
struct LedgerModelStateMachineTests {
    @Test("筛选条件驱动 queryKey / filterCount，翻月清空自定义区间，resetFilters 恢复整月默认")
    func queryKeyFiltersAndReset() {
        let model = LedgerModel()
        model.month = "2026-06"
        #expect(!model.isFiltered)
        #expect(model.filterCount == 0)
        #expect(model.queryKey == "start=2026-06-01&end=2026-06-30")

        model.type = .expense
        model.categoryID = 3
        model.appliedAmountMin = "10"
        model.appliedKeyword = "咖啡"
        model.sort = .amountDesc
        #expect(model.isFiltered)
        #expect(model.filterCount == 4)
        #expect(model.queryKey.contains("type=EXPENSE"))
        #expect(model.queryKey.contains("categoryId=3"))
        #expect(model.queryKey.contains("amountMin=10"))
        #expect(model.queryKey.contains("q=咖啡"))
        #expect(model.queryKey.contains("sort=amount_desc"))

        // 翻月清空自定义区间与全部日期，日期草稿切到目标整月
        model.appliedRange = LedgerRange(start: "2026-06-05", end: "2026-06-10")
        model.searchAllDates = true
        model.month = "2026-05"
        #expect(model.appliedRange == nil)
        #expect(!model.searchAllDates)
        #expect(model.dateStartDraft == "2026-05-01")
        #expect(model.dateEndDraft == "2026-05-31")

        model.resetFilters()
        #expect(!model.isFiltered)
        #expect(model.filterCount == 0)
        #expect(model.appliedKeyword.isEmpty)
        #expect(model.appliedAmountMin.isEmpty)
        #expect(model.appliedAmountMax.isEmpty)
    }

    @Test("日期与金额区间草稿校验：拦截非法格式与倒挂范围，整月一致不计入筛选")
    func draftValidationGuards() {
        let app = AppModel()
        defer { app.session.clear() }
        let model = LedgerModel()
        model.month = "2026-06"

        model.dateStartDraft = "bad-date"
        model.dateEndDraft = "2026-06-10"
        #expect(model.applyDateDraft(app) != nil)

        model.dateStartDraft = "2026-06-20"
        model.dateEndDraft = "2026-06-10"
        #expect(model.applyDateDraft(app) == "开始日期不能晚于结束日期")

        // 与整月完全一致不进入自定义筛选
        model.dateStartDraft = "2026-06-01"
        model.dateEndDraft = "2026-06-30"
        #expect(model.applyDateDraft(app) == nil)
        #expect(model.appliedRange == nil)

        model.dateStartDraft = "2026-06-05"
        model.dateEndDraft = "2026-06-12"
        #expect(model.applyDateDraft(app) == nil)
        #expect(model.appliedRange == LedgerRange(start: "2026-06-05", end: "2026-06-12"))

        model.amountMinDraft = "12.345"
        model.amountMaxDraft = ""
        #expect(model.applyAmountDraft(app) != nil)

        model.amountMinDraft = "100"
        model.amountMaxDraft = "50"
        #expect(model.applyAmountDraft(app) == "金额下限不能大于上限")

        model.amountMinDraft = "20.50"
        model.amountMaxDraft = "100"
        #expect(model.applyAmountDraft(app) == nil)
        #expect(model.appliedAmountMin == "20.50")
        #expect(model.appliedAmountMax == "100")
    }

    @Test("批量管理选择集切换、全选本页与退出清空")
    func batchSelectionLifecycle() {
        let model = LedgerModel()
        let first = makeStateTestEntry(id: 1)
        let second = makeStateTestEntry(id: 2)
        model.items = [first, second]

        model.toggleManage()
        #expect(model.isManageMode)
        model.toggleSelect(first)
        #expect(model.selectedIDs == [1])
        model.selectAllPage()
        #expect(model.selectedIDs == [1, 2])
        model.toggleSelect(first)
        #expect(model.selectedIDs == [2])
        model.toggleManage()
        #expect(!model.isManageMode)
        #expect(model.selectedIDs.isEmpty)
    }
}

/// StatisticsModel 状态机与派生缓存测试（排行 / 归属 / 环比 / 预算进度 / 结构 Top5+其他 / 热力图）
@Suite("StatisticsModel 状态机与派生缓存")
@MainActor
struct StatisticsModelStateMachineTests {
    @Test("查询键、翻页边界与 setYear 未来月份收敛")
    func queryKeysAndShiftBounds() {
        let model = StatisticsModel()
        model.mode = .month
        model.period = "2025-06"
        model.scope = .member(7)
        #expect(model.queryKey == "year=2025&month=6&memberId=7")
        #expect(model.trendScopeKey == "2025:7")
        #expect(model.activeRange.start == "2025-06-01")
        #expect(model.activeRange.end == "2025-06-30")

        model.shift(1)
        #expect(model.period == "2025-07")
        model.shift(-1)
        #expect(model.period == "2025-06")

        // 当前月不可继续向未来翻页
        model.period = LedgerDate.currentMonth()
        #expect(!model.canShift(1))

        // 年模式切换至当前年，月份若超过当前月应收敛到当前月
        model.mode = .year
        model.period = "2024-12"
        model.setYear(LedgerDate.currentYear())
        #expect(model.period <= LedgerDate.currentMonth())
    }

    @Test("rebuildDerived / rebuildStructureSeries / rebuildHeatGrid 派生计算准确")
    func derivedCachesAndDeltas() {
        let model = StatisticsModel()
        model.mode = .month
        model.period = "2026-06"
        model.scope = .family

        let totals = Totals(
            income: 10_000,
            expense: 1_000,
            balance: 9_000,
            count: 10,
            ordinaryIncome: 9_900,
            refundIncome: 100,
            discountTotal: 20
        )
        let consumption = ConsumptionView(
            summary: ConsumptionSummary(
                grossExpense: 1_000,
                refundReduction: 100,
                reimbursementReduction: 0,
                netExpense: 900,
                ordinaryIncome: 9_900,
                surplus: 9_000
            ),
            categories: [
                ConsumptionCategory(categoryId: 1, name: "餐饮", icon: "utensils", color: "#dc8d65", gross: 400, net: 300),
                ConsumptionCategory(categoryId: 2, name: "日用", icon: "bag", color: "#5f89b7", gross: 600, net: 600),
            ],
            members: [],
            beneficiaries: [],
            months: []
        )
        let stats = Statistics(
            year: 2026,
            month: 6,
            totals: totals,
            categories: [
                CategoryTotal(categoryId: 1, name: "餐饮", icon: "utensils", color: "#dc8d65", amount: 400),
                CategoryTotal(categoryId: 2, name: "日用", icon: "bag", color: "#5f89b7", amount: 600),
            ],
            members: [MemberTotal(memberId: 1, nickname: "小爱", income: 10_000, expense: 1_000)],
            months: [
                MonthTotal(month: 5, income: 8_000, expense: 800),
                MonthTotal(month: 6, income: 10_000, expense: 1_000),
            ],
            beneficiaries: [
                BeneficiaryTotal(key: "HOME", expense: 300),
                BeneficiaryTotal(key: "CHILD", expense: 700),
            ],
            consumption: consumption,
            startDate: nil,
            endDate: nil
        )
        model.data = stats
        model.loadedKey = model.queryKey
        model.rebuildDerived(
            members: [Member(id: 1, username: "alice", nickname: "小爱")],
            budgets: [CategoryBudget(categoryId: 2, amount: 500)]
        )

        // 排行按消费口径净支出降序：日用(600) > 餐饮(300)
        #expect(model.rankedCategories.map(\.categoryId) == [2, 1])
        #expect(model.categoryDenominator == 900)
        #expect(model.categoryBudgetPct(categoryID: 2) == 120)
        #expect(model.categoryBudgetPct(categoryID: 1) == nil)
        // 月环比：(1000 - 800) / 800 = +25%
        #expect(model.monthDelta == StatDelta(flat: false, pct: 25, up: true))
        // 占比条保持接口顺序，图例按金额降序
        #expect(model.beneficiarySegmentList.map(\.key) == ["HOME", "CHILD"])
        #expect(model.beneficiaryLegendList.map(\.key) == ["CHILD", "HOME"])

        // 切成员维度后预算 chip 清空（仅 月 + 家庭 有预算进度）
        model.scope = .member(1)
        model.rebuildBudgetPct([CategoryBudget(categoryId: 2, amount: 500)])
        #expect(model.categoryBudgetPct(categoryID: 2) == nil)

        // 结构序列：6 个分类聚合为 TOP5 + 「其他」
        model.trends = (1...6).map { idx in
            var monthly = Array(repeating: Decimal(0), count: 12)
            monthly[4] = Decimal(idx * 10)
            monthly[5] = Decimal(idx * 12)
            return CategoryTrend(
                categoryId: idx,
                name: "分类\(String(idx))",
                icon: "tag",
                color: "#dc8d65",
                total: Decimal(idx * 100),
                monthly: monthly
            )
        }
        model.rebuildStructureSeries()
        #expect(model.structureSeries.count == 6)
        #expect(model.structureSeries.last?.name == "其他")
        #expect(model.trendDelta(categoryID: 6) == TrendDelta(delta: 12, up: true))

        // 热力图周历网格：全年 52-54 周，每周 7 天
        model.heat = HeatmapResponse(
            days: [HeatmapDay(date: "2026-06-15", expense: 200)],
            totalExpense: 200
        )
        model.rebuildHeatGrid()
        #expect(model.heatGrid.count >= 52 && model.heatGrid.count <= 54)
        #expect(model.heatGrid.allSatisfy { $0.count == 7 })
    }
}

/// EntryEditorModel 与 SheetCoordinator 核心状态机测试
@Suite("EntryEditorModel 与 SheetCoordinator 状态机", .serialized)
@MainActor
struct EntryEditorAndSheetTests {
    private func makeConfiguredApp() -> AppModel {
        let app = AppModel()
        app.session.clear()
        app.session.setSession(makeStateTestSession(userID: 1, familyID: 10))
        app.session.setCategories([
            Category(id: 1, type: .expense, name: "餐饮", icon: "utensils", color: "#dc8d65", sortOrder: 1, familyId: 10),
            Category(id: 2, type: .expense, name: "交通", icon: "car", color: "#5f89b7", sortOrder: 2, familyId: 10),
            Category(id: 101, type: .income, name: "工资", icon: "wallet", color: "#4f9a74", sortOrder: 1, familyId: 10),
        ])
        return app
    }

    @Test("表单初始化、脏检查、类型切换约束、算式折算与本地校验")
    func editorValidationAndTypeSwitch() async {
        let app = makeConfiguredApp()
        defer { app.session.clear() }

        let editor = EntryEditorModel(mode: .newEntry, app: app)
        #expect(editor.title == "记下这一笔")
        #expect(!editor.isDirty)
        #expect(!editor.isEditing)

        editor.amount = "35"
        #expect(editor.isDirty)
        editor.amount = ""
        #expect(!editor.isDirty)

        // 切收入自动将归属重置为家庭公共并切到收入分类
        editor.beneficiary = "CHILD"
        editor.changeType(.income)
        #expect(editor.type == .income)
        #expect(editor.beneficiary == APIConstants.beneficiaryHome)
        #expect(editor.categoryID == 101)

        // 本地校验拦截：非法金额、非法日期（先折算算式 10+5 → 15.00 再拦截未来日期）
        #expect(ArithmeticEvaluator.evaluate("10+5") == "15.00")
        #expect(ArithmeticEvaluator.evaluate(" 10 + 5.5 ") == "15.50")
        #expect(ArithmeticEvaluator.evaluate("12.5-3-0.5") == "9.00")
        #expect(ArithmeticEvaluator.evaluate("12") == nil)
        #expect(ArithmeticEvaluator.evaluate("1+2-") == nil)
        #expect(ArithmeticEvaluator.evaluate("5-8") == nil)
        #expect(ArithmeticEvaluator.evaluate("99999999+1") == nil)
        editor.changeType(.expense)
        editor.amount = "0"
        await editor.save(app)
        #expect(editor.formError.contains("大于 0"))

        editor.amount = "10+5"
        editor.occurredOn = "2099-01-01"
        await editor.save(app)
        #expect(editor.amount == "15.00")
        #expect(editor.formError.contains("1900"))

        // 转账手续费校验与同账户拦截
        let transferEditor = EntryEditorModel(mode: .newTransfer(TransferSeed(inAccountID: 2, note: "还卡")), app: app)
        #expect(transferEditor.isTransfer)
        #expect(transferEditor.inAccountID == 2)
        transferEditor.feeAmount = "1.234"
        #expect(transferEditor.validateFee() != nil)
        transferEditor.feeAmount = "2.50"
        #expect(transferEditor.validateFee() == nil)
        transferEditor.accounts = [
            AccountOption(id: 1, name: "招行", icon: "card", type: .asset, archived: false),
            AccountOption(id: 2, name: "微信", icon: "wallet", type: .asset, archived: false),
        ]
        transferEditor.amount = "100"
        transferEditor.outAccountID = 2
        transferEditor.inAccountID = 2
        await transferEditor.save(app)
        #expect(transferEditor.formError == "转出和转入账户不能相同")
    }

    @Test("401 登录过期暂存草稿与同账号重登恢复、识别结果与模板回填")
    func parkedDraftTemplateAndRecognitionFill() {
        let app = makeConfiguredApp()
        defer { app.session.clear() }

        let editor = EntryEditorModel(mode: .newEntry, app: app)
        editor.applyTemplate(RecentTemplate(
            type: .expense, amount: "28.5", categoryID: 2, note: "地铁", at: Date(), pinned: false
        ))
        #expect(editor.amount == "28.5")
        #expect(editor.categoryID == 2)
        #expect(editor.note == "地铁")

        editor.applyQuickTag("通勤")
        #expect(editor.note == "地铁 通勤")

        editor.applyRecognized(RecognizedItem(
            type: .income,
            amount: "8800",
            categoryId: 101,
            categoryName: "工资",
            note: "月薪",
            paymentMethod: nil,
            accountId: 3,
            accountName: "招行",
            occurredOn: "2026-06-10",
            occurredTime: "09:15:30",
            discountAmount: nil
        ))
        #expect(editor.type == .income)
        #expect(editor.amount == "8800")
        #expect(editor.occurredTime == "09:15")
        #expect(editor.beneficiary == APIConstants.beneficiaryHome)

        // 模拟 401 登出：保存未提交新建草稿
        app.editor.parksDraftOnSignOut = true
        app.session.clear()
        editor.parkIfNeeded(app)
        #expect(app.editor.parkedDraft?.amount == "8800")
        #expect(app.editor.parkedDraft?.ownerUserID == 1)

        // 同账号重新登录后新建编辑器自动恢复草稿并保持 isDirty
        app.session.setSession(makeStateTestSession(userID: 1, familyID: 10))
        let restored = EntryEditorModel(mode: .newEntry, app: app)
        #expect(restored.restoredFromParked)
        #expect(restored.amount == "8800")
        #expect(restored.isDirty)
        #expect(app.editor.parkedDraft == nil)
    }

    @Test("SheetCoordinator 单活排队、去重、replace 插队与 dismissAll")
    func sheetCoordinatorQueueSemantics() {
        let coordinator = SheetCoordinator()
        #expect(coordinator.current == nil)

        coordinator.present(.chat)
        #expect(coordinator.current == .chat)
        // 重复打开当前或队列内 Sheet 被忽略
        coordinator.present(.chat)
        coordinator.present(.editor(.newEntry))
        coordinator.present(.editor(.newEntry))
        #expect(coordinator.current == .chat)

        // replace 插到队首并关闭当前
        coordinator.replace(with: .statement(id: 9))
        #expect(coordinator.current == nil)
        coordinator.handleDismissed()
        #expect(coordinator.current == .statement(id: 9))

        coordinator.dismiss()
        coordinator.handleDismissed()
        #expect(coordinator.current == .editor(.newEntry))

        coordinator.present(.chat)
        coordinator.dismissAll()
        coordinator.handleDismissed()
        #expect(coordinator.current == nil)
    }
}
