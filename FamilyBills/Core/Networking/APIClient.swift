import Foundation
import os

enum HTTPMethod: String, Sendable {
    case get = "GET", post = "POST", put = "PUT", patch = "PATCH", delete = "DELETE"
}

/// 下载得到的文件（导出 / 备份 / 附件）
struct DownloadedFile: Sendable {
    let data: Data
    let fileName: String

    /// 写入临时目录并返回 URL（启用系统文件保护；支持可选唯一前缀避免同名附件互相覆盖）
    func writeToTemporaryDirectory(prefix: String? = nil) throws -> URL {
        var safeName = (fileName as NSString).lastPathComponent
        if safeName.isEmpty || safeName == "." || safeName == ".." {
            safeName = "download.bin"
        }
        if let prefix, !prefix.isEmpty {
            let cleanPrefix = (prefix as NSString).lastPathComponent
            if !cleanPrefix.isEmpty, cleanPrefix != ".", cleanPrefix != ".." {
                safeName = cleanPrefix + "-" + safeName
            }
        } else {
            // 无前缀时也强制唯一：并发下载共用默认名（export.csv / backup.json）时不互相覆盖
            safeName = UUID().uuidString + "-" + safeName
        }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        try data.write(to: destination, options: StorageProtection.strictTemporaryWriteOptions)
        return destination
    }

    /// 后台写入临时目录（非隔离 async，自动离开主线程）
    nonisolated func writeToTempInBackground(prefix: String? = nil) async throws -> URL {
        try writeToTemporaryDirectory(prefix: prefix)
    }
}

/// 上传进度载体（唯一允许的 NSObject 委托）；回调经 Task 切回主线程。
private struct UploadProgressState: Sendable {
    var lastReportedAt = Date.distantPast
    var reportedFinish = false
    var invalidated = false
}

final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    let onProgress: @Sendable (Double) -> Void
    private let lock = OSAllocatedUnfairLock<UploadProgressState>(
        initialState: UploadProgressState())

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    /// 上传结束后置为失效：迟到的进度回调不再覆盖终态（如陈旧的 0.99 覆盖 1.0）
    func invalidate() {
        lock.withLock { state in
            state.invalidated = true
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let fraction = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        let clamped = min(max(fraction, 0), 1)
        let shouldReport = lock.withLock { state in
            guard !state.invalidated else { return false }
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

/// 非 2xx 的响应正文（各键独立容错解析：任一键畸形不影响其余键被读取）
private struct ServerErrorBody: Decodable, Sendable {
    let code: String?
    let message: String?
    let existing: [Entry]?

    private enum CodingKeys: String, CodingKey {
        case code, message, existing
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try? container.decodeIfPresent(String.self, forKey: .code)
        message = try? container.decodeIfPresent(String.self, forKey: .message)
        existing = try? container.decodeIfPresent([Entry].self, forKey: .existing)
    }
}

/// URL 路径段不合法（空串 / "." / ".." 或编码失败）——APIClient.encodePathSegment 抛出
struct APIPathSegmentError: Error, Sendable {
    let value: String
}

@MainActor
final class APIClient {
    /// 查询参数：nil 与空字符串会被丢弃（同 Web 端 queryString）
    typealias Query = [String: String?]

    let session: URLSession
    /// 独立流式长连接 Session（避免 SSE 与普通 API 共用超时配置）
    let sseSession: URLSession
    /// 服务器基地址（只读；换服务器必须走 updateBaseURL，确保旧站 Cookie 与在途请求被清理）
    private(set) var baseURL: URL
    /// 任何请求遇到 401 时在主线程调用（内置 0.5s 去抖防止并发多路 401 重复触发）
    var onUnauthorized: (() -> Void)?

    private var lastUnauthorizedAt: Date = .distantPast

    /// 支持注入自定义 URLSessionConfiguration（单元测试可通过 URLProtocol 拦截请求，无需侵入生产代码）
    init(baseURL: URL, configuration: URLSessionConfiguration? = nil) {
        var text = baseURL.absoluteString
        while text.hasSuffix("/") {
            text.removeLast()
        }
        self.baseURL = URL(string: text) ?? baseURL
        let sessionConfig: URLSessionConfiguration
        if let custom = configuration {
            sessionConfig = custom
        } else {
            // .default 配置共享全局 Cookie 存储（httpShouldSetCookies 默认开启），显式禁用磁盘 URLCache 防止财务数据明文残留 Cache.db
            let defaultConfig = URLSessionConfiguration.default
            defaultConfig.urlCache = nil
            #if DEBUG
            if UITestSupport.isActive {
                defaultConfig.protocolClasses = [UITestStubURLProtocol.self] + (defaultConfig.protocolClasses ?? [])
            }
            #endif
            sessionConfig = defaultConfig
        }
        self.session = URLSession(configuration: sessionConfig)

        let streamConfig: URLSessionConfiguration
        if let custom = configuration {
            streamConfig = (custom.copy() as? URLSessionConfiguration) ?? custom
        } else {
            let defaultStream = URLSessionConfiguration.default
            defaultStream.urlCache = nil
            #if DEBUG
            if UITestSupport.isActive {
                defaultStream.protocolClasses = [UITestStubURLProtocol.self] + (defaultStream.protocolClasses ?? [])
            }
            #endif
            streamConfig = defaultStream
        }
        streamConfig.timeoutIntervalForRequest = 360
        streamConfig.timeoutIntervalForResource = 604_800
        self.sseSession = URLSession(configuration: streamConfig)
    }

    /// 末尾多余的 "/" 会被归一化
    convenience init(baseURLString: String, configuration: URLSessionConfiguration? = nil) {
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(baseURL: URL(string: trimmed) ?? URL(fileURLWithPath: "/"), configuration: configuration)
    }

    /// 更换服务器地址：去掉尾斜杠、删掉旧服务器的全部 Cookie（含前导点 domain 与 /api 路径域）、
    /// 取消两个 Session 上的在途请求、重置 401 去抖时间戳。旧站会话绝不能带进新站。
    func updateBaseURL(_ url: URL) {
        var text = url.absoluteString
        while text.hasSuffix("/") {
            text.removeLast()
        }
        let next = URL(string: text) ?? url
        guard next != baseURL else { return }
        let oldBase = baseURL
        baseURL = next
        deleteCookies(matchingHost: oldBase.host)
        lastUnauthorizedAt = .distantPast
        session.getAllTasks { tasks in
            for task in tasks {
                task.cancel()
            }
        }
        sseSession.getAllTasks { tasks in
            for task in tasks {
                task.cancel()
            }
        }
    }

    /// 删除 host（及父子域 / 前导点写法）下的全部 Cookie；host 为 nil 时全删（不应发生）
    private func deleteCookies(matchingHost host: String?) {
        guard let storage = session.configuration.httpCookieStorage else { return }
        guard let host, !host.isEmpty else {
            for cookie in storage.cookies ?? [] {
                storage.deleteCookie(cookie)
            }
            return
        }
        let lowered = host.lowercased()
        for cookie in storage.cookies ?? [] {
            var domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") {
                domain = String(domain.dropFirst())
            }
            guard lowered == domain || lowered.hasSuffix("." + domain) || domain.hasSuffix("." + lowered) else {
                continue
            }
            storage.deleteCookie(cookie)
        }
    }

    /// 动态路径段安全编码：拒绝空串 / "." / ".."；其余字符按 urlPathAllowed（再去掉 /?#）
    /// 百分号编码。插值进 URL 路径的动态段（邀请 token、附件 id、自动化任务名）一律先过这里，
    /// 防止恶意值借 / ? # 越权访问别的接口
    nonisolated static func encodePathSegment(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            throw APIPathSegmentError(value: value)
        }
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed),
              !encoded.isEmpty else {
            throw APIPathSegmentError(value: value)
        }
        return encoded
    }

    /// path 不含 "/api" 前缀，例如 "entries"、"entries/12/attachments"
    func url(for path: String, query: Query = [:], chatUser: Int? = nil) -> URL {
        var items: [URLQueryItem] = []
        if let chatUser {
            // /chat/attachments/{id}/content 服务端要求 user 查询参数；其余接口会忽略它
            items.append(URLQueryItem(name: "user", value: String(chatUser)))
        }
        for (name, value) in query.sorted(by: { $0.key < $1.key }) {
            if chatUser != nil, name == "user" { continue }
            guard let value, !value.isEmpty else { continue }
            items.append(URLQueryItem(name: name, value: value))
        }
        let trimmedPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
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

    func request<T: Decodable & Sendable>(_ method: HTTPMethod, _ path: String, query: Query = [:],
                                          body: Data? = nil, chatUser: Int? = nil,
                                          timeout: TimeInterval = 20,
                                          retryable: Bool = true) async throws -> T {
        let httpRequest = makeRequest(method, path, query: query, body: body, chatUser: chatUser, timeout: timeout)
        let (data, _) = try await executeWithRetry(httpRequest, method: method, path: path, retryable: retryable)
        guard !data.isEmpty else { throw invalidResponseError() }
        do {
            return try await APIJSON.decodeInBackground(T.self, from: data)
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
        _ = try await executeWithRetry(httpRequest, method: method, path: path)
    }

    func encode<T: Encodable>(_ value: T) throws -> Data {
        try APIJSON.encoder.encode(value)
    }

    /// 二进制下载（导出 CSV / xlsx、备份 JSON 默认校验 Content-Type；聊天任意附件传 validateExportType = false）
    func download(_ path: String, query: Query = [:], chatUser: Int? = nil,
                  validateExportType: Bool = true,
                  timeout: TimeInterval = 120) async throws -> DownloadedFile {
        let httpRequest = makeRequest(.get, path, query: query, body: nil, chatUser: chatUser, timeout: timeout)
        let (data, http) = try await executeWithRetry(httpRequest, method: .get, path: path)
        let mimeType = (http.mimeType ?? "").lowercased()
        if validateExportType {
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let acceptable = mimeType.contains("text/csv") || mimeType.contains("spreadsheetml") || mimeType.contains("json")
                || contentType.contains("text/csv") || contentType.contains("spreadsheetml") || contentType.contains("json")
            guard acceptable else {
                throw APIError(status: 502, code: "INVALID_EXPORT", message: "导出文件格式不正确，请重试", existing: nil)
            }
        }
        return DownloadedFile(data: data, fileName: fileName(from: http, mimeType: mimeType))
    }

    /// 原始字节（带 Cookie 的图片 / 附件内容）；非 2xx 抛 APIError
    func data(_ path: String, query: Query = [:], chatUser: Int? = nil,
              timeout: TimeInterval = 60) async throws -> Data {
        let httpRequest = makeRequest(.get, path, query: query, body: nil, chatUser: chatUser, timeout: timeout)
        let (data, _) = try await executeWithRetry(httpRequest, method: .get, path: path)
        return data
    }

    /// multipart/form-data 上传；大附件拼装与响应解码均在后台完成，progress 在主线程回调 0…1
    func upload<T: Decodable & Sendable>(_ path: String, fileField: String, fileData: Data, fileName: String,
                                         mimeType: String, formFields: [String: String] = [:],
                                         chatUser: Int? = nil,
                                         progress: (@MainActor (Double) -> Void)? = nil,
                                         timeout: TimeInterval = 120) async throws -> T {
        let boundary = "FamilyLedger." + UUID().uuidString
        let body = await MultipartBody.buildInBackground(
            boundary: boundary, fields: formFields, fileField: fileField,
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
        defer { delegate?.invalidate() }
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
            return try await APIJSON.decodeInBackground(T.self, from: data)
        } catch {
            throw invalidResponseError()
        }
    }

    /// 预构建 SSE 长连接请求（仅返回 Sendable 的 Session 与 URLRequest，供非隔离字节泵直接读取，
    /// 避免在 Swift 6 严格并发下跨隔离域传递 URLSession.AsyncBytes）
    func prepareEventStream(_ path: String, query: Query = [:], chatUser: Int? = nil) -> (URLSession, URLRequest) {
        var httpRequest = makeRequest(.get, path, query: query, body: nil, chatUser: chatUser, timeout: 360)
        httpRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return (sseSession, httpRequest)
    }

    /// 把非隔离字节泵收集到的非 2xx SSE 错误体交给统一的 apiFailure 处理（保留 401 onUnauthorized 联动）
    func eventStreamFailure(path: String, statusCode: Int, data: Data) -> APIError {
        apiFailure(path: path, statusCode: statusCode, data: data)
    }

    /// SSE 事件流（聊天）：GET + `Accept: text/event-stream`，使用独立长超时 Session
    func eventStream(_ path: String, query: Query = [:], chatUser: Int? = nil) async throws -> URLSession.AsyncBytes {
        let (streamSession, httpRequest) = prepareEventStream(path, query: query, chatUser: chatUser)
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await streamSession.bytes(for: httpRequest)
        } catch {
            throw networkFailure(error, method: .get)
        }
        guard let http = response as? HTTPURLResponse else {
            throw invalidResponseError()
        }
        guard isSuccessful(http.statusCode) else {
            // 错误体限长收集（64 KB，防止恶意超大错误体撑爆内存）；任务取消时不误触发 onUnauthorized
            let collected = await Self.drainErrorBytes(bytes, limit: 65_536)
            if Task.isCancelled {
                throw APIError.cancelled()
            }
            throw apiFailure(path: path, statusCode: http.statusCode, data: collected)
        }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        guard contentType.contains("text/event-stream") else {
            throw invalidResponseError()
        }
        return bytes
    }

    /// 非 2xx SSE 错误体限长收集（非隔离）；收集期间任务被取消则中断，由调用方映射为 cancelled
    nonisolated static func drainErrorBytes(_ bytes: URLSession.AsyncBytes, limit: Int) async -> Data {
        var collected = Data()
        collected.reserveCapacity(min(limit, 4096))
        do {
            var iterator = bytes.makeAsyncIterator()
            while collected.count < limit, let byte = try await iterator.next() {
                if Task.isCancelled {
                    throw CancellationError()
                }
                collected.append(byte)
            }
        } catch {
            // 取消或读取中断都到此为止：用手头已收到的字节做错误映射即可
        }
        return collected
    }

    // MARK: - 内部实现

    /// 幂等 GET 遇到瞬时传输错误或 502/503/504 时轻量退避重试 1 次；写请求绝不自动重试。
    /// retryable = false 用于「重复执行有副作用」的 GET（如 regenerate 月度复盘会重复扣 LLM 额度）
    private func executeWithRetry(_ httpRequest: URLRequest, method: HTTPMethod,
                                  path: String, retryable: Bool = true) async throws -> (Data, HTTPURLResponse) {
        let maxAttempts = (method == .get && retryable) ? 2 : 1
        var attempt = 0
        while true {
            attempt += 1
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: httpRequest)
            } catch {
                let mapped = networkFailure(error, method: method)
                if attempt < maxAttempts, shouldRetryTransientNetworkError(error) {
                    try? await Task.sleep(for: .milliseconds(350))
                    if Task.isCancelled { throw APIError.cancelled() }
                    continue
                }
                throw mapped
            }
            guard let http = response as? HTTPURLResponse else {
                throw invalidResponseError()
            }
            if isSuccessful(http.statusCode) {
                return (data, http)
            }
            if attempt < maxAttempts, (http.statusCode == 502 || http.statusCode == 503 || http.statusCode == 504) {
                try? await Task.sleep(for: .milliseconds(350))
                if Task.isCancelled { throw APIError.cancelled() }
                continue
            }
            #if DEBUG
            UITestSupport.logHTTPStatus(path: path, status: http.statusCode, body: data)
            #endif
            throw apiFailure(path: path, statusCode: http.statusCode, data: data)
        }
    }

    private func shouldRetryTransientNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost:
            return true
        default:
            return false
        }
    }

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

    /// 细化 URLError：区分取消、TLS/ATS/URL 配置类致命错误（不进离线队列）与常规断网/超时
    private func networkFailure(_ error: Error, method: HTTPMethod) -> Error {
        if error is CancellationError {
            return APIError.cancelled()
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return APIError.cancelled()
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .clientCertificateRejected, .clientCertificateRequired:
                return APIError.fatalNetwork(
                    code: "TLS_ERROR",
                    message: "服务器安全证书校验失败，请检查服务器地址或系统时间。")
            case .appTransportSecurityRequiresSecureConnection:
                return APIError.fatalNetwork(
                    code: "ATS_BLOCKED",
                    message: "连接被系统安全策略阻止，请确认服务器使用受信任的 HTTPS 地址。")
            case .badURL, .unsupportedURL:
                return APIError.fatalNetwork(
                    code: "INVALID_URL",
                    message: "服务器地址格式不正确，请在设置中重新填写。")
            default:
                break
            }
        }
        return APIError.network(writing: method != .get)
    }

    /// 非 2xx：解析 {code, message, existing}；401 且不是登录/改密接口先触发去抖的 onUnauthorized
    private func apiFailure(path: String, statusCode: Int, data: Data) -> APIError {
        let normalizedPath = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let isAuthEntryOrPassword = normalizedPath == "auth/login" || normalizedPath == "auth/password"
        if statusCode == 401 && !isAuthEntryOrPassword {
            let now = Date()
            if now.timeIntervalSince(lastUnauthorizedAt) >= 0.5 {
                lastUnauthorizedAt = now
                onUnauthorized?()
            }
        }
        let body = try? APIJSON.decoder.decode(ServerErrorBody.self, from: data)
        return APIError(
            status: statusCode,
            code: body?.code ?? "REQUEST_FAILED",
            message: body?.message ?? "请求失败，请稍后再试",
            existing: body?.existing
        )
    }

    /// 解析 Content-Disposition：优先 filename*=charset'lang'value（RFC 5987，百分号解码），
    /// 回退 filename="…"（原样使用，不做百分号解码，避免文件名本来就含 % 时被破坏）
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
            // RFC 5987：charset'lang'value —— 取第二个 ' 之后的值部分（lang 里也可能没有内容，如 UTF-8''…）
            if candidate.contains("'") {
                let parts = candidate.split(separator: "'", omittingEmptySubsequences: false).map(String.init)
                if parts.count >= 3 {
                    candidate = parts[2...].joined(separator: "'")
                }
            }
            if let decoded = candidate.removingPercentEncoding {
                candidate = decoded
            }
            if !candidate.isEmpty {
                return candidate
            }
        }
        if let range = disposition.range(of: "filename=", options: .caseInsensitive) {
            var candidate = String(disposition[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if candidate.hasPrefix("\"") {
                // 带引号：文件名内部可能含分号，取开引号后的第一个闭引号
                let inner = String(candidate.dropFirst())
                if let close = inner.firstIndex(of: "\"") {
                    candidate = String(inner[..<close])
                } else {
                    candidate = inner
                }
            } else if let semicolon = candidate.firstIndex(of: ";") {
                candidate = String(candidate[..<semicolon])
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

/// 全局 JSON 编解码器（主线程单例用于轻量本地读写；大响应通过非隔离 decodeInBackground 在后台解码）
@MainActor
enum APIJSON {
    nonisolated static func makeDecoder() -> JSONDecoder {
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
    }

    nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// 后台解码响应体（非隔离 async，自动离开主线程）
    nonisolated static func decodeInBackground<T: Decodable & Sendable>(_ type: T.Type, from data: Data) async throws -> T {
        try makeDecoder().decode(T.self, from: data)
    }

    static let decoder: JSONDecoder = makeDecoder()
    static let encoder: JSONEncoder = makeEncoder()
}
