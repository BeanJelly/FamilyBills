import SwiftUI

// 任务 A6 · 根级 Sheet 内容分发（docs/01c-CONTRACT-APP.md §5 根级 Sheet 表）
// 按契约的视图名与初始化参数逐字构造；Sheet 类型由各功能任务提供。

@MainActor struct AppSheetView: View {
    let sheet: AppSheet

    var body: some View {
        switch sheet {
        case .editor(let mode):
            EntryEditorSheet(mode: mode)
        case .recovery(let entry):
            RecoveryEditorSheet(source: entry)
        case .receivableEditor(let context):
            ReceivableEditorSheet(context: context)
        case .entryDetail(let entry):
            EntryDetailSheet(entry: entry)
        case .transfers(let month, let start, let end):
            TransferManagerSheet(month: month, start: start, end: end)
        case .statement(let id):
            StatementSheet(statementID: id)
        case .chat:
            ChatSheet()
        case .join(let token):
            JoinView(token: token, embedded: false)
        }
    }
}
