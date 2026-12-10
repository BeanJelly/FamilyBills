import Foundation

/// 埋点功能键（与服务端 FeatureUsageService 白名单一致，未知键被服务端拒绝）
enum UsageFeature: String, Sendable {
    case entryCreate = "entry.create"
    case transferCreate = "transfer.create"
    case entryRecognize = "entry.recognize"
    case chatMessage = "chat.message"
    case chatAttachment = "chat.attachment"
    case offlineEnqueue = "offline.enqueue"
    case offlineReplay = "offline.replay"
    case backupExport = "backup.export"
    case backupImport = "backup.import"
    case tagManage = "tag.manage"
    case exportFile = "export.file"
    case recurringAdvance = "recurring.advance"
    case statementGenerate = "statement.generate"
    case csvImport = "csv.import"
}

private struct UsageBody: Encodable {
    let feature: String
}

/// 功能使用度埋点：同一功能每个自然日（Asia/Shanghai）至多上报一次；失败静默不阻塞功能本身
@MainActor
@Observable
final class UsageTracker {
    static let storageKey = "ledger.usageReported"

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private var reported: [String: String]

    init(api: APIClient) {
        self.api = api
        self.reported = KeyValueStore.load([String: String].self, key: UsageTracker.storageKey) ?? [:]
    }

    func track(_ feature: UsageFeature) {
        let key = feature.rawValue
        let today = LedgerDate.today()
        if reported[key] == today { return }
        reported[key] = today
        KeyValueStore.save(reported, key: UsageTracker.storageKey)
        let body = UsageBody(feature: key)
        Task {
            try? await api.requestEmpty(.post, "usage", body: try? api.encode(body))
        }
    }
}
