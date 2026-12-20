import Foundation

/// 资金账户 / 信用卡账单 / 内部转账 / 净资产（契约 01b §3.3）
@MainActor
final class AccountService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    // MARK: - 请求体（形状与 Web 端 accountPayload 一致）

    /// 期初余额以 Decimal 精确数字传输；信用卡属性仅在 type == .credit 时提交
    private struct AccountPayload: Encodable {
        let name: String
        let icon: String
        let initialBalance: Decimal
        let type: AccountType
        let statementDay: Int?
        let dueDay: Int?

        init(_ input: AccountInput) throws {
            let trimmed = input.initialBalance.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedBalance: Decimal
            if trimmed.isEmpty {
                parsedBalance = 0
            } else if let decimal = AccountService.parseBalanceText(trimmed) {
                parsedBalance = decimal
            } else {
                throw APIError(status: 400, code: "INVALID_AMOUNT", message: "期初余额格式不正确", existing: nil)
            }
            self.name = input.name
            self.icon = input.icon
            self.initialBalance = parsedBalance
            self.type = input.type
            if input.type == .credit {
                self.statementDay = input.statementDay
                self.dueDay = input.dueDay
            } else {
                self.statementDay = nil
                self.dueDay = nil
            }
        }
    }

    /// 一键对账：当前真实余额按 Decimal 精确传输
    private struct ReconcileBody: Encodable {
        let currentBalance: Decimal
    }

    // MARK: - 账户

    func list() async throws -> [Account] {
        try await api.request(.get, "accounts")
    }

    func options() async throws -> [AccountOption] {
        try await api.request(.get, "accounts/options")
    }

    func creditBills() async throws -> [CreditBill] {
        try await api.request(.get, "accounts/credit-bills")
    }

    func create(_ input: AccountInput) async throws {
        try await api.requestEmpty(.post, "accounts", body: try api.encode(try AccountPayload(input)))
    }

    func update(id: Int, input: AccountInput) async throws {
        try await api.requestEmpty(.put, "accounts/\(id)", body: try api.encode(try AccountPayload(input)))
    }

    func delete(id: Int) async throws {
        try await api.requestEmpty(.delete, "accounts/\(id)")
    }

    func restore(id: Int) async throws -> Account {
        try await api.request(.post, "accounts/\(id)/restore")
    }

    /// 余额文本严格校验 + 解析（期初余额 / 一键对账共用），空串返回 nil。
    /// Decimal(string:) 对 "1,234.56"（千分位）、"nan"、科学计数法这类输入会宽松解析造成静默截断或串值；
    /// 这里先用 isDecimalText 限定「至多两位小数的十进制」，再按 Decimal 精确解析
    nonisolated static func parseBalanceText(_ text: String) -> Decimal? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Money.isDecimalText(trimmed), let parsed = Money.parse(trimmed) else {
            return nil
        }
        return parsed
    }

    /// 一键对账：按当前真实余额校准期初差额（不产生流水，不影响收支统计）
    func reconcile(id: Int, currentBalance: String) async throws -> Account {
        guard let parsed = AccountService.parseBalanceText(currentBalance) else {
            throw APIError(status: 400, code: "INVALID_AMOUNT", message: "当前余额格式不正确", existing: nil)
        }
        return try await api.request(.post, "accounts/\(id)/reconcile",
                                     body: try api.encode(ReconcileBody(currentBalance: parsed)))
    }

    // MARK: - 内部转账

    func transfers(start: String, end: String, accountID: Int? = nil, page: Int? = nil,
                   size: Int? = nil) async throws -> TransferPage {
        let params: APIClient.Query = [
            "start": start,
            "end": end,
            "accountId": accountID.map(String.init),
            "page": page.map(String.init),
            "size": size.map(String.init),
        ]
        return try await api.request(.get, "transfers", query: params)
    }

    func createTransfer(_ input: TransferInput) async throws -> Transfer {
        try await api.request(.post, "transfers", body: try api.encode(input))
    }

    func transfer(id: Int) async throws -> Transfer {
        try await api.request(.get, "transfers/\(id)")
    }

    func updateTransfer(id: Int, input: TransferInput) async throws -> Transfer {
        try await api.request(.put, "transfers/\(id)", body: try api.encode(input))
    }

    func deleteTransfer(id: Int, version: Int) async throws {
        try await api.requestEmpty(.delete, "transfers/\(id)", query: ["version": String(version)])
    }

    // MARK: - 净资产

    func netWorth() async throws -> NetWorth {
        try await api.request(.get, "networth")
    }
}
