import Foundation
import os

enum HTTPMethod: String, Sendable {
    case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE"
}

/// 下载得到的文件（导出 / 备份 / 附件）
struct DownloadedFile: Sendable {
    let data: Data
    let fileName: String

    /// 写入临时目录并返回 URL（供 ShareLink、预览使用；同名覆盖）
    func writeToTemporaryDirectory() throws -> URL {
        var safeName = (fileName as NSString).lastPathComponent
        if safeName.isEmpty || safeName == "." || safeName == ".." {
            safeName = "download.bin"
        }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        try data.write(to: destination, options: .atomic)
        return destination
    }
}

/// 上传进度载体（唯一允许的 NSObject 委托）；回调经 Task 切回主线程。
/// 注意：NSObject 的子类不要声明 `Sendable`（超类非 Sendable，严格并发下可能无法通过检查）；
/// 该对象只在 `upload` 方法内创建并直接交给 `session.upload(for:from:delegate:)`，不跨隔离域传递。
/// 可变状态收进锁里的 Sendable struct，类本身只剩 let 属性，严格并发下无告警。
private struct UploadProgressState: Sendable {
    /// 上一次上报的时刻。didSendBodyData 来得很密（传 20MB 附件时每秒上百次），
    /// 每次都要切回主线程改状态、刷新界面，所以最多每 100 毫秒上报一次；发完的那一次一定上报。
    var lastReportedAt = Date.distantPast
    var reportedFinish = false
}

final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    let onProgress: @Sendable (Double) -> Void
    /// 委托回调跑在 URLSession 自己的队列上（不是主线程），节流状态用不公平锁保护
    private let lock = OSAllocatedUnfairLock<UploadProgressState>(
        initialState: UploadProgressState())

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let fraction = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        let clamped = min(max(fraction, 0), 1)
        let shouldReport = lock.withLock { state in
            if clamped >= 1 {
                guard !state.reportedFinish else { return false }
                state.reportedFinish = true
            } else {
                let now = Date()
                guard now.timeIntervalSince(state.lastReportedAt) >= 0.1 else { return false }
                state.lastReportedAt = now
            }
            return true
        }
        if shouldReport {
            onProgress(clamped)
        }
    }
}

/// 非 2xx 的响应正文（缺键时上层回退默认文案）
private struct ServerErrorBody: Decodable {
    let code: String?
    let message: String?
    let existing: [Entry]?
}

@MainActor
final class APIClient {
    /// 查询参数：nil 与空字符串会被丢弃（同 Web 端 queryString）
    typealias Query = [String: String?]

    let session: URLSession
    var baseURL: URL
    /// 任何请求遇到 401 时在主线程调用
    var onUnauthorized: (() -> Void)?

    init(baseURL: URL) {
        var text = baseURL.absoluteString
        while text.hasSuffix("/") {
            text.removeLast()
        }
        self.baseURL = URL(string: text) ?? baseURL
        // .default 配置共享全局 Cookie 存储（httpShouldSetCookies 默认开启），登录会话随请求自动携带
        let configuration = URLSessionConfiguration.default
        #if DEBUG
        if UITestSupport.isActive {
            // 截图模式：所有请求交给假数据，不访问网络（见 UITestSupport.swift）
            configuration.protocolClasses = [UITestStubURLProtocol.self] + (configuration.protocolClasses ?? [])
        }
        #endif
        self.session = URLSession(configuration: configuration)
    }

    /// 末尾多余的 "/" 会被归一化
    convenience init(baseURLString: String) {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(baseURL: URL(string: trimmed) ?? URL(fileURLWithPath: "/"))
    }

    /// path 不含 "/api" 前缀，例如 "entries"、"entries/12/attachments"
    func url(for path: String, query: Query = [:], chatUser: Int? = nil) -> URL {
        var items: [URLQueryItem] = []
        if let chatUser {
            // /chat/attachments/{id}/content 服务端要求 user 查询参数；其余接口会忽略它
            items.append(URLQueryItem(name: "user", value: String(chatUser)))
        }
        for (name, value) in query {
            guard let value, !value.isEmpty else { continue }
            items.append(URLQueryItem(name: name, value: value))
        }
        let trimmedPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        // 同一语句里读写 components?.path 是排他性访问冲突，先取出来再拼
        let basePath = components?.path ?? ""
        components?.path = basePath + "/api/" + trimmedPath
        if !items.isEmpty {
            components?.queryItems = items
            if let encoded = components?.percentEncodedQuery {
                // URLComponents 不转义 "+"，而服务端按表单编码把查询串里的 "+" 当空格，必须手动替换
                components?.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
            }
        }
        return components?.url ?? baseURL
    }

    func request<T: Decodable>(_ method: HTTPMethod, _ path: String, query: Query = [:],
                               body: Data? = nil, chatUser: Int? = nil,
                               timeout: TimeInterval = 20) async throws -> T {
        let httpRequest = makeRequest(method, path, query: query, body: body, chatUser: chatUser, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: httpRequest)
        } catch {
            throw networkFailure(error, method: method)
        }
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError()
        }
        guard isSuccessful(http.statusCode) else {
            #if DEBUG
            UITestSupport.logHTTPStatus(path: path, status: http.statusCode, body: data)
            #endif
            throw apiFailure(path: path, statusCode: http.statusCode, data: data)
        }
        guard !data.isEmpty else { throw invalidResponseError() }
        do {
            return try APIJSON.decoder.decode(T.self, from: data)
        } catch {
            #if DEBUG
            UITestSupport.logDecodeFailure(String(describing: T.self), path: path, error: error)
            #endif
            throw invalidResponseError()
        }
    }

    /// 用于无响应体（204 / 空）的写接口；有 JSON 体也视为成功
    func requestEmpty(_ method: HTTPMethod, _ path: String, query: Query = [:],
                      body: Data? = nil, timeout: TimeInterval = 20) async throws {
        let httpRequest = makeRequest(method, path, query: query, body: body, chatUser: nil, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: httpRequest)
        } catch {
            throw networkFailure(error, method: method)
        }
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError()
        }
        guard isSuccessful(http.statusCode) else {
            throw apiFailure(path: path, statusCode: http.statusCode, data: data)
        }
    }

    func encode<T: Encodable>(_ value: T) throws -> Data {
        try APIJSON.encoder.encode(value)
    }

    /// 二进制下载（导出 CSV / xlsx、备份 JSON）；校验 Content-Type 为 csv / xlsx / json
    func download(_ path: String, query: Query = [:], chatUser: Int? = nil,
                  timeout: TimeInterval = 120) async throws -> DownloadedFile {
        let httpRequest = makeRequest(.get, path, query: query, body: nil, chatUser: chatUser, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: httpRequest)
        } catch {
            throw networkFailure(error, method: .get)
        }
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError()
        }
        guard isSuccessful(http.statusCode) else {
            throw apiFailure(path: path, statusCode: http.statusCode, data: data)
        }
        let mimeType = (http.mimeType ?? "").lowercased()
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let acceptable = mimeType.contains("text/csv") || mimeType.contains("spreadsheetml") || mimeType.contains("json")
            || contentType.contains("text/csv") || contentType.contains("spreadsheetml") || contentType.contains("json")
        guard acceptable else {
            throw APIError(status: 502, code: "INVALID_EXPORT", message: "导出文件格式不正确，请重试", existing: nil)
        }
        return DownloadedFile(data: data, fileName: fileName(from: http, mimeType: mimeType))
    }

    /// 原始字节（带 Cookie 的图片 / 附件内容）；非 2xx 抛 APIError
    func data(_ path: String, query: Query = [:], chatUser: Int? = nil,
              timeout: TimeInterval = 60) async throws -> Data {
        let httpRequest = makeRequest(.get, path, query: query, body: nil, chatUser: chatUser, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: httpRequest)
        } catch {
            throw networkFailure(error, method: .get)
        }
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError()
        }
        guard isSuccessful(http.statusCode) else {
            throw apiFailure(path: path, statusCode: http.statusCode, data: data)
        }
        return data
    }

    /// multipart/form-data 上传；progress 在主线程回调 0…1
    func upload<T: Decodable>(_ path: String, fileField: String, fileData: Data, fileName: String,
                              mimeType: String, formFields: [String: String] = [:],
                              chatUser: Int? = nil,
                              progress: (@MainActor (Double) -> Void)? = nil,
                              timeout: TimeInterval = 120) async throws -> T {
        let boundary = "FamilyLedger." + UUID().uuidString
        let body = MultipartBody.build(boundary: boundary, fields: formFields, fileField: fileField,
                                       fileName: fileName, mimeType: mimeType, fileData: fileData)
        var httpRequest = makeRequest(.post, path, query: [:], body: nil, chatUser: chatUser, timeout: timeout)
        httpRequest.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        var delegate: UploadProgressDelegate?
        if let progress {
            delegate = UploadProgressDelegate { fraction in
                Task { @MainActor in progress(fraction) }
            }
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: httpRequest, from: body, delegate: delegate)
        } catch {
            throw networkFailure(error, method: .post)
        }
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError()
        }
        guard isSuccessful(http.statusCode) else {
            throw apiFailure(path: path, statusCode: http.statusCode, data: data)
        }
        guard !data.isEmpty else { throw invalidResponseError() }
        do {
            return try APIJSON.decoder.decode(T.self, from: data)
        } catch {
            throw invalidResponseError()
        }
    }

    /// SSE 事件流（聊天）：GET + `Accept: text/event-stream`
    func eventStream(_ path: String, query: Query = [:], chatUser: Int? = nil) async throws -> URLSession.AsyncBytes {
        var httpRequest = makeRequest(.get, path, query: query, body: nil, chatUser: chatUser, timeout: 120)
        httpRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: httpRequest)
        } catch {
            throw networkFailure(error, method: .get)
        }
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError()
        }
        guard isSuccessful(http.statusCode) else {
            // 错误响应没有事件语义，先把字节读出来还原正文再映射
            var collected = Data()
            do {
                for try await byte in bytes {
                    collected.append(byte)
                }
            } catch {
                // 读取中断不影响错误映射，用手头已收到的字节即可
            }
            throw apiFailure(path: path, statusCode: http.statusCode, data: collected)
        }
        return bytes
    }

    // MARK: - 内部实现

    private func makeRequest(_ method: HTTPMethod, _ path: String, query: Query,
                             body: Data?, chatUser: Int?, timeout: TimeInterval) -> URLRequest {
        var httpRequest = URLRequest(url: url(for: path, query: query, chatUser: chatUser))
        httpRequest.httpMethod = method.rawValue
        httpRequest.timeoutInterval = timeout
        httpRequest.setValue("FamilyLedger", forHTTPHeaderField: "X-Requested-With")
        httpRequest.setValue(AppConfig.clientProtocol, forHTTPHeaderField: "X-Ledger-Client-Protocol")
        httpRequest.setValue("zh-CN", forHTTPHeaderField: "Accept-Language")
        if let chatUser {
            httpRequest.setValue(String(chatUser), forHTTPHeaderField: "X-Chat-User")
        }
        if let body {
            httpRequest.httpBody = body
            httpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return httpRequest
    }

    private func isSuccessful(_ statusCode: Int) -> Bool {
        (200..<300).contains(statusCode)
    }

    private func invalidResponseError() -> APIError {
        APIError(status: 502, code: "INVALID_RESPONSE", message: "服务返回了无法解析的数据，请稍后再试", existing: nil)
    }

    /// URLError / CancellationError → 统一网络错误；写请求与读请求文案不同
    private func networkFailure(_ error: Error, method: HTTPMethod) -> Error {
        let cancelled = (error as? URLError)?.code == .cancelled || error is CancellationError
        return cancelled ? APIError.cancelled() : APIError.network(writing: method != .get)
    }

    /// 非 2xx：解析 {code, message, existing}；401 且不是登录接口先触发 onUnauthorized
    private func apiFailure(path: String, statusCode: Int, data: Data) -> APIError {
        if statusCode == 401 && path != "auth/login" {
            onUnauthorized?()
        }
        let body = try? APIJSON.decoder.decode(ServerErrorBody.self, from: data)
        return APIError(
            status: statusCode,
            code: body?.code ?? "REQUEST_FAILED",
            message: body?.message ?? "请求失败，请稍后再试",
            existing: body?.existing
        )
    }

    /// 解析 Content-Disposition：优先 filename*=UTF-8''…（百分号编码），回退 filename="…"
    private func fileName(from response: HTTPURLResponse, mimeType: String) -> String {
        let disposition = response.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        if let range = disposition.range(of: "filename*", options: .caseInsensitive) {
            var candidate = String(disposition[range.upperBound...])
            if let equals = candidate.firstIndex(of: "=") {
                candidate = String(candidate[candidate.index(after: equals)...])
            }
            if let semicolon = candidate.firstIndex(of: ";") {
                candidate = String(candidate[..<semicolon])
            }
            candidate = candidate.trimmingCharacters(in: .whitespaces)
            if candidate.lowercased().hasPrefix("utf-8''") {
                candidate = String(candidate.dropFirst("utf-8''".count))
            }
            if let decoded = candidate.removingPercentEncoding {
                candidate = decoded
            }
            if !candidate.isEmpty {
                return candidate
            }
        }
        if let range = disposition.range(of: "filename=", options: .caseInsensitive) {
            var candidate = String(disposition[range.upperBound...])
            if let semicolon = candidate.firstIndex(of: ";") {
                candidate = String(candidate[..<semicolon])
            }
            candidate = candidate.trimmingCharacters(in: .whitespaces)
            if candidate.hasPrefix("\""), candidate.hasSuffix("\""), candidate.count >= 2 {
                candidate = String(candidate.dropFirst().dropLast())
            }
            if let decoded = candidate.removingPercentEncoding {
                candidate = decoded
            }
            if !candidate.isEmpty {
                return candidate
            }
        }
        if mimeType.contains("json") { return "backup.json" }
        if mimeType.contains("spreadsheetml") { return "export.xlsx" }
        if mimeType.contains("csv") { return "export.csv" }
        return "download.bin"
    }
}

/// 全局 JSON 编解码器（JSONDecoder / JSONEncoder 非 Sendable，只能挂在 MainActor 上）
@MainActor
enum APIJSON {
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = LedgerDate.parse(raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "无法解析接口时间戳：" + raw)
            }
            return date
        }
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        // nil 的可选键默认省略；日期按 ISO 8601
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}
