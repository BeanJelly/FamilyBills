import Foundation

/// 家庭聊天：消息 / 已读 / 附件 / SSE 事件流（契约 01b §3.9，全部带 X-Chat-User，attachmentConfig 除外）
@MainActor
final class ChatService {
    private let api: APIClient

    init(api: APIClient) { self.api = api }

    func state(user: Int) async throws -> ChatState {
        try await api.request(.get, "chat/state", chatUser: user)
    }

    /// 翻页：beforeSeq 向更早翻，afterSeq 向更新拉（二者只传其一）
    func page(user: Int, beforeSeq: String? = nil, afterSeq: String? = nil,
              limit: Int = 50) async throws -> ChatPage {
        let params: APIClient.Query = [
            "beforeSeq": beforeSeq,
            "afterSeq": afterSeq,
            "limit": String(limit),
        ]
        return try await api.request(.get, "chat/messages", query: params, chatUser: user)
    }

    func send(user: Int, _ request: ChatSendRequest) async throws -> ChatMessage {
        try await api.request(.post, "chat/messages", body: try api.encode(request), chatUser: user)
    }

    func markRead(user: Int, lastReadSeq: String) async throws -> ChatState {
        try await api.request(.post, "chat/read",
                              body: try api.encode(ChatReadRequest(lastReadSeq: lastReadSeq)), chatUser: user)
    }

    /// 附件能力开关（无 X-Chat-User）
    func attachmentConfig() async throws -> ChatAttachmentConfig {
        try await api.request(.get, "chat/attachments/config")
    }

    /// 上传附件：multipart，字段 uploadId + file，进度 0…1
    func uploadAttachment(user: Int, uploadID: String, fileData: Data, fileName: String, mimeType: String,
                          progress: (@MainActor (Double) -> Void)? = nil) async throws -> ChatAttachment {
        try await api.upload("chat/attachments", fileField: "file", fileData: fileData, fileName: fileName,
                             mimeType: mimeType, formFields: ["uploadId": uploadID],
                             chatUser: user, progress: progress)
    }

    /// 下载附件为文件（支持任意图片/视频/文档类型；120 秒上限）
    func downloadAttachment(id: String, user: Int) async throws -> DownloadedFile {
        let encoded = try APIClient.encodePathSegment(id)
        return try await api.download("chat/attachments/\(encoded)/content",
                                      query: ["download": "true"], chatUser: user,
                                      validateExportType: false)
    }

    /// 附件原始字节（缩略图 / 原图，带 Cookie）
    func attachmentContent(id: String, user: Int, thumb: Bool) async throws -> Data {
        let encoded = try APIClient.encodePathSegment(id)
        return try await api.data("chat/attachments/\(encoded)/content",
                                  query: ["thumb": thumb ? "true" : nil], chatUser: user)
    }

    /// 预构建 SSE 长连接（返回 Sendable 的 Session 与 URLRequest，避免非隔离字节泵跨隔离域传 AsyncBytes）
    func prepareEventStream(clientID: String) -> (URLSession, URLRequest) {
        api.prepareEventStream("chat/events", query: ["clientId": clientID])
    }

    /// 非 2xx SSE 错误映射（保留 401 登出联动）
    func eventStreamFailure(statusCode: Int, data: Data) -> APIError {
        api.eventStreamFailure(path: "chat/events", statusCode: statusCode, data: data)
    }

    /// SSE 事件流：GET + Accept: text/event-stream
    func eventStream(clientID: String) async throws -> URLSession.AsyncBytes {
        try await api.eventStream("chat/events", query: ["clientId": clientID])
    }
}
