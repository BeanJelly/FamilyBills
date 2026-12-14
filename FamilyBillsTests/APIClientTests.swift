import Foundation
import os
import Testing
@testable import FamilyBills

private struct MockHTTPStubResponse: Sendable {
    let status: Int
    let contentType: String
    let data: Data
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
            guard let response = HTTPURLResponse(
                url: url,
                statusCode: stub.status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": stub.contentType]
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
}
