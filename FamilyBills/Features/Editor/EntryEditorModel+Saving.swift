import Foundation

// EntryEditorModel 保存、离线入队与冲突恢复扩展（从 EntryEditorModel.swift 拆分，逻辑保持完全一致）

extension EntryEditorModel {
    // MARK: - 保存

    /// 保存入口：先折算算式，再逐项校验，最后按形态分流（照 EntryEditor.vue 的 save）
    @MainActor func save(_ app: AppModel) async {
        guard !isSaving else { return }
        formError = ""
        isConflict = false
        // 先去空白再算：粘贴带尾随空格 / 换行的算式不该直接报「金额不合法」
        amount = amount.trimmingCharacters(in: .whitespaces)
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
        // 离线入队要提交完全相同的原始请求体；编码是确定性的，这里提前备好（失败直接报错，不再 try? 吞掉）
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
            // 离线写队列：新增转账遇网络失败 → 暂存重放（requestId 幂等；编辑不进队列）。
            // 作用域快照（服务器 + 家庭）随项落盘：换号 / 换服务器后不重放别的作用域的账
            if editing == nil, (error as? APIError)?.isNetworkError == true, let bodyData {
                let scope = app.offlineQueueScope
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
                        note: note,
                        serverOrigin: scope?.serverOrigin ?? "",
                        familyId: scope?.familyId ?? 0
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
        defer {
            isSaving = false
            // 无论如何都要清：疑似重复确认（force = true）保存失败后不能把 force 卡在 true，
            // 否则后续编辑会一直静默跳过服务端的重复检测
            force = nil
        }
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
        // 离线写队列：新增账目网络失败 → 暂存重放（编辑 / 疑似重复确认流不在此列）。
        // 作用域快照（服务器 + 家庭）随项落盘：换号 / 换服务器后不重放别的作用域的账
        if editing == nil, force != true, apiError?.isNetworkError == true {
            let scope = app.offlineQueueScope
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
                    note: note,
                    serverOrigin: scope?.serverOrigin ?? "",
                    familyId: scope?.familyId ?? 0
                ))
                // 离线入队同样消费票据存档与报销标记——否则它们会挂到联网后的下一笔无关账目上。
                // 两者都拿不回来：合并为单条提示，避免后续成功 Toast 顶掉「需手动补传 / 重新标记」提醒
                let hadRecognizedImage = recognizedImage != nil
                let hadMark = markAfterSave != nil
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
                if hadRecognizedImage && hadMark {
                    app.toast.show("已暂存；票据图与保存后标记不随离线队列同步，请联网后补传并重新标记", style: .warning, duration: 4)
                } else if hadRecognizedImage {
                    app.toast.show("已暂存；票据图无法随离线队列同步，请联网后手动补传", style: .warning, duration: 4)
                } else if hadMark {
                    app.toast.show("已暂存；「保存后标记」不会随离线队列同步，请联网后重新标记", style: .warning, duration: 4)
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

    // MARK: - 保存辅助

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
        // 压缩失败回传原图时可能是 PNG / HEIC：按真实字节签名定 MIME，不硬编码 JPEG
        let mime = ImageCompression.mimeType(of: image)
        let fileName = "票据." + ImageCompression.fileExtension(forMime: mime)
        Task {
            do {
                _ = try await app.services.entries.uploadAttachment(
                    entryID: entryID, fileData: image, fileName: fileName, mimeType: mime)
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
        guard saved.type == .expense, saved.businessKind == .normal else { return }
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

    /// 连续记账 / 离线入队后的表单复位：清金额、备注、优惠券；保留类型、分类、付款人；日期时刻回到现在。
    /// 归属 / 账户 / 保存后标记 / 识别票据这些「隐藏携带项」也要清，否则会无声挂到下一笔上
    private func resetForNextEntry() {
        amount = ""
        note = ""
        discountAmount = ""
        beneficiary = APIConstants.beneficiaryHome
        accountID = nil
        markAfterSave = nil
        clearRecognizedImage()
        requestId = EntryEditorModel.newRequestID()
        force = nil
        version = nil
        occurredOn = LedgerDate.today()
        occurredTime = LedgerDate.nowTime()
        originalSnapshot = snapshot()
        app.editor.isDirty = false
    }
}
