import Foundation
import os
import Testing
@testable import FamilyBills

private struct MockHTTPStubResponse: Sendable {
    let status: Int
    let contentType: String
    let data: Data
    /// 附加响应头（Content-Disposition 等）
    var headers: [String: String] = [:]
}

private struct MockHTTPHandlerBox: Sendable {
    var handler: (@Sendable (URLRequest) throws -> MockHTTPStubResponse)?
}

/// 线程安全的 URLProtocol 拦截器（使用 OSAllocatedUnfairLock 满足 Swift 6 严格并发）
private final class MockHTTPProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> MockHTTPStubResponse

    private static let handlerLock = OSAllocatedUnfairLock<MockHTTPHandlerBox>(
        initialState: MockHTTPHandlerBox())

    static func setHandler(_ handler: Handler?) {
        handlerLock.withLock { $0.handler = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.handlerLock.withLock { $0.handler }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let stub = try handler(request)
            var headerFields = ["Content-Type": stub.contentType]
            for (name, value) in stub.headers {
                headerFields[name] = value
            }
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: headerFields
            ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !stub.data.isEmpty {
                client?.urlProtocol(self, didLoad: stub.data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

/// 网络层与核心服务测试（验证 APIClient DI 接缝、URL 规范化、错误分类与 AccountService Decimal 编码）
@Suite("网络层与服务契约", .serialized)
@MainActor
struct APIClientTests {
    private func makeClient() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockHTTPProtocol.self]
        return APIClient(baseURLString: "https://example.test/", configuration: config)
    }

    @Test("URL 拼接按 key 排序、去重 chatUser、转义 + 为 %2B")
    func urlFormattingIsDeterministicAndEscapesPlus() {
        let client = makeClient()
        let built = client.url(
            for: "chat/attachments/1/content",
            query: ["z": "a+b", "user": "999", "a": "1", "empty": ""],
            chatUser: 7
        )
        #expect(built.absoluteString == "https://example.test/api/chat/attachments/1/content?user=7&a=1&z=a%2Bb")
    }

    @Test("TLS 证书错误归类为非离线致命错误，不误触离线队列")
    func tlsErrorIsNotOfflineNetworkError() async {
        let client = makeClient()
        MockHTTPProtocol.setHandler { @Sendable _ in
            throw URLError(.serverCertificateUntrusted)
        }
        defer { MockHTTPProtocol.setHandler(nil) }

        do {
            let _: [String] = try await client.request(.get, "ping")
            Issue.record("预期抛出 TLS_ERROR")
        } catch {
            let apiError = error as? APIError
            #expect(apiError?.code == "TLS_ERROR")
            #expect(apiError?.isNetworkError == false)
        }
    }

    @Test("APIError.message 识别 QueueError 等 LocalizedError 文案")
    func apiErrorMessageSupportsLocalizedError() {
        let text = APIError.message(QueueError.limitReached)
        #expect(text.contains("上限"))
        let storageText = APIError.message(QueueError.storageFailed)
        #expect(storageText.contains("存储空间"))
    }

    @Test("AccountService.reconcile 拒绝非法余额文本，不再静默按 0 提交")
    func accountServiceRejectsInvalidBalanceText() async {
        let client = makeClient()
        let service = AccountService(api: client)
        do {
            _ = try await service.reconcile(id: 1, currentBalance: "abc")
            Issue.record("预期抛出 INVALID_AMOUNT")
        } catch {
            let apiError = error as? APIError
            #expect(apiError?.code == "INVALID_AMOUNT")
        }
    }

    @Test("encodePathSegment：拒绝空串 / 点段，编码 / ? # 防路径越权")
    func pathSegmentValidationAndEncoding() throws {
        #expect(throws: APIPathSegmentError.self) { try APIClient.encodePathSegment("") }
        #expect(throws: APIPathSegmentError.self) { try APIClient.encodePathSegment(" . ") }
        #expect(throws: APIPathSegmentError.self) { try APIClient.encodePathSegment("..") }
        #expect(try APIClient.encodePathSegment("a/b") == "a%2Fb")
        #expect(try APIClient.encodePathSegment("a?b") == "a%3Fb")
        #expect(try APIClient.encodePathSegment("a#b") == "a%23b")
        #expect(try APIClient.encodePathSegment("12345") == "12345")
        #expect(try APIClient.encodePathSegment("备份-2026_12") == "%E5%A4%87%E4%BB%BD-2026_12")
    }

    @Test("非 2xx 响应体：existing 畸形不影响 code / message 被读出")
    func serverErrorBodyToleratesMalformedExisting() async {
        let client = makeClient()
        MockHTTPProtocol.setHandler { @Sendable _ in
            MockHTTPStubResponse(
                status: 400,
                contentType: "application/json; charset=utf-8",
                data: Data("{\"code\":\"DUP_ENTRY\",\"message\":\"这笔账已存在\",\"existing\":\"not-an-array\"}".utf8)
            )
        }
        defer { MockHTTPProtocol.setHandler(nil) }
        do {
            let _: [String] = try await client.request(.get, "ping")
            Issue.record("预期抛出 400")
        } catch {
            let apiError = error as? APIError
            #expect(apiError?.status == 400)
            #expect(apiError?.code == "DUP_ENTRY")
            #expect(apiError?.message == "这笔账已存在")
            #expect(apiError?.existing == nil)
        }
    }

    @Test("下载文件名：RFC 5987 带语言标签优先解码，带引号的 filename 内部分号不被截断")
    func downloadFileNameParsing() async throws {
        let client = makeClient()
        MockHTTPProtocol.setHandler { @Sendable request in
            let disposition = (request.url?.path ?? "").hasSuffix("rfc5987")
                ? "attachment; filename*=UTF-8'zh-CN'%E8%B4%A6%E5%8D%95.csv"
                : "attachment; filename=\"报告 2026;年度.csv\"; size=123"
            return MockHTTPStubResponse(
                status: 200,
                contentType: "application/octet-stream",
                data: Data("x".utf8),
                headers: ["Content-Disposition": disposition]
            )
        }
        defer { MockHTTPProtocol.setHandler(nil) }

        // filename*=charset'lang'value：剥掉语言标签、百分号解码成中文文件名
        let withRFC5987 = try await client.download("export/rfc5987", validateExportType: false)
        #expect(withRFC5987.fileName == "账单.csv")

        // 带引号的 filename：内部的 ";" 是文件名的一部分，不按参数分隔符截断
        let quoted = try await client.download("export/quoted", validateExportType: false)
        #expect(quoted.fileName == "报告 2026;年度.csv")
    }
}
