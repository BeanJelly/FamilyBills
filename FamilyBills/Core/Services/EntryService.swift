import Foundation

/// GET /entries 查询条件（start / end 必填）
struct EntryListQuery: Hashable, Sendable {
    var start: String
    var end: String
    var type: EntryType?
    var categoryId: Int?
    var memberId: Int?
    var beneficiary: String?
    var accountId: Int?
    var amountMin: String?
    var amountMax: String?
    var tagId: Int?
    /// 备注关键词（含 #标签）
    var keyword: String?
    var sort: EntrySort?
    var page: Int = 1
    var size: Int = 20
}

/// GET /trash/entries 查询条件
struct TrashQuery: Hashable, Sendable {
    var type: EntryType?
    var memberId: Int?
    var deletedBy: Int?
    var cursor: String?
    var size: Int = 20
}

enum EntryExportFormat: String, Sendable { case standard, settlementV1 = "settlement-v1", xlsx }

/// 账目 / 分类 / 标签 / 回收站 / 附件 / 订阅总览（契约 01b §3.2）
@MainActor
final class EntryService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    // MARK: - 请求体

    private struct RecognizeBody: Encodable {
        let imageBase64: String
    }

    private struct RestoreEntryBody: Encodable {
        let version: Int
        let requestId: String
        let force: Bool
    }

    private struct BatchCategoryBody: Encodable {
        let items: [VersionedID]
        let categoryId: Int
    }

    private struct CreateCategoryBody: Encodable {
        let type: EntryType
        let name: String
        let icon: String
        let color: String
    }

    private struct UpdateCategoryBody: Encodable {
        let name: String
        let icon: String
        let color: String
    }

    private struct RenameTagBody: Encodable {
        let name: String
    }

    private struct EmptyBody: Encodable {}

    // MARK: - 账目

    func list(_ query: EntryListQuery) async throws -> EntriesPage {
        let params: APIClient.Query = [
            "start": query.start,
            "end": query.end,
            "type": query.type?.rawValue,
            "categoryId": query.categoryId.map(String.init),
            "memberId": query.memberId.map(String.init),
            "beneficiary": query.beneficiary,
            "accountId": query.accountId.map(String.init),
            "amountMin": query.amountMin,
            "amountMax": query.amountMax,
            "tagId": query.tagId.map(String.init),
            "q": query.keyword,
            "sort": query.sort?.rawValue,
            "page": String(query.page),
            "size": String(query.size),
        ]
        return try await api.request(.get, "entries", query: params)
    }

    func entry(id: Int) async throws -> Entry {
        try await api.request(.get, "entries/\(id)")
    }

    func create(_ input: EntryInput) async throws -> Entry {
        try await api.request(.post, "entries", body: try api.encode(input))
    }

    func update(id: Int, input: EntryInput) async throws -> Entry {
        try await api.request(.put, "entries/\(id)", body: try api.encode(input))
    }

    func delete(id: Int, version: Int) async throws {
        try await api.requestEmpty(.delete, "entries/\(id)", query: ["version": String(version)])
    }

    /// 截图识别（图片走独立压缩与 60 秒上限）
    func recognize(imageBase64: String) async throws -> RecognitionResponse {
        try await api.request(.post, "entries/recognize",
                              body: try api.encode(RecognizeBody(imageBase64: imageBase64)), timeout: 60)
    }

    func history(entryID: Int, beforeID: String? = nil) async throws -> HistoryPage {
        try await api.request(.get, "entries/\(entryID)/history",
                              query: ["size": "20", "beforeId": beforeID])
    }

    /// 批量软删除：请求体是数组
    func batchDelete(_ items: [VersionedID]) async throws -> BatchResult {
        try await api.request(.post, "entries/batch-delete", body: try api.encode(items))
    }

    func batchChangeCategory(_ items: [VersionedID], to categoryID: Int) async throws -> BatchResult {
        try await api.request(.post, "entries/batch-category",
                              body: try api.encode(BatchCategoryBody(items: items, categoryId: categoryID)))
    }

    func linkCandidates(start: String, end: String? = nil, amount: String? = nil, memberID: Int? = nil,
                        keyword: String? = nil, page: Int? = nil, size: Int? = nil) async throws -> LinkCandidatePage {
        let params: APIClient.Query = [
            "start": start,
            "end": end,
            "amount": amount,
            "memberId": memberID.map(String.init),
            "q": keyword,
            "page": page.map(String.init),
            "size": size.map(String.init),
        ]
        return try await api.request(.get, "entries/link-candidates", query: params)
    }

    /// 把历史收入关联为某笔代垫的还款（幂等键由服务端按请求体判重）。
    /// requestId 缺省自动生成；默认参数保持既有调用点不变
    func linkIncome(incomeID: Int, sourceID: Int, sourceVersion: Int, incomeVersion: Int,
                    requestId: String = UUID().uuidString.lowercased()) async throws -> CommandResult {
        let request = LinkIncomeRequest(sourceId: sourceID, sourceVersion: sourceVersion,
                                        incomeVersion: incomeVersion,
                                        requestId: requestId)
        return try await api.request(.post, "entries/\(incomeID)/link-recovery", body: try api.encode(request))
    }

    // MARK: - 票据附件

    func attachments(entryID: Int) async throws -> [EntryAttachment] {
        try await api.request(.get, "entries/\(entryID)/attachments")
    }

    func uploadAttachment(entryID: Int, fileData: Data, fileName: String,
                          mimeType: String) async throws -> EntryAttachment {
        try await api.upload("entries/\(entryID)/attachments", fileField: "file",
                             fileData: fileData, fileName: fileName, mimeType: mimeType)
    }

    func deleteAttachment(id: Int) async throws {
        try await api.requestEmpty(.delete, "attachments/\(id)")
    }

    func attachmentContent(id: Int, thumb: Bool) async throws -> Data {
        try await api.data("attachments/\(id)/content", query: ["thumb": thumb ? "true" : nil])
    }

    // MARK: - 导出

    func export(_ query: EntryListQuery, format: EntryExportFormat) async throws -> DownloadedFile {
        let params: APIClient.Query = [
            "start": query.start,
            "end": query.end,
            "type": query.type?.rawValue,
            "categoryId": query.categoryId.map(String.init),
            "memberId": query.memberId.map(String.init),
            "beneficiary": query.beneficiary,
            "accountId": query.accountId.map(String.init),
            "amountMin": query.amountMin,
            "amountMax": query.amountMax,
            "tagId": query.tagId.map(String.init),
            "q": query.keyword,
            "format": format.rawValue,
        ]
        return try await api.download("entries/export", query: params)
    }

    // MARK: - 回收站

    func trash(_ query: TrashQuery) async throws -> TrashPage {
        let params: APIClient.Query = [
            "type": query.type?.rawValue,
            "memberId": query.memberId.map(String.init),
            "deletedBy": query.deletedBy.map(String.init),
            "cursor": query.cursor,
            "size": String(query.size),
        ]
        return try await api.request(.get, "trash/entries", query: params)
    }

    func trashEntry(id: Int) async throws -> TrashEntry {
        try await api.request(.get, "trash/entries/\(id)")
    }

    func restoreEntry(id: Int, version: Int, requestId: String, force: Bool) async throws -> RestoreResult {
        try await api.request(.post, "entries/\(id)/restore",
                              body: try api.encode(RestoreEntryBody(version: version, requestId: requestId,
                                                                    force: force)))
    }

    func purgeEntry(id: Int) async throws {
        try await api.requestEmpty(.delete, "trash/entries/\(id)")
    }

    func emptyTrash() async throws -> EmptyTrashResult {
        try await api.request(.post, "trash/empty", body: try api.encode(EmptyBody()))
    }

    // MARK: - 分类

    func categories() async throws -> [Category] {
        try await api.request(.get, "categories")
    }

    func createCategory(type: EntryType, name: String, icon: String, color: String) async throws {
        try await api.requestEmpty(.post, "categories",
                                   body: try api.encode(CreateCategoryBody(type: type, name: name,
                                                                           icon: icon, color: color)))
    }

    func updateCategory(id: Int, name: String, icon: String, color: String) async throws {
        try await api.requestEmpty(.put, "categories/\(id)",
                                   body: try api.encode(UpdateCategoryBody(name: name, icon: icon, color: color)))
    }

    func deleteCategory(id: Int) async throws {
        try await api.requestEmpty(.delete, "categories/\(id)")
    }

    // MARK: - 标签

    func tags() async throws -> [TagOption] {
        try await api.request(.get, "tags")
    }

    func renameTag(id: Int, name: String) async throws {
        try await api.requestEmpty(.patch, "tags/\(id)", body: try api.encode(RenameTagBody(name: name)))
    }

    func deleteTag(id: Int) async throws {
        try await api.requestEmpty(.delete, "tags/\(id)")
    }

    // MARK: - 订阅与固定支出

    func subscriptionsOverview() async throws -> SubscriptionsOverview {
        try await api.request(.get, "subscriptions/overview")
    }
}
