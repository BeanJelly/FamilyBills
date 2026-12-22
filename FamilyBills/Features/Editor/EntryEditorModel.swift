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
struct EditorSnapshot: Equatable {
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
    @ObservationIgnored var recognizedImage: Data?
    /// 在途截图识别任务：关闭弹层或切到转账时立即取消，防幽灵回填
    @ObservationIgnored var recognitionTask: Task<Void, Never>?
    /// 多笔识别应用 items[0] 前的表单快照：切换到第 k 笔时先恢复，避免 items[0] 的非空字段泄漏进 items[k]
    @ObservationIgnored var preRecognitionSnapshot: EditorSnapshot?
    /// 打开时的表单快照：isDirty = 当前快照 != 它
    @ObservationIgnored var originalSnapshot = EditorSnapshot(
        type: .expense, amount: "", categoryID: 1, memberID: 0, beneficiary: "",
        accountID: nil, outAccountID: 0, inAccountID: 0, occurredOn: "", occurredTime: "",
        note: "", discountAmount: "", feeAmount: "", markAfterSave: nil)

    // 编辑目标（reloadLatest 会以最新数据替换）。
    // 这三个都带默认值：init 里要先调用实例方法回填表单，而 Swift 要求全部存储属性初始化完才能使用 self。
    var editingEntry: Entry? = nil
    var editingTransfer: Transfer? = nil
    private let copySeed: EntrySeed?
    private let transferSeed: TransferSeed?
    /// newTransfer 模式（与 editingTransfer 互斥）
    private let isNewTransfer: Bool
    /// 打开编辑器时的登录用户：被登出时据此决定草稿归谁（app.editor.ownerUserID 会被登出流程清空，不能用它）
    let ownerUserID: Int?
    /// 打开编辑器时的 "familyId:userId" 作用域：草稿按它归属，换家庭后旧草稿不恢复
    let ownerScope: String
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
        ownerScope = app.session.scope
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
        // 新建：这位用户上次被登出时留了没保存的草稿 → 恢复出来（换账号 / 换家庭的草稿不恢复）
        if case .newEntry = mode, let parked = app.editor.parkedDraft,
           !parked.ownerScope.isEmpty, parked.ownerScope == ownerScope {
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
        if newType != .expense {
            // 待报销 / 代垫标记只对普通支出有意义：切到收入 / 转账即清
            markAfterSave = nil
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
            clearRecognizedImage()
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
        // 新建（非转账）时当前分类可能在加载后的列表里已不存在（缓存未落地就开了编辑器）：
        // 回退到最常用分类或该类型首个，避免提交带一个服务端不认的分类 id
        if !isEditing, !isTransfer, let entryType,
           !app.session.categories(of: entryType).contains(where: { $0.id == categoryID }) {
            categoryID = preferredCategory(entryType)
                ?? app.session.categories(of: entryType).first?.id
                ?? categoryID
            // 用户还没改过表单时同步打开时快照：分类自动回退不算「未保存的修改」
            if !isDirty {
                originalSnapshot = snapshot()
            }
        }
        // 分类列表变化会影响组合胶囊的「分类已删」过滤
        refreshTemplates()
    }

    @MainActor func loadAccounts(_ app: AppModel) async {
        do {
            let loaded = try await app.services.accounts.options()
            accounts = loaded
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            // 账户列表拉取失败只在没有更重要的错误时展示：不能用一个次要错误覆盖保存报错
            if formError.isEmpty {
                formError = APIError.message(error)
            }
        }
    }

    // MARK: - 表单填充与快照

    /// 极速记账：按使用频次取该类型的默认分类（分类可能已被删，需存在性校验）。
    /// internal：EntryEditorModel+Assist 的识别回填兜底也要用
    func preferredCategory(_ target: EntryType) -> Int? {
        guard let preferred = app.quickEntry.topCategory(target),
              app.session.categories(of: target).contains(where: { $0.id == preferred }) else { return nil }
        return preferred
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

    func fill(from entry: Entry) {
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

    func fillTransfer(_ transfer: Transfer) {
        type = .transfer
        amount = Money.compact(transfer.amount)
        memberID = transfer.memberId
        outAccountID = transfer.outAccountId
        inAccountID = transfer.inAccountId
        feeAmount = transfer.feeAmount.map(Money.compact) ?? ""
        occurredOn = transfer.occurredOn
        // 与 fill(from:) 同口径截到 "HH:mm"：编辑转账打开时表单与快照一致，不误报 isDirty
        occurredTime = String((transfer.occurredTime ?? "").prefix(5))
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
    func snapshot() -> EditorSnapshot {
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
