import Foundation

// EntryEditorModel 登录过期草稿、常用模板与截图识别扩展（从 EntryEditorModel.swift 拆分，逻辑保持完全一致）

extension EntryEditorModel {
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
}
