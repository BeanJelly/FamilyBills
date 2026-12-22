import Foundation

// EntryEditorModel 登录过期草稿、常用模板与截图识别扩展（从 EntryEditorModel.swift 拆分，逻辑保持完全一致）

extension EntryEditorModel {
    // MARK: - 登录过期时的草稿

    /// 被登出时表单还没保存：把它存进 app.editor.parkedDraft（只针对新建；编辑已有账目不留）。
    /// 同一账号重新登录后会自动打开编辑器并恢复；换账号或主动退出登录则丢弃。
    func parkIfNeeded(_ app: AppModel) {
        guard app.editor.parksDraftOnSignOut, app.session.current == nil, isDirty, !isEditing else { return }
        app.editor.parkedDraft = ParkedDraft(
            ownerScope: ownerScope, ownerUserID: ownerUserID, isTransfer: isTransfer, entryType: entryType ?? .expense,
            amount: amount, categoryID: categoryID, memberID: memberID, beneficiary: beneficiary,
            accountID: accountID, outAccountID: outAccountID, inAccountID: inAccountID, feeAmount: feeAmount,
            occurredOn: occurredOn, occurredTime: occurredTime, note: note, discountAmount: discountAmount,
            markKind: markAfterSave?.rawValue)
        app.editor.isDirty = false
        app.editor.isBusy = false
    }

    /// 把登录过期前留下的草稿填回表单
    func restore(_ draft: ParkedDraft) {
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

    /// 高频备注胶囊：追加到备注；重复点同一标签提示；结果与输入框同样截到 200 字
    func applyQuickTag(_ tag: String) {
        if note.isEmpty {
            note = tag
        } else if !note.contains(tag) {
            note = String((note + " " + tag).prefix(200))
        } else {
            app.toast.show("备注里已经有「" + tag + "」了")
        }
    }

    // MARK: - 截图识别

    /// 启动可取消的截图识别任务（关闭弹层或切到转账时自动取消）。
    /// isRecognizing 在这里同步置位：Task 启动前的空窗里连点两次，第二次直接被挡住，
    /// 不会再出现「第一次请求刚起就被取消、第二次又被 defer 复位」把两笔识别都丢掉的竞态
    @MainActor func startRecognition(image: Data, app: AppModel) {
        guard !isRecognizing, !isSaving else { return }
        recognitionTask?.cancel()
        isRecognizing = true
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

    /// 识别结果回填：空值保留表单默认；收入把归属重置家庭公共；时刻截到分钟。
    /// 多笔识别从 RecognizedItemsSheet 选第 k 笔时先恢复识别前快照：items[0] 的非空字段不会泄漏进 items[k]
    func applyRecognized(_ item: RecognizedItem) {
        let isPickingAlternative = recognizedItems != nil
        if isPickingAlternative, let snapshot = preRecognitionSnapshot {
            restoreRecognizedFields(from: snapshot)
            preRecognitionSnapshot = nil
        } else if !isPickingAlternative {
            preRecognitionSnapshot = snapshot()
        }
        recognizedItems = nil
        guard editingTransfer == nil, !isTransfer else { return }
        type = item.type == .income ? .income : .expense
        if type != .expense {
            // 待报销 / 代垫标记只对普通支出有意义
            markAfterSave = nil
        }
        if item.type == .income {
            beneficiary = APIConstants.beneficiaryHome
        }
        if let recognizedAmount = item.amount, !recognizedAmount.isEmpty {
            amount = recognizedAmount
        }
        // 识别的分类可能已被删或属于另一类型：校验存在才回填；识别没带（或带了但无效）且
        // 当前分类不属于目标类型（含识别切换了收支类型）时，兜底到目标类型的首个分类，
        // 否则表单会带着「支出分类 id + 收入类型」保存，被服务端拒收
        let targetType: EntryType = item.type == .income ? .income : .expense
        let targetCategories = app.session.categories(of: targetType)
        if let recognizedCategory = item.categoryId, recognizedCategory != 0,
           targetCategories.contains(where: { $0.id == recognizedCategory }) {
            categoryID = recognizedCategory
        } else if !targetCategories.contains(where: { $0.id == categoryID }) {
            categoryID = preferredCategory(targetType)
                ?? targetCategories.first?.id
                ?? (targetType == .expense ? 1 : 101)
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
        if let recognizedDiscount = item.discountAmount {
            discountAmount = recognizedDiscount
        } else if !isEditing {
            // 新建：识别没带优惠券就清空（也清掉 items[0] 换选时残留的）；编辑保留已填的
            discountAmount = ""
        }
        focusTick += 1
    }

    /// 把表单字段恢复成快照值（多笔识别切换所选笔时用；与 snapshot() 字段一一对应）
    private func restoreRecognizedFields(from snap: EditorSnapshot) {
        type = snap.type
        amount = snap.amount
        categoryID = snap.categoryID
        memberID = snap.memberID
        beneficiary = snap.beneficiary
        accountID = snap.accountID
        outAccountID = snap.outAccountID
        inAccountID = snap.inAccountID
        occurredOn = snap.occurredOn
        occurredTime = snap.occurredTime
        note = snap.note
        discountAmount = snap.discountAmount
        feeAmount = snap.feeAmount
        markAfterSave = snap.markAfterSave
    }
}
