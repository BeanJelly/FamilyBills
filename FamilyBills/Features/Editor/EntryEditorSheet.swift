import SwiftUI
import UIKit

// 任务 B2 · 记账编辑器根级 Sheet（移植 EntryEditor.vue 的模板与弹层编排）：
// Sheet 外壳、导航栏（标题 + 保存闪现文案 + 关闭）、底部保存栏、确认弹层、嵌套 Sheet。
// init 不能访问环境：model 在 task 首次出现时按 mode 创建。

/// 记账编辑器的嵌套子弹层：三个 isPresented 绑定合一，
/// 同一时刻最多呈现一个，也避免多个 .sheet 修饰符抢同一宿主
private enum EditorSubSheet: String, Identifiable {
    case templateManager
    case recognized
    case mark

    var id: String { rawValue }
}

@MainActor struct EntryEditorSheet: View {
    @Environment(AppModel.self) private var app
    @State private var mode: EditorMode
    @State private var model: EntryEditorModel?
    @State private var showReloadDialog = false
    /// 当前呈现的子弹层镜像：关闭回调只清它的来源状态，另外两个子弹层不受影响
    @State private var activeSubSheet: EditorSubSheet?
    /// 日期选择范围（init 算一次；旧实现每次求值都 parse 两遍）
    private let dateRange: ClosedRange<Date>

    init(mode: EditorMode) {
        _mode = State(initialValue: mode)
        let start = LedgerDate.parse("1900-01-01") ?? Date.distantPast
        let end = (LedgerDate.parse(LedgerDate.today()) ?? Date()).addingTimeInterval(86_399)
        dateRange = start ... end
    }

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                ProgressView()
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // 登录过期被登出时表单会随弹层一起消失：消失前把没保存的新建账目存成草稿，重新登录后恢复
        .onDisappear {
            model?.cancelRecognition()
            model?.parkIfNeeded(app)
            // 待识别截图没被消费就关闭弹层：一并清掉，别让它挂到下一次不知何时打开的编辑器上
            app.editor.pendingScreenshot = nil
        }
        .interactiveDismissDisabled(model?.isDirty == true || model?.isSaving == true)
        .onChange(of: model?.isDirty ?? false, initial: true) { _, value in
            app.editor.isDirty = value
        }
        .onChange(of: model?.isSaving ?? false, initial: true) { _, value in
            app.editor.isBusy = value
        }
        .sensoryFeedback(.success, trigger: model?.successTick ?? 0)
        .sensoryFeedback(.error, trigger: model?.errorTick ?? 0)
        .sensoryFeedback(.selection, trigger: model?.type ?? .expense)
        .sensoryFeedback(.selection, trigger: model?.selectionTick ?? 0)
        .task {
            await createModelIfNeeded()
        }
        .confirmationDialog("离开记账？", isPresented: discardBinding, titleVisibility: .visible) {
            Button("放弃填写", role: .destructive) {
                model?.confirmDiscard()
            }
            Button("继续填写", role: .cancel) {}
        } message: {
            Text("当前填写的内容还没有保存。")
        }
        .confirmationDialog("这笔好像记过了", isPresented: duplicateBinding, titleVisibility: .visible) {
            Button("仍要记录") {
                guard let model else { return }
                Task { await model.confirmDuplicate(app) }
            }
            Button("再看看", role: .cancel) {}
        } message: {
            Text(model?.duplicatePrompt?.text ?? "")
        }
        .confirmationDialog(
            model?.isTransfer == true ? "加载最新转账？" : "加载最新账目？",
            isPresented: $showReloadDialog, titleVisibility: .visible) {
            Button("确认") {
                guard let model else { return }
                Task { await model.reloadLatest(app) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将替换当前未保存的修改。")
        }
        .onChange(of: presentedSubSheet, initial: true) { _, sheet in
            activeSubSheet = sheet
        }
        .sheet(item: subSheetBinding) { sheet in
            switch sheet {
            case .templateManager:
                if let model {
                    TemplateManagerSheet(model: model)
                }
            case .recognized:
                if let model, let items = model.recognizedItems {
                    RecognizedItemsSheet(items: items, onPick: { item in
                        model.applyRecognized(item)
                    })
                }
            case .mark:
                if let model, let context = model.markContext {
                    ReceivableEditorSheet(context: context)
                }
            }
        }
    }

    // MARK: - 内容

    @ViewBuilder
    @MainActor private func content(_ model: EntryEditorModel) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    TypeSwitchView(model: model)
                    if model.editingTransfer == nil {
                        recognitionRow(model)
                    }
                    if !model.isEditing && !model.isTransfer && !model.templates.isEmpty {
                        TemplateChipsRow(model: model)
                    }
                    AmountInputView(model: model)
                    if model.isTransfer {
                        // 转账模式：转出 / 转入 / 手续费 / 经手人 收进一张卡
                        detailCard {
                            transferRows(model)
                        }
                    } else {
                        CategoryGridView(model: model)
                        // 详情卡：经手人 + 详情展开开关 + 详情行，项与项之间细线分隔
                        detailCard {
                            MemberPicker(
                                title: model.type == .expense ? "支出人" : "收款人",
                                selection: memberBinding(model),
                                members: app.session.members
                            )
                            Divider()
                            if model.isEditing {
                                // 编辑模式：详情行直接平铺（无展开开关）
                                detailsRows(model)
                            } else {
                                DetailsDisclosure(model: model)
                                if model.detailsVisible {
                                    Divider()
                                    detailsRows(model)
                                }
                            }
                        }
                    }
                    noteSection(model)
                    if !model.fieldHint.isEmpty {
                        Text(model.fieldHint)
                            .font(.caption)
                            .foregroundStyle(Theme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !model.formError.isEmpty {
                        errorBox(model)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.pageBackground)
            .safeAreaInset(edge: .bottom) {
                saveBar(model)
            }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(model.title)
                            .font(.headline)
                            .foregroundStyle(Theme.textHeading)
                        if let flash = model.savedFlash {
                            Text(flash + "，继续记下一笔")
                                .font(.caption2)
                                .foregroundStyle(Theme.primary)
                                .privacyRedacted()
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button(model.savedOnce ? "完成" : "取消") {
                        model.requestClose()
                    }
                    .disabled(model.isSaving)
                }
                // 金额是 .decimalPad（无回车键）：键盘顶部给一个「完成」，下滑也能收起
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        dismissKeyboard()
                    }
                }
            }
        }
    }

    /// 识别行（非编辑转账）：相册 / 拍照 / 粘贴识别；识别中显示进度文案。
    /// 横向滚动 + 单行标签：375pt 屏与大字号下三个胶囊不再挤压换行
    @MainActor private func recognitionRow(_ model: EntryEditorModel) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if model.isRecognizing {
                    HStack(spacing: 6) {
                        ProgressView()
                        Text("AI 识别中…约 5~15 秒")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                } else {
                    PhotoPickerButton(
                        disabled: model.isSaving,
                        onImage: { data in
                            model.startRecognition(image: data, app: app)
                        },
                        onUnavailable: {
                            app.toast.show("图片读取失败，请重试")
                        }
                    )
                    if CameraButton.isCameraAvailable {
                        CameraButton(disabled: model.isSaving, onImage: { data in
                            model.startRecognition(image: data, app: app)
                        })
                    }
                }
                PasteboardReader(app: app, disabled: model.isRecognizing || model.isSaving, onImage: { data in
                    model.startRecognition(image: data, app: app)
                })
                Spacer(minLength: 0)
            }
        }
    }

    /// 实底卡片：编辑器下半区的表单行装进卡面，项与项之间用细线分隔
    @MainActor private func detailCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    /// 转账行：转出 / 转入账户、手续费（选填）、经手人、发生日期 / 时刻（项间细线分隔）。
    /// 日期时刻与收支详情区同一套控件：转账也能改发生时间（补记昨天的还款等）
    @MainActor private func transferRows(_ model: EntryEditorModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            AccountPicker(
                title: "转出账户",
                selection: Binding(
                    get: { model.outAccountID == 0 ? nil : model.outAccountID },
                    set: { model.outAccountID = $0 ?? 0 }
                ),
                accounts: model.selectableAccounts,
                allowNone: false,
                includeArchivedIDs: archivedEditingIDs(model)
            )
            Divider()
            AccountPicker(
                title: "转入账户",
                selection: Binding(
                    get: { model.inAccountID == 0 ? nil : model.inAccountID },
                    set: { model.inAccountID = $0 ?? 0 }
                ),
                accounts: model.selectableAccounts,
                allowNone: false,
                includeArchivedIDs: archivedEditingIDs(model)
            )
            Divider()
            AmountField("手续费（选填）", text: Binding(
                get: { model.feeAmount },
                set: { model.feeAmount = String($0.prefix(11)) }
            ), placeholder: "0.00（无则留空）")
            Divider()
            MemberPicker(title: "经手人", selection: memberBinding(model), members: app.session.members)
            Divider()
            DateField("发生日期", date: dateBinding(model), in: dateRange)
            TimeField("发生时刻", time: Binding(
                get: { model.occurredTime },
                set: { model.occurredTime = $0 }
            ))
        }
    }

    /// 详情区：资金账户、归属（支出）、记完标记（新建支出）、发生日期、发生时刻
    /// 项与项之间细线分隔（行是否可见先算好，再按相邻关系插线）
    @MainActor private func detailsRows(_ model: EntryEditorModel) -> some View {
        let showsAccount = !model.isTransfer && !model.selectableAccounts.isEmpty
        let showsBeneficiary = model.type == .expense
        let showsMark = model.type == .expense && !model.isEditing
        return VStack(alignment: .leading, spacing: 12) {
            if showsAccount {
                AccountPicker(
                    title: "资金账户",
                    selection: Binding(
                        get: { model.accountID },
                        set: { model.accountID = $0 }
                    ),
                    accounts: model.selectableAccounts,
                    allowNone: true,
                    includeArchivedIDs: archivedEditingIDs(model)
                )
            }
            if showsAccount && showsBeneficiary {
                rowDivider
            }
            if showsBeneficiary {
                beneficiaryRow(model)
            }
            if showsBeneficiary && showsMark {
                rowDivider
            }
            if showsMark {
                markRow(model)
            }
            if showsAccount || showsBeneficiary || showsMark {
                rowDivider
            }
            DateField("发生日期", date: dateBinding(model), in: dateRange)
            TimeField("发生时刻", time: Binding(
                get: { model.occurredTime },
                set: { model.occurredTime = $0 }
            ))
        }
    }

    /// 归属（支出）：家庭公共 / 成员 / 孩子 分段胶囊
    @MainActor private func beneficiaryRow(_ model: EntryEditorModel) -> some View {
        HStack(alignment: .top, spacing: 12) {
            rowLabel("归属", systemImage: "person.2")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                ForEach(Beneficiary.options(app.session.members)) { option in
                    let selected = model.beneficiary == option.key
                    Button {
                        model.beneficiary = option.key
                        model.selectionTick += 1
                    } label: {
                        Text(option.label)
                            .font(.footnote)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                Capsule().fill(selected ? Theme.primarySoft : Theme.subtleBackground)
                            )
                            .foregroundStyle(selected ? Theme.primary : Theme.text)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// 记完标记（仅新建支出）：待报销 / 代垫 二选一，保存成功后打开标记弹层
    @MainActor private func markRow(_ model: EntryEditorModel) -> some View {
        HStack(alignment: .top, spacing: 12) {
            rowLabel("记完标记", systemImage: "banknote")
            HStack(spacing: 8) {
                markPill(model, kind: .reimbursement, label: "待报销")
                markPill(model, kind: .advance, label: "代垫")
            }
        }
    }

    @MainActor private func markPill(_ model: EntryEditorModel, kind: MarkAfterSave, label: String) -> some View {
        let selected = model.markAfterSave == kind
        return Button {
            model.markAfterSave = model.markAfterSave == kind ? nil : kind
            model.selectionTick += 1
        } label: {
            Text(label)
                .font(.footnote)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Capsule().fill(selected ? Theme.primarySoft : Theme.subtleBackground))
                .foregroundStyle(selected ? Theme.primary : Theme.text)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// 优惠券（支出，选填）并入备注卡顶部（细线分隔），少一张独立卡片；
    /// 备注：≤ 200 字 + 计数 + 高频备注胶囊（胶囊放「备注」标题下方，不紧贴优惠券）
    @MainActor private func noteSection(_ model: EntryEditorModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.type == .expense {
                AmountField("优惠券（选填）", text: Binding(
                    get: { model.discountAmount },
                    set: { model.discountAmount = String($0.prefix(11)) }
                ), placeholder: "如 5.00")
                rowDivider
            }
            HStack(spacing: 6) {
                Image(systemName: "text.alignleft")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
                Text("备注")
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                Text("选填")
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
            }
            if model.type == .expense && !model.quickTags.isEmpty {
                QuickTagRow(model: model)
            }
            TextField(
                model.isTransfer ? "比如：还信用卡、给对方转零花钱" : "比如：周末一起去超市买菜",
                text: Binding(
                    get: { model.note },
                    set: { model.note = String($0.prefix(200)) }
                ),
                axis: .vertical
            )
            .lineLimit(3...5)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: Theme.chipRadius)
                    .fill(Theme.insetBackground)
            )
            Text("\(String(model.note.count)) / 200")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(Theme.textMuted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    /// 卡内行间细线
    @MainActor private var rowDivider: some View {
        Rectangle()
            .fill(Theme.borderLight)
            .frame(height: 1)
    }

    @MainActor private func errorBox(_ model: EntryEditorModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.formError)
                .font(.footnote)
                .foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
            if model.isConflict {
                Button("加载最新版本") {
                    showReloadDialog = true
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.chipRadius)
                .fill(Theme.dangerBackground)
        )
    }

    /// 底部保存栏
    @MainActor private func saveBar(_ model: EntryEditorModel) -> some View {
        AsyncActionButton(
            title: model.saveButtonTitle,
            busy: model.isSaving,
            disabled: !model.isTransfer && model.categoryList.isEmpty
        ) {
            Task { await model.save(app) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        // 内容会从保存栏下面滚过：底色一直铺到屏幕底边，顶部一条细线。没有底色时按钮像浮在输入框上
        .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Theme.border)
                .frame(height: 0.5)
        }
    }

    private func rowLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Theme.text)
        }
        .frame(width: 84, alignment: .leading)
    }

    // MARK: - 绑定与辅助

    /// 收起当前键盘（金额 .decimalPad 没有回车键，靠「完成」按钮 / 下滑手势收起）
    private func dismissKeyboard() {
        KeyboardHelper.dismiss()
    }

    @MainActor private func memberBinding(_ model: EntryEditorModel) -> Binding<Int> {
        Binding(
            get: { model.memberID },
            set: { model.memberID = $0 }
        )
    }

    @MainActor private func dateBinding(_ model: EntryEditorModel) -> Binding<Date> {
        Binding(
            get: { LedgerDate.parse(model.occurredOn) ?? Date() },
            set: { model.occurredOn = LedgerDate.string(from: $0) }
        )
    }

    /// 当前编辑中的账户（已归档也要出现在选择列表里）
    @MainActor private func archivedEditingIDs(_ model: EntryEditorModel) -> Set<Int> {
        var ids = Set<Int>()
        if let accountID = model.editingEntry?.accountId {
            ids.insert(accountID)
        }
        if let outID = model.editingTransfer?.outAccountId {
            ids.insert(outID)
        }
        if let inID = model.editingTransfer?.inAccountId {
            ids.insert(inID)
        }
        return ids
    }

    private var discardBinding: Binding<Bool> {
        Binding(
            get: { model?.showDiscardDialog == true },
            set: { if !$0 { model?.showDiscardDialog = false } }
        )
    }

    private var duplicateBinding: Binding<Bool> {
        Binding(
            get: { model?.duplicatePrompt != nil },
            set: { if !$0 { model?.duplicatePrompt = nil } }
        )
    }

    /// 由 model 状态推导的当前子弹层（呈现优先级与 subSheetBinding.get 一致）
    private var presentedSubSheet: EditorSubSheet? {
        guard let model else { return nil }
        if model.showTemplateManager { return .templateManager }
        if model.recognizedItems != nil { return .recognized }
        if model.markContext != nil { return .mark }
        return nil
    }

    /// 三个嵌套子弹层合一的 item 绑定：呈现与否由 model 状态推导，关闭时只清当前呈现的那一个来源
    private var subSheetBinding: Binding<EditorSubSheet?> {
        Binding(
            get: { presentedSubSheet },
            set: { newValue in
                if let newValue {
                    activeSubSheet = newValue
                    return
                }
                switch activeSubSheet {
                case .templateManager: model?.showTemplateManager = false
                case .recognized:
                    model?.recognizedItems = nil
                    // 没选任何一笔直接关掉：识别前快照一并清掉，避免旧快照在下一轮识别里被误恢复
                    model?.preRecognitionSnapshot = nil
                case .mark: model?.markContext = nil
                case nil: break
                }
                activeSubSheet = nil
            }
        )
    }

    /// 首次出现时创建 model（已创建则跳过），随后加载分类 / 账户，并消费待识别截图
    private func createModelIfNeeded() async {
        guard model == nil else { return }
        let created = EntryEditorModel(mode: mode, app: app)
        model = created
        if created.restoredFromParked {
            app.toast.show("登录已过期：已恢复你没保存的那笔，核对后保存", style: .warning, duration: 3.5)
        }
        if !created.isTransfer {
            await created.loadCategories(app, force: false)
        }
        await created.loadAccounts(app)
        // 全局粘贴 / 分享进来的截图：打开编辑器时消费并直接识别（仅非转账形态）。
        // 转账形态不识别也要清掉：待识别截图不能一直挂着等下一次打开
        if let screenshot = app.editor.pendingScreenshot {
            app.editor.pendingScreenshot = nil
            if !created.isTransfer {
                created.startRecognition(image: screenshot, app: app)
            }
        }
    }
}
