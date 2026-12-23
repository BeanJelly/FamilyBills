#if DEBUG
import Foundation
import SwiftUI

// 界面截图支持（仅 DEBUG，且带 -uitest 启动参数时才生效）。
// 开发机没有 Xcode / 模拟器，界面效果只能靠 CI 在模拟器里截图来看。截图时不能连真实服务器：
// 这里把所有接口请求交给 UITestStubURLProtocol，用 UITestFixtures（tools/gen_uitest_fixtures.py 生成）回答，
// 再按启动参数直接摆好 Tab / 页面 / 弹层。正常运行（不带参数）和 Release 包完全不走这里。

enum UITestSupport {
    /// 是否处于截图模式
    static let isActive = ProcessInfo.processInfo.arguments.contains("-uitest")

    /// 读取 `-uitest-<key> <value>` 形式的启动参数
    static func argument(_ key: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-uitest-" + key), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// 截图模式的诊断日志：一行一条，追加到沙盒 Documents/uitest.log（CI 跑完取走发布）
    @MainActor private static func log(_ text: String) {
        guard isActive,
              let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                  .appendingPathComponent("uitest.log") else { return }
        let existing = (try? Data(contentsOf: url)) ?? Data()
        try? (existing + Data((text + "\n").utf8)).write(to: url, options: .atomic)
    }

    /// 某个接口的响应解不出来
    @MainActor static func logDecodeFailure(_ type: String, path: String, error: any Error) {
        log("DECODE_FAILED " + path + " -> " + type + " : " + String(String(describing: error).prefix(1500)))
    }

    /// 某个接口返回了非 2xx（截图假数据缺这条路由时是 404）
    @MainActor static func logHTTPStatus(path: String, status: Int, body: Data) {
        log("HTTP_" + String(status) + " " + path + " : "
            + String(String(decoding: body.prefix(300), as: UTF8.self)))
    }

    /// 登录态就绪后按启动参数摆好界面：外观、Tab、页面、弹层
    @MainActor static func applyLaunchState(_ app: AppModel) {
        guard isActive else { return }
        // 外观设置会写进 UserDefaults：每个场景都显式设一遍，免得上一个深色场景的设置留到下一个浅色场景
        if let appearance = argument("appearance") {
            if appearance == "dark" {
                app.settings.appearance = .dark
            } else if appearance == "light" {
                app.settings.appearance = .light
            }
        }
        if let tab = argument("tab") {
            if tab == "statistics" {
                app.router.selectedTab = .statistics
            } else if tab == "settings" {
                app.router.selectedTab = .settings
            } else {
                app.router.selectedTab = .ledger
            }
        }
        if let routeName = argument("route") {
            app.router.open(route(named: routeName))
        }
        if let sheet = argument("sheet") {
            // 等首屏渲染完再弹：窗口刚接上时立刻弹会被丢掉
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                await present(sheet, app: app)
            }
        }
    }

    @MainActor private static func route(named name: String) -> Route {
        switch name {
        case "review": return .review(initialMonth: nil)
        case "report": return .report(year: LedgerDate.currentYear())
        case "netWorth": return .netWorth
        case "family": return .family
        case "categories": return .categories
        case "tags": return .tags
        case "budget": return .budget
        case "subscriptions": return .subscriptions
        case "recurring": return .recurring
        case "accounts": return .accounts
        case "goals": return .goals
        case "receivables": return .receivables
        case "trash": return .trash
        case "importCSV": return .importCSV
        case "weight": return .weight
        case "security": return .security
        case "notifications": return .notifications
        case "system": return .system
        case "help": return .help
        case "accountFlow": return .accountFlow(accountID: 1)
        default: return .budget
        }
    }

    @MainActor private static func present(_ name: String, app: AppModel) async {
        switch name {
        case "editor":
            app.sheets.present(.editor(.newEntry))
        case "editorTransfer":
            app.sheets.present(.editor(.newTransfer(nil)))
        case "transfers":
            let month = LedgerDate.currentMonth()
            let range = LedgerDate.monthRange(month)
            app.sheets.present(.transfers(month: month, start: range.start, end: range.end))
        case "statement":
            app.sheets.present(.statement(id: 41))
        case "chat":
            app.sheets.present(.chat)
        case "entryDetail":
            let range = LedgerDate.monthRange(LedgerDate.currentMonth())
            let query = EntryListQuery(start: range.start, end: range.end)
            if let page = try? await app.services.entries.list(query),
               let entry = page.items.first(where: { $0.type == .expense && $0.note != nil }) {
                app.sheets.present(.entryDetail(entry))
            }
        default:
            break
        }
    }
}

/// 一条假回答。Data 提前解好：URLProtocol 的回调不在主线程，到那时不能再碰主线程隔离的东西
struct UITestStubAnswer: Sendable {
    let status: Int
    let contentType: String
    let data: Data
    /// 长连接（SSE）：发完 data 之后不结束响应，连接一直开着
    let keepsOpen: Bool

    init(status: Int, contentType: String, data: Data, keepsOpen: Bool = false) {
        self.status = status
        self.contentType = contentType
        self.data = data
        self.keepsOpen = keepsOpen
    }
}

/// 路由表：不可变，全局只建一次，任何线程都能读
struct UITestStubTable: Sendable {
    /// 一条路由（不叫 Entry：避免和账目模型 Entry 重名）
    struct StubEntry: Sendable {
        let method: String
        let pattern: [String]
        let query: [(String, String)]
        let answer: UITestStubAnswer
    }

    let entries: [StubEntry]

    static let shared = UITestStubTable(routes: UITestFixtures.routes)

    init(routes: [UITestFixtures.Route]) {
        entries = routes.map { route in
            if route.contentType == "png" {
                return StubEntry(method: route.method, pattern: route.pattern, query: route.query,
                             answer: UITestStubAnswer(status: route.status, contentType: "image/png",
                                                      data: Data(base64Encoded: route.body) ?? Data()))
            }
            if route.contentType == "event-stream" {
                // 聊天的 SSE 长连接：发一帧 chat.ready 就把连接挂着不结束，聊天页才是一直「已连接」。
                // body 里的 \n 是两个字符（反斜杠 + n）：生成的 Swift 字面量里不能出现真正的换行
                let text = route.body.replacingOccurrences(of: "\\n", with: "\n")
                return StubEntry(method: route.method, pattern: route.pattern, query: route.query,
                                 answer: UITestStubAnswer(status: route.status,
                                                          contentType: "text/event-stream; charset=utf-8",
                                                          data: Data(text.utf8), keepsOpen: true))
            }
            return StubEntry(method: route.method, pattern: route.pattern, query: route.query,
                         answer: UITestStubAnswer(status: route.status,
                                                  contentType: "application/json; charset=utf-8",
                                                  data: Data(route.body.utf8)))
        }
    }

    /// 排在前面的先匹配；都不匹配时回 404，接口原样写进错误信息，截图里一眼能看出缺了哪条假数据
    func answer(method: String, path: [String], query requested: [String: String]) -> UITestStubAnswer {
        for entry in entries where entry.method == method && matches(entry, path: path, query: requested) {
            return entry.answer
        }
        let text = "截图假数据没有这个接口：" + method + " /api/" + path.joined(separator: "/")
        let body = "{\"code\":\"UITEST_NO_FIXTURE\",\"message\":\"" + text + "\"}"
        return UITestStubAnswer(status: 404, contentType: "application/json; charset=utf-8",
                                data: Data(body.utf8))
    }

    private func matches(_ entry: StubEntry, path: [String], query requested: [String: String]) -> Bool {
        guard entry.pattern.count == path.count else { return false }
        for (token, actual) in zip(entry.pattern, path) {
            if token == ":n" {
                if !actual.allSatisfy({ $0.isNumber }) { return false }
                continue
            }
            if token == ":s" { continue }
            if token != actual { return false }
        }
        for (name, value) in entry.query {
            // 值是 "*" 表示「请求里带这个参数就行」：给「带了参数但没造对应数据」的兜底路由用
            if value == "*" {
                if requested[name] == nil { return false }
            } else if requested[name] != value {
                return false
            }
        }
        return true
    }
}

/// 截图模式下的网络层：不发任何请求，全部由路由表回答
final class UITestStubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let outgoing = request
        guard let url = outgoing.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let segments = url.path.split(separator: "/").map(String.init)
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        // 第一段是 /api 前缀
        let answer = UITestStubTable.shared.answer(
            method: outgoing.httpMethod ?? "GET", path: Array(segments.dropFirst()), query: query)
        guard let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": answer.contentType]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !answer.data.isEmpty {
            client?.urlProtocol(self, didLoad: answer.data)
        }
        // 长连接不报告结束：响应一直挂着，直到 App 自己取消（stopLoading）或进程退出
        if !answer.keepsOpen {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
#endif
