import Foundation
import os
import Testing
@testable import FamilyBills

private struct SessionStubResponse: Sendable {
    let status: Int
    let contentType: String
    let data: Data
}

private struct SessionStubBox: Sendable {
    var handler: (@Sendable (URLRequest) throws -> SessionStubResponse)?
}

private struct SessionRequestCounterBox: Sendable {
    var count: Int = 0
}

/// 仅供 SessionStore 集成测试使用的 URLProtocol 拦截器（Swift 6 严格并发安全）
private final class MockSessionHTTPProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> SessionStubResponse

    private static let handlerLock = OSAllocatedUnfairLock<SessionStubBox>(
        initialState: SessionStubBox()
    )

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

/// SessionStore Mock 网络集成测试（冷启动初始化、401/断网状态机、分类/预算 60s 去重与家庭切换）
@Suite("SessionStore Mock 网络集成", .serialized)
@MainActor
struct SessionStoreIntegrationTests {
    private func makeStore() -> (SessionStore, OfflineCache, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fb-session-test-" + UUID().uuidString, isDirectory: true)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSessionHTTPProtocol.self]
        let client = APIClient(baseURLString: "https://session.example.test", configuration: config)
        let cache = OfflineCache(directory: dir)
        let store = SessionStore(api: client, cache: cache, directory: dir)
        store.clear()
        return (store, cache, dir)
    }

    @Test("initialize() 命中 200 /auth/me 后进入 signedIn 并正确解析成员与作用域")
    func initializeSuccessEntersSignedIn() async {
        let (store, _, dir) = makeStore()
        defer {
            MockSessionHTTPProtocol.setHandler(nil)
            store.clear()
            try? FileManager.default.removeItem(at: dir)
        }

        let payload = """
        {
          "user": { "id": 1, "username": "alice", "nickname": "小爱", "admin": true },
          "family": {
            "id": 10,
            "name": "测试小家",
            "ownerId": 1,
            "members": [
              { "id": 1, "username": "alice", "nickname": "小爱" },
              { "id": 2, "username": "bob", "nickname": "小波" }
            ],
            "fresh": false
          }
        }
        """
        MockSessionHTTPProtocol.setHandler { @Sendable request in
            if request.url?.path == "/api/auth/me" {
                return SessionStubResponse(
                    status: 200,
                    contentType: "application/json; charset=utf-8",
                    data: Data(payload.utf8)
                )
            }
            return SessionStubResponse(status: 404, contentType: "application/json", data: Data("{}".utf8))
        }

        await store.initialize(force: true)
        #expect(store.phase == .signedIn)
        #expect(store.scope == "10:1")
        #expect(store.isOwner)
        #expect(store.members.count == 2)
        #expect(store.memberIndex(id: 1) == 0)
        #expect(store.memberIndex(id: 2) == 1)
        #expect(store.connectionError.isEmpty)
    }

    @Test("initialize() 收到 401 进入 signedOut 且不误报 connectionError；断网则进入 unreachable")
    func initializeUnauthorizedVsUnreachable() async {
        let (store, _, dir) = makeStore()
        defer {
            MockSessionHTTPProtocol.setHandler(nil)
            store.clear()
            try? FileManager.default.removeItem(at: dir)
        }

        MockSessionHTTPProtocol.setHandler { @Sendable _ in
            SessionStubResponse(
                status: 401,
                contentType: "application/json; charset=utf-8",
                data: Data("{\"code\":\"UNAUTHORIZED\",\"message\":\"未登录\"}".utf8)
            )
        }
        await store.initialize(force: true)
        #expect(store.phase == .signedOut)
        #expect(store.connectionError.isEmpty)

        MockSessionHTTPProtocol.setHandler { @Sendable _ in
            throw URLError(.notConnectedToInternet)
        }
        await store.initialize(force: true)
        #expect(store.phase == .unreachable)
        #expect(!store.connectionError.isEmpty)
    }

    @Test("loadCategories / loadBudget 60 秒去重，invalidateBudget 后重新拉取且切换家庭清空旧数据")
    func categoriesBudgetDeduplicationAndFamilySwitch() async {
        let (store, cache, dir) = makeStore()
        defer {
            MockSessionHTTPProtocol.setHandler(nil)
            store.clear()
            try? FileManager.default.removeItem(at: dir)
        }

        let family1 = Session(
            user: SessionUser(id: 1, username: "alice", nickname: "小爱", admin: false),
            family: Family(
                id: 101,
                name: "甲家庭",
                ownerId: 1,
                members: [Member(id: 1, username: "alice", nickname: "小爱")],
                fresh: false
            )
        )
        store.setSession(family1)

        let catCounter = OSAllocatedUnfairLock<SessionRequestCounterBox>(
            initialState: SessionRequestCounterBox()
        )
        let budgetCounter = OSAllocatedUnfairLock<SessionRequestCounterBox>(
            initialState: SessionRequestCounterBox()
        )
        let categoriesJSON = """
        [
          { "id": 1, "type": "EXPENSE", "name": "餐饮", "icon": "utensils", "color": "#dc8d65", "sortOrder": 1, "familyId": 101 },
          { "id": 2, "type": "INCOME", "name": "工资", "icon": "wallet", "color": "#4f9a74", "sortOrder": 2, "familyId": null }
        ]
        """
        let budgetJSON = """
        {
          "total": 5000,
          "carryIn": 250,
          "available": 5250,
          "categories": [{ "categoryId": 1, "amount": 1500 }]
        }
        """

        MockSessionHTTPProtocol.setHandler { @Sendable request in
            let path = request.url?.path ?? ""
            if path == "/api/categories" {
                catCounter.withLock { $0.count += 1 }
                return SessionStubResponse(
                    status: 200,
                    contentType: "application/json; charset=utf-8",
                    data: Data(categoriesJSON.utf8)
                )
            }
            if path == "/api/budget" {
                budgetCounter.withLock { $0.count += 1 }
                return SessionStubResponse(
                    status: 200,
                    contentType: "application/json; charset=utf-8",
                    data: Data(budgetJSON.utf8)
                )
            }
            return SessionStubResponse(status: 404, contentType: "application/json", data: Data("{}".utf8))
        }

        await store.loadCategories()
        await store.loadCategories() // 60 秒内应去重
        #expect(catCounter.withLock { $0.count } == 1)
        #expect(store.categories(of: .expense).map(\.id) == [1])
        #expect(store.categories(of: .income).map(\.id) == [2])

        await store.loadBudget()
        await store.loadBudget() // 60 秒内应去重
        #expect(budgetCounter.withLock { $0.count } == 1)
        #expect(store.budgetTotal == 5000)
        #expect(store.budgetCarry == 250)
        #expect(store.budgetCategories.count == 1)

        // invalidateBudget 后归零，再次加载应重新发请求
        store.invalidateBudget()
        #expect(store.budgetTotal == 0)
        #expect(store.budgetCategories.isEmpty)
        await store.loadBudget()
        #expect(budgetCounter.withLock { $0.count } == 2)
        #expect(store.budgetTotal == 5000)

        // 切换家庭会清空上一家庭的分类与预算，clear() 同步清空离线缓存
        cache.save("cached-marker", key: "ledger:101:2026-06")
        let family2 = Session(
            user: SessionUser(id: 9, username: "carol", nickname: "小卡", admin: false),
            family: Family(
                id: 202,
                name: "乙家庭",
                ownerId: 9,
                members: [Member(id: 9, username: "carol", nickname: "小卡")],
                fresh: false
            )
        )
        store.setSession(family2)
        #expect(store.scope == "202:9")
        #expect(store.categories.isEmpty)
        #expect(store.budgetTotal == 0)

        store.clear()
        #expect(store.phase == .signedOut)
        #expect(store.scope.isEmpty)
        #expect(cache.load(String.self, key: "ledger:101:2026-06") == nil)
    }
}
