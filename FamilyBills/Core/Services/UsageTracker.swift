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

/// 功能使用度埋点：同一功能每个自然日（Asia/Shanghai）至多上报一次；失败静默不阻塞功能本身。
/// 只有 POST /usage 成功后才落盘去重记录——上报失败的当天还能重试，不会把当天白记掉
@MainActor
@Observable
final class UsageTracker {
    static let storageKey = "ledger.usageReported"

    @ObservationIgnored private let api: APIClient
    @ObservationIgnored private var reported: [String: String]
    /// 在途上报键：请求进行中不重复发起（同一功能连点多次只发一次）
    @ObservationIgnored private var inFlightKeys: Set<String> = []
    /// reset() 代数：换号 / 换服务器清空后，reset 之前发出的在途上报不得再写回状态或占住 inFlight
    @ObservationIgnored private var generation = 0

    init(api: APIClient) {
        self.api = api
        self.reported = KeyValueStore.load([String: String].self, key: UsageTracker.storageKey) ?? [:]
    }

    func track(_ feature: UsageFeature) {
        let key = feature.rawValue
        let today = LedgerDate.today()
        guard reported[key] != today, !inFlightKeys.contains(key) else { return }
        // 编码失败提前退出：不占在途名额，也不写任何标记
        guard let body = try? api.encode(UsageBody(feature: key)) else { return }
        inFlightKeys.insert(key)
        let myGeneration = generation
        Task {
            defer {
                // reset() 已经清过盘（代数变了）：不再动 inFlightKeys，避免旧上报覆盖新会话的标记
                if myGeneration == generation {
                    inFlightKeys.remove(key)
                }
            }
            do {
                try await api.requestEmpty(.post, "usage", body: body)
                // 请求期间发生过 reset：上报结果属于旧作用域，不再写回
                guard myGeneration == generation else { return }
                reported[key] = today
                KeyValueStore.save(reported, key: UsageTracker.storageKey)
            } catch {
                // 上报失败静默回滚：今天再触发同一功能还能重试
            }
        }
    }

    /// 登出 / 换服务器时清空上报记录：不同账号与站点的埋点互不混用，当天还能重新上报
    func reset() {
        generation += 1
        reported = [:]
        inFlightKeys = []
        KeyValueStore.remove(key: UsageTracker.storageKey)
    }
}
