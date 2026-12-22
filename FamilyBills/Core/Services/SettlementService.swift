import Foundation

/// 结算（退款 / 报销 / 代垫收回）与待收回事项（契约 01b §3.4）
@MainActor
final class SettlementService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func settlement(entryID: Int) async throws -> SettlementView {
        try await api.request(.get, "entries/\(entryID)/settlement")
    }

    func createRefund(sourceEntryID: Int, _ request: RefundRequest) async throws -> CommandResult {
        try await api.request(.post, "entries/\(sourceEntryID)/refunds", body: try api.encode(request))
    }

    /// 撤销 / 恢复 / 解除关联：Web 端在这三个封装内生成幂等键（调用方签名不传）。
    /// requestId 缺省自动生成；默认参数保持既有调用点不变
    func cancelRecovery(recoveryID: Int, recoveryVersion: Int, sourceVersion: Int,
                        requestId: String = UUID().uuidString.lowercased()) async throws -> CommandResult {
        let request = RecoveryActionRequest(recoveryVersion: recoveryVersion, sourceVersion: sourceVersion,
                                            requestId: requestId)
        return try await api.request(.post, "recoveries/\(recoveryID)/cancel", body: try api.encode(request))
    }

    func restoreRecovery(recoveryID: Int, recoveryVersion: Int, sourceVersion: Int,
                         requestId: String = UUID().uuidString.lowercased()) async throws -> CommandResult {
        let request = RecoveryActionRequest(recoveryVersion: recoveryVersion, sourceVersion: sourceVersion,
                                            requestId: requestId)
        return try await api.request(.post, "recoveries/\(recoveryID)/restore", body: try api.encode(request))
    }

    func unlinkRecovery(recoveryID: Int, recoveryVersion: Int, sourceVersion: Int,
                        requestId: String = UUID().uuidString.lowercased()) async throws -> CommandResult {
        let request = RecoveryActionRequest(recoveryVersion: recoveryVersion, sourceVersion: sourceVersion,
                                            requestId: requestId)
        return try await api.request(.post, "recoveries/\(recoveryID)/unlink", body: try api.encode(request))
    }

    func receivables(kind: String? = nil, progress: String = "open", overdue: Bool? = nil,
                     sourceMemberID: Int? = nil, cursor: String? = nil,
                     size: Int? = nil) async throws -> ReceivableList {
        let params: APIClient.Query = [
            "kind": kind,
            "progress": progress,
            "overdue": overdue.map { $0 ? "true" : "false" },
            "sourceMemberId": sourceMemberID.map(String.init),
            "cursor": cursor,
            "size": size.map(String.init),
        ]
        return try await api.request(.get, "receivables", query: params)
    }

    func receivable(id: Int) async throws -> ReceivableView {
        try await api.request(.get, "receivables/\(id)")
    }

    func markReceivable(_ request: MarkReceivableRequest) async throws -> ReceivableCommandResult {
        try await api.request(.post, "receivables", body: try api.encode(request))
    }

    func editReceivable(id: Int, _ request: EditReceivableRequest) async throws -> ReceivableCommandResult {
        try await api.request(.put, "receivables/\(id)", body: try api.encode(request))
    }

    func addReceipt(receivableID: Int, _ request: ReceiptRequest) async throws -> ReceivableCommandResult {
        try await api.request(.post, "receivables/\(receivableID)/receipts", body: try api.encode(request))
    }

    func cancelReceivable(id: Int, receivableVersion: Int, sourceVersion: Int,
                          requestId: String = UUID().uuidString.lowercased()) async throws -> ReceivableCommandResult {
        let request = ReceivableActionRequest(receivableVersion: receivableVersion, sourceVersion: sourceVersion,
                                              requestId: requestId)
        return try await api.request(.post, "receivables/\(id)/cancel", body: try api.encode(request))
    }

    func restoreReceivable(id: Int, receivableVersion: Int, sourceVersion: Int,
                           requestId: String = UUID().uuidString.lowercased()) async throws -> ReceivableCommandResult {
        let request = ReceivableActionRequest(receivableVersion: receivableVersion, sourceVersion: sourceVersion,
                                              requestId: requestId)
        return try await api.request(.post, "receivables/\(id)/restore", body: try api.encode(request))
    }

    func receivableHistory(id: Int, beforeID: String? = nil,
                           size: Int = 20) async throws -> ReceivableHistoryPage {
        try await api.request(.get, "receivables/\(id)/history",
                              query: ["beforeId": beforeID, "size": String(size)])
    }
}
