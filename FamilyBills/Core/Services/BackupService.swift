import Foundation

/// 备份导出 / 导入（契约 01b §3.8）
@MainActor
final class BackupService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    /// 导出全量 JSON 备份（120 秒上限）
    func downloadBackup() async throws -> DownloadedFile {
        try await api.download("backup")
    }

    /// 导入备份（管理员，v2 幂等补齐）：传入的 JSON 字节原样作为请求体，不重新编码。
    /// 最大 64MB 的备份在弱网下要跑几分钟，超时放宽到 180 秒
    func importBackup(json: Data) async throws -> BackupImportResult {
        try await api.request(.post, "backup/import", body: json, timeout: 180)
    }
}
