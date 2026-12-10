import Foundation

/// 服务聚合器：按领域分组持有全部接口调用层（契约 01b §3）
@MainActor
final class Services {
    let auth: AuthService
    let entries: EntryService
    let accounts: AccountService
    let settlement: SettlementService
    let statements: StatementService
    let statistics: StatisticsService
    let recurring: RecurringService
    let savings: SavingsService
    let weights: WeightService
    let budgets: BudgetService
    let backup: BackupService
    let tokens: TokenService
    let chat: ChatService
    let admin: AdminService

    init(api: APIClient) {
        self.auth = AuthService(api: api)
        self.entries = EntryService(api: api)
        self.accounts = AccountService(api: api)
        self.settlement = SettlementService(api: api)
        self.statements = StatementService(api: api)
        self.statistics = StatisticsService(api: api)
        self.recurring = RecurringService(api: api)
        self.savings = SavingsService(api: api)
        self.weights = WeightService(api: api)
        self.budgets = BudgetService(api: api)
        self.backup = BackupService(api: api)
        self.tokens = TokenService(api: api)
        self.chat = ChatService(api: api)
        self.admin = AdminService(api: api)
    }
}
