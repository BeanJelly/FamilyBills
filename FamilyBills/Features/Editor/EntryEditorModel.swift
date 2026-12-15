import Foundation

/// 记账表单形态：收支（共用同一面板）或内部转账
enum EditorFormType: Hashable, Sendable {
    case expense
    case income
    case transfer
}

/// 记完标记（仅新建支出）：保存成功后打开待收回标记弹层
enum MarkAfterSave: String, Hashable, Sendable {
    case reimbursement = "REIMBURSEMENT"
    case advance = "ADVANCE"
}

/// DUPLICATE_SUSPECTED 弹层的数据（最多 2 条相似账目的提示文案）
struct DuplicatePrompt: Identifiable, Hashable {
    let id = UUID()
    var text: String
}

/// 脏检查快照：Equatable 逐字段比较（旧版把 14 个字段拼成「|」分隔串，isDirty 每次求值都拼接分配一遍）
private struct EditorSnapshot: Equatable {
    var type: EditorFormType
    var amount: String
    var categoryID: Int
    var memberID: Int
    var beneficiary: String
    var accountID: Int?
    var outAccountID: Int
    var inAccountID: Int
    var occurredOn: String
    var occurredTime: String
    var note: String
    var discountAmount: String
    var feeAmount: String
    var markAfterSave: MarkAfterSave?
}

// 任务 B2 · 记账编辑器的全部表单状态与保存逻辑（逐段移植 EntryEditor.vue 的 script）。
// 「随手记是第一场景」：打开即聚焦金额，金额 → 分类 → 付款人 → 保存；
// 新建保存成功后不关闭弹层（连续记账），编辑 / 转账保存成功后关闭。
@MainActor
@Observable
final class EntryEditorModel {
    /// 依赖容器：init(mode:app:) 传入后持有，供计算属性与方法读取会话 / 仓库 / 弹层
    let app: AppModel
    let mode: EditorMode

    // MARK: - 表单状态

    var type: EditorFormType = .expense {
        didSet { refreshTemplates() }
    }
    var amount = ""
    var categoryID = 1
    var memberID = 0
    /// 归属（支出）；"HOME" / "CHILD" / "M:<id>"
    var beneficiary = APIConstants.beneficiaryHome
    /// 收支的资金账户（nil = 不指定）
    var accountID: Int?
    /// 转账转出 / 转入账户（0 = 未选）
    var outAccountID = 0
    var inAccountID = 0
    /// 转账手续费（选填）
    var feeAmount = ""
    /// yyyy-MM-dd
    var occurredOn = LedgerDate.today()
    /// HH:mm（提交前归一为 HH:mm:ss）
    var occurredTime = LedgerDate.nowTime()
    var note = ""
    /// 优惠券（仅支出，选填）
    var discountAmount = ""
    /// 编辑时带（乐观锁）；新建为 nil
    @ObservationIgnored var version: Int?
    /// 疑似重复确认后置 true 重提
    @ObservationIgnored var force: Bool?
    /// 幂等键：新建 / 复制 / 新建转账时生成，保存成功或入队后重新生成；编辑为 nil
    @ObservationIgnored var requestId: String?

    // MARK: - 运行状态

    var accounts: [AccountOption] = []
    var detailsOpen = false
    var categoryLoading = false
    var isSaving = false
    var formError = ""
    var isConflict = false
    /// 连续记账：新建保存成功一次后为 true（取消按钮变「完成」）
    var savedOnce = false
    /// 「已保存 ¥x」闪现文案（1.8 秒后清空）
    var savedFlash: String?
    /// 闪现文案的代次：连续保存时旧定时器不再清掉新一轮文案
    @ObservationIgnored var flashToken = 0
    var markAfterSave: MarkAfterSave?
    var recognizedItems: [RecognizedItem]?
    var isRecognizing = false
    /// 最近组合的版本号：增删 / 置顶 / 新保存后 +1，驱动胶囊重算
    var templateRevision = 0 {
        didSet { refreshTemplates() }
    }

    // 触觉与焦点
    var successTick = 0
    var errorTick = 0
    var selectionTick = 0
    /// 重新聚焦金额输入框（模板回填、连续记账复位后 +1）
    var focusTick = 0

    // 本地弹层（由视图呈现）
    var showTemplateManager = false
    var showDiscardDialog = false
    var duplicatePrompt: DuplicatePrompt?
    /// 保存成功后链式打开的「待报销 / 代垫」标记弹层上下文
    var markContext: ReceivableEditorContext?

    /// 最近一次识别成功的压缩图，保存成功后自动上传为票据附件
    @ObservationIgnored private(set) var recognizedImage: Data?
    /// 在途截图识别任务：关闭弹层或切到转账时立即取消，防幽灵回填
    @ObservationIgnored private var recognitionTask: Task<Void, Never>?
    /// 打开时的表单快照：isDirty = 当前快照 != 它
    @ObservationIgnored private var originalSnapshot = EditorSnapshot(
        type: .expense, amount: "", categoryID: 1, memberID: 0, beneficiary: "",
        accountID: nil, outAccountID: 0, inAccountID: 0, occurredOn: "", occurredTime: "",
        note: "", discountAmount: "", feeAmount: "", markAfterSave: nil)

    // 编辑目标（reloadLatest 会以最新数据替换）。
    // 这三个都带默认值：init 里要先调用实例方法回填表单，而 Swift 要求全部存储属性初始化完才能使用 self。
    private(set) var editingEntry: Entry? = nil
    private(set) var editingTransfer: Transfer? = nil
    private let copySeed: EntrySeed?
    private let transferSeed: TransferSeed?
    /// newTransfer 模式（与 editingTransfer 互斥）
    private let isNewTransfer: Bool
    /// 打开编辑器时的登录用户：被登出时据此决定草稿归谁（app.editor.ownerUserID 会被登出流程清空，不能用它）
    private let ownerUserID: Int?
    /// 这份表单是从登录过期前留下的草稿恢复出来的
    private(set) var restoredFromParked = false

    // MARK: - 初始化

    init(mode: EditorMode, app: AppModel) {
        self.app = app
        self.mode = mode
        // 先给两个常量定值（此时还不能调用实例方法）
        var copy: EntrySeed?
        var seed: TransferSeed?
        var newTransfer = false
        switch mode {
        case .copyEntry(let source):
            copy = source
        case .newTransfer(let value):
            seed = value
            newTransfer = true
        default:
            break
        }
        copySeed = copy
        transferSeed = seed
        isNewTransfer = newTransfer
        ownerUserID = app.session.user?.id
        app.editor.ownerUserID = ownerUserID
        var details = false
        switch mode {
        case .newEntry:
            fillNewEntry(app)
        case .editEntry(let entry):
            editingEntry = entry
            fill(from: entry)
            details = true
        case .copyEntry(let source):
            fillCopy(source, app)
            details = true
        case .newTransfer:
            fillNewTransfer(seed, app)
            details = true
        case .editTransfer(let transfer):
            editingTransfer = transfer
            fillTransfer(transfer)
            details = true
        }
        let blankSnapshot = snapshot()
        // 新建：这位用户上次被登出时留了没保存的草稿 → 恢复出来（换账号的草稿不恢复）
        if case .newEntry = mode, let parked = app.editor.parkedDraft, parked.ownerUserID != nil,
           parked.ownerUserID == ownerUserID {
            restore(parked)
            app.editor.parkedDraft = nil
            restoredFromParked = true
            detailsOpen = true
        }
        // 复制带备注时用户意图是补全信息；新建收起（高频路径 = 金额 → 分类 → 付款人 → 保存）
        detailsOpen = restoredFromParked || details
        // 恢复出来的草稿算「有未保存的修改」：直接下滑关闭时要照常确认
        originalSnapshot = restoredFromParked ? blankSnapshot : snapshot()
        refreshTemplates()
    }

    // MARK: - 派生状态

    var isTransfer: Bool { type == .transfer }

    /// 编辑已有账目 / 转账（复制不算）
    var isEditing: Bool { (editingEntry != nil || editingTransfer != nil) && copySeed == nil }

    var title: String {
        if isTransfer { return editingTransfer != nil ? "编辑转账" : "记一笔转账" }
        if isEditing { return "编辑这一笔" }
        if copySeed != nil { return "再记一笔" }
        return "记下这一笔"
    }

    var isDirty: Bool { snapshot() != originalSnapshot }

    /// 收支类型（转账为 nil）
    var entryType: EntryType? {
        switch type {
        case .expense: return .expense
        case .income: return .income
        case .transfer: return nil
        }
    }

    /// 当前类型的分类
    var categoryList: [Category] {
        guard let entryType else { return [] }
        return app.session.categories(of: entryType)
    }

    /// 未归档账户 + 当前编辑中的账户（编辑转账 / 编辑挂了已归档账户的账目时仍要能显示它）
    var selectableAccounts: [AccountOption] {
        accounts.filter { option in
            if !option.archived { return true }
            if option.id == editingEntry?.accountId { return true }
            if option.id == editingTransfer?.outAccountId { return true }
            if option.id == editingTransfer?.inAccountId { return true }
            return false
        }
    }

    /// 未归档账户数（新建转账需要 ≥ 2）
    var activeAccountCount: Int { accounts.filter { !$0.archived }.count }

    /// 选中分类的高频备注胶囊（仅支出）
    var quickTags: [String] {
        guard type == .expense else { return [] }
        guard let category = app.session.category(id: categoryID) else { return [] }
        return QuickTags.tags(forCategory: category.name)
    }

    /// 「最近」组合胶囊：仅新建，按当前类型过滤并剔除分类已删的组合
    /// （缓存为存储属性：旧实现每次求值都读 UserDefaults + JSON 解码，打字时每个字符两遍）
    private(set) var templates: [RecentTemplate] = []
    /// 管理面板里的全部组合（当前类型，剔除分类已删的）
    private(set) var managedTemplates: [RecentTemplate] = []

    /// 重建组合胶囊缓存：init（type 回填触发）、类型切换、最近组合增删 / 新保存、分类重载
    func refreshTemplates() {
        if isEditing || isTransfer {
            templates = []
            managedTemplates = []
            return
        }
        guard let entryType else {
            templates = []
            managedTemplates = []
            return
        }
        let validIDs = Set(app.session.categories.filter { $0.type == entryType }.map(\.id))
        templates = app.quickEntry.recentTemplates().filter { item in
            item.type == entryType && validIDs.contains(item.categoryID)
        }
        managedTemplates = app.quickEntry.allTemplates().filter { item in
            item.type == entryType && validIDs.contains(item.categoryID)
        }
    }

    /// 收起详情时显示的非默认项摘要胶囊
    var detailSummaryChips: [String] {
        var chips: [String] = []
        if !occurredOn.isEmpty && occurredOn != LedgerDate.today() {
            let parts = occurredOn.split(separator: "-")
            if parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) {
                chips.append("\(month)月\(day)日")
            }
        }
        if let accountID {
            chips.append(accounts.first { $0.id == accountID }?.name ?? "指定账户")
        }
        if type == .expense && !beneficiary.isEmpty && beneficiary != APIConstants.beneficiaryHome {
            let option = Beneficiary.options(app.session.members).first { $0.key == beneficiary }
            chips.append(option?.label ?? "归属")
        }
        if !markChipLabel.isEmpty {
            chips.append("保存后标记" + markChipLabel)
        }
        return chips
    }

    /// 「待报销 / 代垫」标签（无标记为空串）
    var markChipLabel: String {
        switch markAfterSave {
        case .reimbursement: return "待报销"
        case .advance: return "代垫"
        case nil: return ""
        }
    }

    /// 详情区是否展开（转账 / 编辑态强制展开）
    var detailsVisible: Bool { detailsOpen || isTransfer || isEditing }

    var saveButtonTitle: String {
        if isSaving { return "正在保存…" }
        if isTransfer { return "保存转账" }
        if !markChipLabel.isEmpty { return "保存并标记" + markChipLabel }
        return "保存这一笔"
    }

    /// 底部说明文案
    var fieldHint: String {
        if isTransfer { return "内部转账只改变账户余额，不计入本月收入与支出。" }
        if let entry = editingEntry {
            return "最初由 " + entry.createdByNickname + " 录入，修改支出人不会改变录入人。"
        }
        if let nickname = app.session.user?.nickname {
            return "由 " + nickname + " 录入。支出默认选自己，也可以代对方记账。"
        }
        return ""
    }

    // MARK: - 类型切换

    /// 编辑转账时禁止切回收支；编辑账目时禁止切到转账；切到收入时归属重置家庭公共
    func changeType(_ newType: EditorFormType) {
        if type == newType || isSaving { return }
        if editingTransfer != nil && newType != .transfer { return }
        if editingEntry != nil && newType == .transfer { return }
        type = newType
        if !isEditing && requestId == nil {
            requestId = EntryEditorModel.newRequestID()
        }
        if newType == .income {
            beneficiary = APIConstants.beneficiaryHome
        }
        if newType != .transfer, let entryType = entryType {
            categoryID = preferredCategory(entryType)
                ?? app.session.categories(of: entryType).first?.id
                ?? (newType == .expense ? 1 : 101)
        }
        if newType == .transfer {
            cancelRecognition()
            outAccountID = 0
            inAccountID = 0
        }
    }

    // MARK: - 加载

    /// 刷新分类（打开时优先复用会话缓存，分类区「重新加载」传 force: true）
    @MainActor func loadCategories(_ app: AppModel, force: Bool = false) async {
        categoryLoading = true
        defer { categoryLoading = false }
        await app.session.loadCategories(force: force)
        // 分类列表变化会影响组合胶囊的「分类已删」过滤
        refreshTemplates()
        formError = ""
    }

    @MainActor func loadAccounts(_ app: AppModel) async {
        do {
            let loaded = try await app.services.accounts.options()
            accounts = loaded
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            formError = APIError.message(error)
        }
    }

    // MARK: - 保存

    /// 保存入口：先折算算式，再逐项校验，最后按形态分流（照 EntryEditor.vue 的 save）
    @MainActor func save(_ app: AppModel) async {
        guard !isSaving else { return }
        formError = ""
        isConflict = false
        // 支持简单加减算式（如 10+5），先折算成最终金额再校验
        if let evaluated = ArithmeticEvaluator.evaluate(amount) {
            amount = evaluated
        }
        guard Money.isValidAmount(amount) else {
            errorTick += 1
            focusTick += 1
            formError = "请输入大于 0 的金额，最多保留两位小数"
            return
        }
        let discount = discountAmount.trimmingCharacters(in: .whitespaces)
        if type == .expense && !discount.isEmpty && !Money.isValidAmount(discount) {
            errorTick += 1
            formError = "优惠券金额须为大于0的数字，最多两位小数"
            return
        }
        if occurredOn.isEmpty || occurredOn > LedgerDate.today() || occurredOn < "1900-01-01" {
            errorTick += 1
            formError = "请选择 1900 年至今天之间的日期"
            return
        }
        let normalizedTime = LedgerDate.normalizeTime(occurredTime.isEmpty ? LedgerDate.nowTime() : occurredTime)
        if isTransfer {
            await saveTransfer(app, normalizedTime: normalizedTime)
            return
        }
        guard !categoryList.isEmpty else { return }
        await submit(app, normalizedTime: normalizedTime)
    }

    /// 手续费校验：非法格式返回错误文案（由保存流阻断提交，不再静默清零按 0 入账）
    func validateFee() -> String? {
        let raw = feeAmount.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        if !Money.isValidAmount(raw) {
            return "手续费须为大于 0 的数，最多两位小数"
        }
        return nil
    }

    /// 转账保存：校验手续费与账户 → createTransfer / updateTransfer；新建遇网络错误入离线队列
    @MainActor private func saveTransfer(_ app: AppModel, normalizedTime: String) async {
        if let feeError = validateFee() {
            errorTick += 1
            formError = feeError
            return
        }
        let fee = feeAmount.trimmingCharacters(in: .whitespaces)
        let editing = editingTransfer
        if editing == nil && activeAccountCount < 2 {
            errorTick += 1
            formError = "需要先在「设置 → 资金账户」添加至少两个账户"
            return
        }
        if outAccountID == 0 || inAccountID == 0 {
            errorTick += 1
            formError = "请选择转出和转入账户"
            return
        }
        if outAccountID == inAccountID {
            errorTick += 1
            formError = "转出和转入账户不能相同"
            return
        }
        let input = TransferInput(
            outAccountId: outAccountID,
            inAccountId: inAccountID,
            amount: amount,
            feeAmount: fee.isEmpty ? nil : fee,
            memberId: memberID,
            occurredOn: occurredOn,
            occurredTime: normalizedTime,
            note: note,
            version: editing?.version,
            requestId: editing == nil ? requestId : nil
        )
        // 离线入队要提交完全相同的原始请求体；编码是确定性的，这里提前备好
        let bodyData = try? app.api.encode(input)
        isSaving = true
        defer { isSaving = false }
        do {
            if let editing {
                _ = try await app.services.accounts.updateTransfer(id: editing.id, input: input)
            } else {
                _ = try await app.services.accounts.createTransfer(input)
                app.usage.track(.transferCreate)
            }
            app.editor.isDirty = false
            app.editor.isBusy = false
            app.sheets.dismiss()
            app.dataChanged(domains: .accounts)
            app.toast.success(editing != nil ? "转账已更新" : "转账已记录")
            successTick += 1
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            // 离线写队列：新增转账遇网络失败 → 暂存重放（requestId 幂等；编辑不进队列）
            if editing == nil, (error as? APIError)?.isNetworkError == true, let bodyData {
                do {
                    try app.offlineQueue.enqueue(QueuedWrite(
                        kind: .transfer,
                        queuedAt: Date(),
                        enqueuerId: app.session.user?.id ?? 0,
                        path: "/transfers",
                        body: bodyData,
                        requestId: requestId ?? "",
                        entryType: nil,
                        amount: amount,
                        note: note
                    ))
                    app.usage.track(.offlineEnqueue)
                    app.editor.isDirty = false
                    app.editor.isBusy = false
                    app.sheets.dismiss()
                    app.toast.success("已暂存，联网后自动同步")
                    return
                } catch {
                    errorTick += 1
                    formError = APIError.message(error)
                    return
                }
            }
            errorTick += 1
            formError = APIError.message(error)
            isConflict = (error as? APIError)?.code == "EDIT_CONFLICT"
        }
    }

    /// 收支保存：先编码得到原始请求体，再用同一份 bodyData 发请求（离线入队需要一致）
    @MainActor private func submit(_ app: AppModel, normalizedTime: String) async {
        let editing = editingEntry
        let input = entryInput(normalizedTime: normalizedTime)
        let bodyData: Data
        do {
            bodyData = try app.api.encode(input)
        } catch {
            errorTick += 1
            formError = APIError.message(error)
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let saved: Entry
            if let editing {
                saved = try await app.api.request(.put, "entries/\(editing.id)", body: bodyData)
            } else {
                saved = try await app.api.request(.post, "entries", body: bodyData)
            }
            if let editing {
                // 编辑模式票据一条龙：识别图自动附到被编辑的账目（不能无声丢图）
                uploadRecognizedImageIfNeeded(app, entryID: editing.id)
                app.editor.isDirty = false
                app.editor.isBusy = false
                app.sheets.dismiss()
                app.dataChanged(domains: .entriesAndAccounts)
                app.toast.success("账目已更新")
                successTick += 1
                return
            }
            await finishCreate(app, saved: saved)
        } catch {
            await handleSaveFailure(app, error: error, editing: editing, bodyData: bodyData)
        }
    }

    /// 新建成功（连续记账）：记录频次与最近模板，弹层保留并就绪下一笔
    @MainActor private func finishCreate(_ app: AppModel, saved: Entry) async {
        if let entryType = entryType {
            app.quickEntry.bumpCategory(entryType, categoryID: categoryID)
            app.quickEntry.pushRecent(type: entryType, amount: amount, categoryID: categoryID, note: note)
            templateRevision += 1
        }
        app.usage.track(.entryCreate)
        uploadRecognizedImageIfNeeded(app, entryID: saved.id)
        app.dataChanged(saved, domains: .entriesAndAccounts)
        notifyBudget(app, saved: saved)
        openMarkEditorIfNeeded(saved)
        savedOnce = true
        successTick += 1
        savedFlash = "已保存 ¥" + Money.format(saved.amount)
        flashToken += 1
        let token = flashToken
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard let self, self.flashToken == token else { return }
            self.savedFlash = nil
        }
        resetForNextEntry()
        // 链式标记弹层即将弹出：不再把焦点抢回金额框，键盘和弹层会互相顶
        if markContext == nil {
            focusTick += 1
        }
    }

    @MainActor private func handleSaveFailure(_ app: AppModel, error: any Error, editing: Entry?, bodyData: Data) async {
        if (error as? APIError)?.isCancelled == true { return }
        let apiError = error as? APIError
        if apiError?.code == "DUPLICATE_SUSPECTED" {
            let existing = Array((apiError?.existing ?? []).prefix(2))
            let examples = existing.map { entry -> String in
                if app.settings.privacyOn {
                    // 隐私模式不回显金额
                    return entry.occurredOn + " · " + entry.categoryName + " · " + entry.memberNickname
                }
                return entry.occurredOn + " · " + entry.categoryName + " ¥" + Money.format(entry.amount)
                    + " · " + entry.memberNickname
            }.joined(separator: "\n")
            duplicatePrompt = DuplicatePrompt(
                text: (examples.isEmpty ? APIError.message(error) : examples) + "\n\n确认是两笔独立的消费吗？"
            )
            return
        }
        // 离线写队列：新增账目网络失败 → 暂存重放（编辑 / 疑似重复确认流不在此列）
        if editing == nil, apiError?.isNetworkError == true {
            do {
                try app.offlineQueue.enqueue(QueuedWrite(
                    kind: .entry,
                    queuedAt: Date(),
                    enqueuerId: app.session.user?.id ?? 0,
                    path: "/entries",
                    body: bodyData,
                    requestId: requestId ?? "",
                    entryType: entryType?.rawValue,
                    amount: amount,
                    note: note
                ))
                // 离线入队同样消费票据存档与报销标记——否则它们会挂到联网后的下一笔无关账目上。
                // 含识别票据时合并为单条提示，避免后续成功 Toast 顶掉「需手动补传」提醒
                let hadRecognizedImage = recognizedImage != nil
                if hadRecognizedImage {
                    clearRecognizedImage()
                }
                markAfterSave = nil
                app.usage.track(.offlineEnqueue)
                // 与连续记账同款表单复位：弹层保留就绪下一笔（断网可连续暂存）
                resetForNextEntry()
                savedOnce = true
                successTick += 1
                if markContext == nil {
                    focusTick += 1
                }
                app.editor.isDirty = false
                if hadRecognizedImage {
                    app.toast.show("已暂存；票据图无法随离线队列同步，请联网后手动补传", style: .warning, duration: 4)
                } else {
                    app.toast.success("已暂存，联网后自动同步")
                }
                return
            } catch {
                errorTick += 1
                formError = APIError.message(error)
                return
            }
        }
        errorTick += 1
        formError = APIError.message(error)
        isConflict = apiError?.code == "EDIT_CONFLICT"
    }

    /// 「这笔好像记过了」→「仍要记录」：force = true 重新提交
    @MainActor func confirmDuplicate(_ app: AppModel) async {
        duplicatePrompt = nil
        force = true
        await save(app)
    }

    // MARK: - 关闭与冲突恢复

    /// 脏则弹「离开记账？」确认，否则直接关闭
    func requestClose() {
        guard !isSaving else { return }
        if isDirty {
            showDiscardDialog = true
        } else {
            confirmDiscard()
        }
    }

    /// 「放弃填写」：丢弃修改并关闭
    func confirmDiscard() {
        showDiscardDialog = false
        app.editor.isDirty = false
        app.sheets.dismiss()
    }

    /// EDIT_CONFLICT →「加载最新版本」→ 确认后重新拉取并覆盖表单
    @MainActor func reloadLatest(_ app: AppModel) async {
        guard editingEntry != nil || editingTransfer != nil else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            if let editing = editingTransfer {
                let transfer = try await app.services.accounts.transfer(id: editing.id)
                editingTransfer = transfer
                fillTransfer(transfer)
            } else if let editing = editingEntry {
                let entry = try await app.services.entries.entry(id: editing.id)
                editingEntry = entry
                fill(from: entry)
            }
            formError = ""
            isConflict = false
            originalSnapshot = snapshot()
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            formError = APIError.message(error)
        }
    }

    // MARK: - 登录过期时的草稿

    /// 被登出时表单还没保存：把它存进 app.editor.parkedDraft（只针对新建；编辑已有账目不留）。
    /// 同一账号重新登录后会自动打开编辑器并恢复；换账号或主动退出登录则丢弃。
    func parkIfNeeded(_ app: AppModel) {
        guard app.editor.parksDraftOnSignOut, app.session.current == nil, isDirty, !isEditing else { return }
        app.editor.parkedDraft = ParkedDraft(
            ownerUserID: ownerUserID, isTransfer: isTransfer, entryType: entryType ?? .expense,
            amount: amount, categoryID: categoryID, memberID: memberID, beneficiary: beneficiary,
            accountID: accountID, outAccountID: outAccountID, inAccountID: inAccountID, feeAmount: feeAmount,
            occurredOn: occurredOn, occurredTime: occurredTime, note: note, discountAmount: discountAmount,
            markKind: markAfterSave?.rawValue)
        app.editor.isDirty = false
        app.editor.isBusy = false
    }

    /// 把登录过期前留下的草稿填回表单
    private func restore(_ draft: ParkedDraft) {
        type = draft.isTransfer ? .transfer : (draft.entryType == .income ? .income : .expense)
        amount = draft.amount
        categoryID = draft.categoryID
        memberID = draft.memberID
        beneficiary = draft.beneficiary
        accountID = draft.accountID
        outAccountID = draft.outAccountID
        inAccountID = draft.inAccountID
        feeAmount = draft.feeAmount
        occurredOn = draft.occurredOn
        occurredTime = draft.occurredTime
        note = draft.note
        discountAmount = draft.discountAmount
        markAfterSave = draft.markKind.flatMap(MarkAfterSave.init(rawValue:))
    }

    // MARK: - 模板

    /// 点模板胶囊 / 管理条目：回填金额、分类、备注并重新聚焦金额
    func applyTemplate(_ template: RecentTemplate) {
        amount = template.amount
        categoryID = template.categoryID
        note = template.note
        showTemplateManager = false
        focusTick += 1
    }

    func togglePinTemplate(key: String) {
        app.quickEntry.togglePinTemplate(key: key)
        templateRevision += 1
    }

    func removeTemplate(key: String) {
        app.quickEntry.removeTemplate(key: key)
        templateRevision += 1
    }

    /// 高频备注胶囊：追加到备注；重复点同一标签提示
    func applyQuickTag(_ tag: String) {
        if note.isEmpty {
            note = tag
        } else if !note.contains(tag) {
            note = note + " " + tag
        } else {
            app.toast.show("备注里已经有「" + tag + "」了")
        }
    }

    // MARK: - 截图识别

    /// 启动可取消的截图识别任务（关闭弹层或切到转账时自动取消）
    @MainActor func startRecognition(image: Data, app: AppModel) {
        guard !isRecognizing, !isSaving else { return }
        recognitionTask?.cancel()
        recognitionTask = Task { [weak self] in
            guard let self else { return }
            await self.recognize(image: image, app: app)
        }
    }

    func cancelRecognition() {
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    /// 压缩 → base64 → 识别 → 回填（具体步骤在 RecognitionController，这里转发的规格入口）
    @MainActor func recognize(image: Data, app: AppModel) async {
        await RecognitionController.recognize(image: image, app: app, model: self)
    }

    /// 供 RecognitionController 写入压缩后的票据图
    func storeRecognizedImage(_ data: Data) {
        recognizedImage = data
    }

    func clearRecognizedImage() {
        recognizedImage = nil
    }

    /// 识别结果回填：空值保留表单默认；收入把归属重置家庭公共；时刻截到分钟
    func applyRecognized(_ item: RecognizedItem) {
        recognizedItems = nil
        guard editingTransfer == nil, !isTransfer else { return }
        type = item.type == .income ? .income : .expense
        if item.type == .income {
            beneficiary = APIConstants.beneficiaryHome
        }
        if let recognizedAmount = item.amount, !recognizedAmount.isEmpty {
            amount = recognizedAmount
        }
        if let recognizedCategory = item.categoryId, recognizedCategory != 0 {
            categoryID = recognizedCategory
        }
        if let recognizedNote = item.note {
            note = recognizedNote
        }
        if let recognizedAccount = item.accountId, recognizedAccount != 0 {
            accountID = recognizedAccount
        }
        if let recognizedDay = item.occurredOn, !recognizedDay.isEmpty {
            occurredOn = recognizedDay
        }
        if let recognizedTime = item.occurredTime, !recognizedTime.isEmpty {
            occurredTime = String(recognizedTime.prefix(5))
        }
        discountAmount = item.discountAmount ?? ""
        focusTick += 1
    }

    // MARK: - 内部实现

    /// 极速记账：按使用频次取该类型的默认分类（分类可能已被删，需存在性校验）
    private func preferredCategory(_ target: EntryType) -> Int? {
        guard let preferred = app.quickEntry.topCategory(target),
              app.session.categories(of: target).contains(where: { $0.id == preferred }) else { return nil }
        return preferred
    }

    /// 组装 EntryInput：优惠券仅支出且填了才带；编辑带 version 不带 requestId
    private func entryInput(normalizedTime: String) -> EntryInput {
        let discount = discountAmount.trimmingCharacters(in: .whitespaces)
        return EntryInput(
            type: type == .income ? .income : .expense,
            amount: amount,
            categoryId: categoryID,
            memberId: memberID,
            beneficiary: beneficiary,
            accountId: accountID,
            occurredOn: occurredOn,
            occurredTime: normalizedTime,
            note: note,
            discountAmount: type == .expense && !discount.isEmpty ? discount : nil,
            version: editingEntry?.version,
            requestId: editingEntry == nil ? requestId : nil,
            force: force
        )
    }

    /// 保存成功后的票据自动附上：成功后广播 .entries 刷新附件角标；失败保留提示，可立即补传
    @MainActor private func uploadRecognizedImageIfNeeded(_ app: AppModel, entryID: Int) {
        guard let image = recognizedImage else { return }
        clearRecognizedImage()
        Task {
            do {
                _ = try await app.services.entries.uploadAttachment(
                    entryID: entryID, fileData: image, fileName: "票据.jpg", mimeType: "image/jpeg")
                app.dataChanged(domains: .entries)
                app.toast.success("识别图已自动附到这笔账目")
            } catch {
                app.toast.show("票据自动附上失败，可在账单详情手动补传", style: .warning, duration: 4)
            }
        }
    }

    /// 预算 / 异常提示与新家庭会话翻新（服务端随创建响应计算）
    @MainActor private func notifyBudget(_ app: AppModel, saved: Entry) {
        let notice = [saved.anomalyNotice, saved.budgetNotice].compactMap { $0 }.joined(separator: "；")
        if !notice.isEmpty {
            app.toast.show(notice)
        }
        if app.session.family?.fresh == true {
            Task {
                try? await app.session.refresh()
            }
        }
    }

    /// 记完标记：保存成功后链式打开标记弹层（仅普通支出；上一次标记完成或关闭后即清除）
    private func openMarkEditorIfNeeded(_ saved: Entry) {
        guard let mark = markAfterSave else { return }
        markAfterSave = nil
        guard saved.businessKind == .normal else { return }
        markContext = ReceivableEditorContext(
            mode: .mark(kind: mark.rawValue),
            source: ReceivableMarkSource(
                id: saved.id,
                version: saved.version,
                amount: saved.amount,
                categoryName: saved.categoryName,
                occurredOn: saved.occurredOn
            ),
            receivable: nil
        )
    }

    /// 连续记账 / 离线入队后的表单复位：清金额、备注、优惠券；保留类型、分类、付款人；日期时刻回到现在
    private func resetForNextEntry() {
        amount = ""
        note = ""
        discountAmount = ""
        requestId = EntryEditorModel.newRequestID()
        force = nil
        version = nil
        occurredOn = LedgerDate.today()
        occurredTime = LedgerDate.nowTime()
        originalSnapshot = snapshot()
        app.editor.isDirty = false
    }

    @MainActor private func fillNewEntry(_ app: AppModel) {
        type = .expense
        amount = ""
        // 该类型最常用分类；无记录或已删则取该类型首个
        categoryID = preferredCategory(.expense)
            ?? app.session.categories(of: .expense).first?.id
            ?? 1
        memberID = app.session.user?.id ?? 0
        beneficiary = APIConstants.beneficiaryHome
        accountID = nil
        occurredOn = LedgerDate.today()
        occurredTime = LedgerDate.nowTime()
        note = ""
        discountAmount = ""
        version = nil
        requestId = EntryEditorModel.newRequestID()
        force = nil
        outAccountID = 0
        inAccountID = 0
    }

    private func fill(from entry: Entry) {
        type = entry.type == .income ? .income : .expense
        amount = Money.compact(entry.amount)
        categoryID = entry.categoryId
        memberID = entry.memberId
        beneficiary = entry.beneficiaryKey
        accountID = entry.accountId
        occurredOn = entry.occurredOn
        occurredTime = String((entry.occurredTime ?? "").prefix(5))
        note = entry.noteText
        discountAmount = entry.discountAmount.map(Money.compact) ?? ""
        version = entry.version
        requestId = nil
        force = nil
        outAccountID = 0
        inAccountID = 0
    }

    /// 复制：只带类型 / 金额 / 分类 / 备注，其余按新建规则（日期时刻付款人 requestId 按当前时点和当前账号）
    @MainActor private func fillCopy(_ seed: EntrySeed, _ app: AppModel) {
        type = seed.type == .income ? .income : .expense
        amount = seed.amount
        categoryID = seed.categoryID
        memberID = app.session.user?.id ?? 0
        beneficiary = APIConstants.beneficiaryHome
        accountID = nil
        occurredOn = LedgerDate.today()
        occurredTime = LedgerDate.nowTime()
        note = seed.note
        discountAmount = ""
        version = nil
        requestId = EntryEditorModel.newRequestID()
        force = nil
        outAccountID = 0
        inAccountID = 0
    }

    private func fillTransfer(_ transfer: Transfer) {
        type = .transfer
        amount = Money.compact(transfer.amount)
        memberID = transfer.memberId
        outAccountID = transfer.outAccountId
        inAccountID = transfer.inAccountId
        feeAmount = transfer.feeAmount.map(Money.compact) ?? ""
        occurredOn = transfer.occurredOn
        occurredTime = transfer.occurredTime ?? ""
        note = transfer.note ?? ""
        version = transfer.version
        requestId = nil
        force = nil
        categoryID = 1
        beneficiary = APIConstants.beneficiaryHome
        accountID = nil
    }

    /// 转账形态：新建（out/in 为 0 表示未选），可带预填种子（如信用卡还款）
    @MainActor private func fillNewTransfer(_ seed: TransferSeed?, _ app: AppModel) {
        type = .transfer
        amount = ""
        memberID = app.session.user?.id ?? 0
        outAccountID = 0
        inAccountID = seed?.inAccountID ?? 0
        feeAmount = ""
        occurredOn = LedgerDate.today()
        occurredTime = LedgerDate.nowTime()
        note = seed?.note ?? ""
        version = nil
        requestId = EntryEditorModel.newRequestID()
        force = nil
        categoryID = 1
        beneficiary = APIConstants.beneficiaryHome
        accountID = nil
    }

    /// 脏检查快照（同一表单一致即可；旧版拼字符串已换 Equatable 结构体）
    private func snapshot() -> EditorSnapshot {
        EditorSnapshot(
            type: type,
            amount: amount,
            categoryID: categoryID,
            memberID: memberID,
            beneficiary: beneficiary,
            accountID: accountID,
            outAccountID: outAccountID,
            inAccountID: inAccountID,
            occurredOn: occurredOn,
            occurredTime: occurredTime,
            note: note,
            discountAmount: discountAmount,
            feeAmount: feeAmount,
            markAfterSave: markAfterSave
        )
    }

    static func newRequestID() -> String {
        UUID().uuidString.lowercased()
    }
}
