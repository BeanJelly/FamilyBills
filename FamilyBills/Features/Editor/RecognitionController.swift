import Foundation

// 任务 B2 · 截图识别流水线：压缩 → base64 → 识别 → 回填（移植 EntryEditor.vue 的 recognizeScreenshot / applyRecognized）。
// 识别结果始终回填表单人工确认，保存仍走普通 create（服务端重复检测全生效）。
@MainActor
enum RecognitionController {
    /// 压缩（宽 ≤1080 + JPEG 0.7，失败回退原图）→ base64 → POST /entries/recognize → 回填表单。
    /// 1 笔直接回填并提示；多笔回填第一笔并列出可切换（RecognizedItemsSheet）。
    /// isRecognizing 已由 startRecognition 同步置位，这里只负责在收尾时复位；
    /// 压缩前后与发请求前、改表单前都校验任务没被取消且表单不是转账：关弹层 / 切转账后识别结果不作数
    static func recognize(image: Data, app: AppModel, model: EntryEditorModel) async {
        defer { model.isRecognizing = false }
        guard !Task.isCancelled, !model.isTransfer, model.editingTransfer == nil else { return }
        do {
            let compressed = await ImageCompression.compressInBackground(image) ?? image
            // 压缩与编码是两个 await：中途被取消（关弹层 / 换了新识别）就不再继续
            guard !Task.isCancelled else { return }
            let base64 = await RecognitionController.encodeBase64InBackground(compressed)
            guard !Task.isCancelled, !model.isTransfer, model.editingTransfer == nil else { return }
            let result = try await app.services.entries.recognize(imageBase64: base64)
            guard !Task.isCancelled, !model.isTransfer, model.editingTransfer == nil else { return }
            let items = result.items
            guard let first = items.first else {
                app.toast.show("这张截图里没有识别出账目")
                return
            }
            // 票据一条龙：最近一次识别成功的压缩图，保存成功后自动上传为附件
            model.storeRecognizedImage(compressed)
            app.usage.track(.entryRecognize)
            model.applyRecognized(first)
            if items.count == 1 {
                let message = model.editingEntry != nil
                    ? "已回填表单，保存后票据会自动附上"
                    : "已识别填入，请核对后保存"
                app.toast.success(message)
            } else {
                model.recognizedItems = items
            }
        } catch {
            if (error as? APIError)?.isCancelled == true { return }
            guard !Task.isCancelled, !model.isTransfer, model.editingTransfer == nil else { return }
            app.toast.show(APIError.message(error))
        }
    }

    /// 大图 base64 编码移出主线程（一张截图几 MB，Rule 12）
    nonisolated static func encodeBase64InBackground(_ data: Data) async -> String {
        data.base64EncodedString()
    }
}
